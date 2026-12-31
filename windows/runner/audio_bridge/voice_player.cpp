#include "voice_player.h"

#include "audio_endpoint.h"

#include <audioclient.h>
#include <avrt.h>

#include <algorithm>
#include <array>
#include <memory>
#include <system_error>
#include <utility>

#include "../utils.h"

namespace audio_bridge {

VoicePlayer::~VoicePlayer() {
  RequestStop();
  if (worker_.joinable()) worker_.join();
  if (stop_) CloseHandle(stop_);
}

HRESULT VoicePlayer::Start(const std::string& endpoint_id) {
  std::wstring id;
  if (!WideId(endpoint_id, id)) return E_INVALIDARG;
  RequestStop();
  if (worker_.joinable()) worker_.join();
  if (!stop_) stop_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!stop_ || !ResetEvent(stop_)) return HRESULT_FROM_WIN32(GetLastError());
  {
    const std::lock_guard<std::mutex> lock(mutex_);
    failed_ = false;
  }
  try {
    worker_ = std::thread([this, id = std::move(id)] { Run(id); });
  } catch (const std::system_error&) {
    return HRESULT_FROM_WIN32(ERROR_NOT_ENOUGH_MEMORY);
  }
  return S_OK;
}

void VoicePlayer::RequestStop() {
  if (stop_) SetEvent(stop_);
  // Over: the next voice doesn't begin with this one's failure.
  const std::lock_guard<std::mutex> lock(mutex_);
  failed_ = false;
}

bool VoicePlayer::SoundsOn(const std::string& endpoint) {
  const std::lock_guard<std::mutex> lock(mutex_);
  // What was given to Windows last is still on its way out, and into the recording.
  return endpoint == endpoint_ && (playing_ || Clock::now() - ended_ < std::chrono::milliseconds(300));
}

bool VoicePlayer::Failed() {
  const std::lock_guard<std::mutex> lock(mutex_);
  return failed_;
}

void VoicePlayer::SetEndpoint(const std::string& endpoint) {
  const std::lock_guard<std::mutex> lock(mutex_);
  if (endpoint.empty()) {
    if (playing_) ended_ = Clock::now();
    playing_ = false;
  } else {
    endpoint_ = endpoint;
    playing_ = true;
  }
}

HRESULT VoicePlayer::Play(IMMDeviceEnumerator* enumerator, const std::wstring& endpoint_id, bool& started) {
  const bool use_default = endpoint_id.empty();
  const auto get_device = [&](ComPtr<IMMDevice>& device) {
    return use_default ? enumerator->GetDefaultAudioEndpoint(eRender, eMultimedia, &device)
                       : enumerator->GetDevice(endpoint_id.c_str(), &device);
  };
  ComPtr<IMMDevice> device;
  std::wstring active_id;
  HRESULT result = get_device(device);
  if (SUCCEEDED(result)) result = GetId(device.Get(), active_id);
  if (FAILED(result)) return result;

  // Stereo, as every output has it.
  WAVEFORMATEX format{};
  format.wFormatTag = WAVE_FORMAT_PCM;
  format.nChannels = 2;
  format.nSamplesPerSec = 48000;
  format.wBitsPerSample = 16;
  format.nBlockAlign = 4;
  format.nAvgBytesPerSec = 48000 * 4;
  constexpr DWORD flags = AUDCLNT_STREAMFLAGS_EVENTCALLBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
                          AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
  constexpr REFERENCE_TIME length = 200000;  // 20 ms, in 100 ns; Windows takes more if it needs it
  const Event ready;
  if (!ready.handle) return E_HANDLE;
  ComPtr<IAudioClient> client;
  ComPtr<IAudioRenderClient> render;
  UINT32 capacity = 0;
  result = device->Activate(__uuidof(IAudioClient), CLSCTX_INPROC_SERVER, nullptr,
                            reinterpret_cast<void**>(client.GetAddressOf()));
  if (SUCCEEDED(result)) result = client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, length, 0, &format, nullptr);
  if (SUCCEEDED(result)) result = client->SetEventHandle(ready.handle);
  if (SUCCEEDED(result)) result = client->GetBufferSize(&capacity);
  if (SUCCEEDED(result)) result = client->GetService(IID_PPV_ARGS(&render));
  BYTE* data = nullptr;
  if (SUCCEEDED(result)) result = render->GetBuffer(capacity, &data);
  if (SUCCEEDED(result)) result = render->ReleaseBuffer(capacity, AUDCLNT_BUFFERFLAGS_SILENT);
  // Before the first sample of it can be recorded.
  if (SUCCEEDED(result)) SetEndpoint(Utf8FromUtf16(active_id.c_str()));
  buffer_.Clear();
  if (SUCCEEDED(result)) result = client->Start();
  if (FAILED(result)) return result;
  started = true;

  std::array<int16_t, 480> voice{};
  auto next_check = Clock::now();
  const HANDLE waits[] = {stop_, ready.handle};
  while (true) {
    const DWORD woken = WaitForMultipleObjects(2, waits, FALSE, 20);
    if (woken != WAIT_TIMEOUT && woken != WAIT_OBJECT_0 + 1) break;
    UINT32 waiting = 0;
    result = client->GetCurrentPadding(&waiting);
    if (FAILED(result)) return result;
    const UINT32 room = capacity - waiting;
    if (room > 0) {
      result = render->GetBuffer(room, &data);
      if (FAILED(result)) return result;
      auto* out = reinterpret_cast<int16_t*>(data);
      for (UINT32 done = 0; done < room;) {
        const UINT32 count = std::min(room - done, static_cast<UINT32>(voice.size()));
        buffer_.Read(voice.data(), count);
        for (UINT32 i = 0; i < count; ++i) out[(done + i) * 2] = out[(done + i) * 2 + 1] = voice[i];
        done += count;
      }
      result = render->ReleaseBuffer(room, 0);
      if (FAILED(result)) return result;
    }
    if (use_default && Clock::now() >= next_check) {
      next_check = Clock::now() + std::chrono::milliseconds(250);
      ComPtr<IMMDevice> current;
      std::wstring current_id;
      if (SUCCEEDED(get_device(current)) && SUCCEEDED(GetId(current.Get(), current_id)) && current_id != active_id) {
        client->Stop();
        return S_FALSE;
      }
    }
  }
  client->Stop();
  return S_OK;
}

void VoicePlayer::Run(const std::wstring& endpoint_id) {
  const ComApartment com;
  DWORD task = 0;
  const std::unique_ptr<void, decltype(&AvRevertMmThreadCharacteristics)> priority(
      AvSetMmThreadCharacteristicsW(L"Pro Audio", &task), AvRevertMmThreadCharacteristics);
  ComPtr<IMMDeviceEnumerator> enumerator;
  bool failed = FAILED(com.result) || FAILED(CreateEnumerator(enumerator));
  // As for the recording: an output that goes away fails a moment before Windows names the next one.
  bool ever = false;
  auto give_up = Clock::now();
  while (!failed) {
    bool started = false;
    const HRESULT result = Play(enumerator.Get(), endpoint_id, started);
    SetEndpoint("");
    if (result == S_OK) break;
    ever = ever || started;
    if (started) give_up = Clock::now() + std::chrono::seconds(5);
    if (FAILED(result)) {
      failed = !ever || Clock::now() >= give_up;
      if (!failed && WaitForSingleObject(stop_, 200) == WAIT_OBJECT_0) break;
    }
  }
  const std::lock_guard<std::mutex> lock(mutex_);
  failed_ = failed && WaitForSingleObject(stop_, 0) != WAIT_OBJECT_0;
}

}  // namespace audio_bridge
