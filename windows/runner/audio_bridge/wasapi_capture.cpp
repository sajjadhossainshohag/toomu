#include "wasapi_capture.h"

#include <audioclient.h>
#include <avrt.h>
#include <mmdeviceapi.h>
#include <wrl/client.h>
#include <initguid.h>
#include <functiondiscoverykeys_devpkey.h>

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <system_error>
#include <utility>

#include "../utils.h"

namespace audio_bridge {
namespace {

using Microsoft::WRL::ComPtr;
using Clock = std::chrono::steady_clock;

struct ComApartment {
  HRESULT result = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  ~ComApartment() {
    if (SUCCEEDED(result)) CoUninitialize();
  }
};

struct Event {
  HANDLE handle = CreateEventW(nullptr, FALSE, FALSE, nullptr);
  ~Event() {
    if (handle) CloseHandle(handle);
  }
};

struct Property {
  PROPVARIANT value{};
  ~Property() { PropVariantClear(&value); }
};

HRESULT CreateEnumerator(ComPtr<IMMDeviceEnumerator>& enumerator) {
  return CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_INPROC_SERVER,
                          IID_PPV_ARGS(&enumerator));
}

HRESULT GetId(IMMDevice* device, std::wstring& id) {
  LPWSTR raw = nullptr;
  const HRESULT result = device->GetId(&raw);
  const std::unique_ptr<wchar_t, decltype(&CoTaskMemFree)> owned(raw, CoTaskMemFree);
  if (SUCCEEDED(result)) id = raw;
  return result;
}

std::string CaptureError(const char* message, HRESULT result) {
  char code[16];
  std::snprintf(code, sizeof(code), "0x%08lX", static_cast<unsigned long>(result));
  return std::string(message) + " (" + code + ")";
}

}  // namespace

WasapiCapture::~WasapiCapture() {
  RequestStop();
  if (worker_.joinable()) worker_.join();
  if (stop_) CloseHandle(stop_);
}

HRESULT WasapiCapture::ListEndpoints(std::vector<Endpoint>& endpoints) {
  ComPtr<IMMDeviceEnumerator> enumerator;
  HRESULT result = CreateEnumerator(enumerator);
  if (FAILED(result)) return result;
  ComPtr<IMMDeviceCollection> devices;
  result = enumerator->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, &devices);
  if (FAILED(result)) return result;
  UINT count = 0;
  result = devices->GetCount(&count);
  if (FAILED(result)) return result;
  for (UINT i = 0; i < count; ++i) {
    ComPtr<IMMDevice> device;
    std::wstring id;
    if (FAILED(devices->Item(i, &device)) || FAILED(GetId(device.Get(), id))) continue;
    ComPtr<IPropertyStore> properties;
    Property name;
    std::string label = "Windows audio output";
    if (SUCCEEDED(device->OpenPropertyStore(STGM_READ, &properties)) &&
        SUCCEEDED(properties->GetValue(PKEY_Device_FriendlyName, &name.value)) &&
        name.value.vt == VT_LPWSTR && name.value.pwszVal) {
      label = Utf8FromUtf16(name.value.pwszVal);
    }
    endpoints.push_back({Utf8FromUtf16(id.c_str()), std::move(label)});
  }
  return S_OK;
}

HRESULT WasapiCapture::Start(const std::string& endpoint_id) {
  {
    const std::lock_guard<std::mutex> lock(mutex_);
    // One that was asked to stop but hasn't yet (the phone left and came back) is waited for below.
    if (status_.running && WaitForSingleObject(stop_, 0) != WAIT_OBJECT_0) return HRESULT_FROM_WIN32(ERROR_BUSY);
  }
  std::wstring id;
  if (!endpoint_id.empty()) {
    if (endpoint_id.size() > 4096 || endpoint_id.find('\0') != std::string::npos) return E_INVALIDARG;
    const int bytes = static_cast<int>(endpoint_id.size());
    const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, endpoint_id.data(), bytes,
                                           nullptr, 0);
    if (!length) return E_INVALIDARG;
    id.resize(static_cast<size_t>(length));
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, endpoint_id.data(), bytes,
                             id.data(), length)) return E_INVALIDARG;
  }
  if (worker_.joinable()) worker_.join();
  if (!stop_) stop_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!stop_ || !ResetEvent(stop_)) return HRESULT_FROM_WIN32(GetLastError());
  {
    const std::lock_guard<std::mutex> lock(mutex_);
    status_ = {};
    status_.running = true;
    available_ = 0;
  }
  try {
    worker_ = std::thread([this, id = std::move(id)] {
      auto error = Run(id);
      const std::lock_guard<std::mutex> lock(mutex_);
      if (WaitForSingleObject(stop_, 0) != WAIT_OBJECT_0) status_.error = std::move(error);
      status_.running = false;
      status_.peak = 0;
      available_ = 0;
    });
  } catch (const std::system_error&) {
    const std::lock_guard<std::mutex> lock(mutex_);
    status_.running = false;
    return HRESULT_FROM_WIN32(ERROR_NOT_ENOUGH_MEMORY);
  }
  return S_OK;
}

void WasapiCapture::RequestStop() {
  if (stop_) SetEvent(stop_);
}

CaptureStatus WasapiCapture::GetStatus() {
  const std::lock_guard<std::mutex> lock(mutex_);
  auto snapshot = status_;
  status_.peak = 0;
  return snapshot;
}

size_t WasapiCapture::ReadFrames(Frame* output, size_t capacity) {
  const std::lock_guard<std::mutex> lock(mutex_);
  const size_t count = std::min(available_, capacity);
  size_t offset = (next_ + frames_.size() - available_) % frames_.size();
  for (size_t i = 0; i < count; ++i) {
    output[i] = frames_[offset];
    offset = (offset + 1) % frames_.size();
  }
  available_ -= count;
  return count;
}

void WasapiCapture::Store(const BYTE* input, size_t count, bool discontinuity) {
  const std::lock_guard<std::mutex> lock(mutex_);
  if (discontinuity) ++status_.discontinuities;
  status_.frames += static_cast<int64_t>(count);
  const size_t kept = std::min(count, frames_.size());
  int peak = 0;
  for (size_t i = count - kept; i < count; ++i) {
    Frame& frame = frames_[next_];
    if (input) {
      std::memcpy(&frame, input + i * sizeof(Frame), sizeof(Frame));
      peak = std::max({peak, std::abs(static_cast<int>(frame[0])),
                      std::abs(static_cast<int>(frame[1]))});
    } else {
      frame = {};
    }
    next_ = (next_ + 1) % frames_.size();
  }
  available_ = std::min(available_ + kept, frames_.size());
  status_.peak = std::max(status_.peak, peak / 32768.0);
}

HRESULT WasapiCapture::Record(IMMDeviceEnumerator* enumerator, const std::wstring& endpoint_id, bool& started,
                              const char*& problem) {
  const bool use_default = endpoint_id.empty();
  const auto get_device = [&](ComPtr<IMMDevice>& device) {
    return use_default ? enumerator->GetDefaultAudioEndpoint(eRender, eMultimedia, &device)
                       : enumerator->GetDevice(endpoint_id.c_str(), &device);
  };
  ComPtr<IMMDevice> device;
  std::wstring active_id;
  problem = "Enable a Windows sound output, then try again";
  HRESULT result = get_device(device);
  if (SUCCEEDED(result)) result = GetId(device.Get(), active_id);
  if (FAILED(result)) return result;

  problem = "Could not record this sound output. Try another one";
  WAVEFORMATEX format{};
  format.wFormatTag = WAVE_FORMAT_PCM;
  format.nChannels = kChannels;
  format.nSamplesPerSec = kSampleRate;
  format.wBitsPerSample = 16;
  format.nBlockAlign = static_cast<WORD>(sizeof(Frame));
  format.nAvgBytesPerSec = kSampleRate * format.nBlockAlign;
  constexpr DWORD flags = AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
                          AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
  constexpr REFERENCE_TIME buffer = 2000000;  // 200 ms, in 100 ns
  const Event ready;  // declared first: the client may signal it until it is released
  ComPtr<IAudioClient> client;
  ComPtr<IAudioCaptureClient> capture;
  const auto open = [&](bool signalled) {
    HRESULT opened = device->Activate(__uuidof(IAudioClient), CLSCTX_INPROC_SERVER, nullptr,
                                      reinterpret_cast<void**>(client.ReleaseAndGetAddressOf()));
    if (SUCCEEDED(opened)) {
      opened = client->Initialize(AUDCLNT_SHAREMODE_SHARED,
                                  flags | (signalled ? AUDCLNT_STREAMFLAGS_EVENTCALLBACK : 0), buffer, 0, &format,
                                  nullptr);
    }
    if (SUCCEEDED(opened) && signalled) opened = client->SetEventHandle(ready.handle);
    return opened;
  };
  // Windows says when there is sound: a wait by the clock is late, more so while the window is minimized.
  result = ready.handle ? open(true) : E_HANDLE;
  if (FAILED(result)) result = open(false);
  if (SUCCEEDED(result)) result = client->GetService(IID_PPV_ARGS(&capture));
  if (SUCCEEDED(result)) result = client->Start();
  if (FAILED(result)) return result;
  {
    const std::lock_guard<std::mutex> lock(mutex_);
    status_.endpoint = Utf8FromUtf16(active_id.c_str());
  }
  started = true;
  problem = "Windows stopped providing sound. Check the sound output, then share again";

  auto next_check = Clock::now();
  const HANDLE waits[] = {stop_, ready.handle};
  const DWORD wait_count = ready.handle ? 2 : 1;
  while (true) {
    // Looked at every 10 ms anyway: Windows before 10 1703 and some drivers never signal it for loopback.
    const DWORD woken = WaitForMultipleObjects(wait_count, waits, FALSE, 10);
    if (woken != WAIT_TIMEOUT && woken != WAIT_OBJECT_0 + 1) break;
    bool heard = false;
    UINT32 pending = 0;
    while (SUCCEEDED(result = capture->GetNextPacketSize(&pending)) && pending) {
      BYTE* data = nullptr;
      UINT32 count = 0;
      DWORD packet_flags = 0;
      result = capture->GetBuffer(&data, &count, &packet_flags, nullptr, nullptr);
      if (FAILED(result) || result == AUDCLNT_S_BUFFER_EMPTY) break;
      Store(packet_flags & AUDCLNT_BUFFERFLAGS_SILENT ? nullptr : data, count,
            (packet_flags & AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY) != 0);
      heard = true;
      result = capture->ReleaseBuffer(count);
      if (FAILED(result)) break;
    }
    if (FAILED(result)) return result;
    if (heard) on_sound_();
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

std::string WasapiCapture::Run(const std::wstring& endpoint_id) {
  const ComApartment com;
  if (FAILED(com.result)) return CaptureError("Could not start Windows audio", com.result);
  DWORD task = 0;
  const std::unique_ptr<void, decltype(&AvRevertMmThreadCharacteristics)> priority(
      AvSetMmThreadCharacteristicsW(L"Audio", &task), AvRevertMmThreadCharacteristics);
  ComPtr<IMMDeviceEnumerator> enumerator;
  HRESULT result = CreateEnumerator(enumerator);
  if (FAILED(result)) return CaptureError("Check that the Windows Audio service is running", result);

  // An output that goes away (headphones unplugged, its format changed in Settings) fails here a moment
  // before Windows names the next one, so what worked once is tried again for a while.
  bool ever = false;
  auto give_up = Clock::now();
  while (true) {
    bool started = false;
    const char* problem = "";
    result = Record(enumerator.Get(), endpoint_id, started, problem);
    if (result == S_OK) return {};
    ever = ever || started;
    if (started) give_up = Clock::now() + std::chrono::seconds(5);
    if (FAILED(result)) {
      if (!ever || Clock::now() >= give_up) return CaptureError(problem, result);
      if (WaitForSingleObject(stop_, 200) == WAIT_OBJECT_0) return {};
    }
  }
}

}  // namespace audio_bridge
