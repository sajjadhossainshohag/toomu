#include "wasapi_capture.h"

#include <audioclient.h>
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
using Event = std::unique_ptr<void, decltype(&CloseHandle)>;

struct ComApartment {
  HRESULT result = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  ~ComApartment() {
    if (SUCCEEDED(result)) CoUninitialize();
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
    if (status_.running) return HRESULT_FROM_WIN32(ERROR_BUSY);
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
  if (discontinuity) {
    available_ = 0;
    ++status_.discontinuities;
  }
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

std::string WasapiCapture::Run(const std::wstring& endpoint_id) {
  const ComApartment com;
  if (FAILED(com.result)) return CaptureError("Could not start Windows audio", com.result);
  ComPtr<IMMDeviceEnumerator> enumerator;
  HRESULT result = CreateEnumerator(enumerator);
  if (FAILED(result)) return CaptureError("Check that the Windows Audio service is running", result);

  const bool use_default = endpoint_id.empty();
  const auto get_device = [&](ComPtr<IMMDevice>& device) {
    return use_default ? enumerator->GetDefaultAudioEndpoint(eRender, eMultimedia, &device)
                       : enumerator->GetDevice(endpoint_id.c_str(), &device);
  };
  const Event ready(CreateEventW(nullptr, FALSE, FALSE, nullptr), CloseHandle);
  if (!ready) return CaptureError("Could not create the audio capture event", HRESULT_FROM_WIN32(GetLastError()));
  const HANDLE events[] = {stop_, ready.get()};
  WAVEFORMATEX format{};
  format.wFormatTag = WAVE_FORMAT_PCM;
  format.nChannels = kChannels;
  format.nSamplesPerSec = kSampleRate;
  format.wBitsPerSample = 16;
  format.nBlockAlign = static_cast<WORD>(sizeof(Frame));
  format.nAvgBytesPerSec = kSampleRate * format.nBlockAlign;
  constexpr DWORD flags = AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK |
                          AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;

  while (WaitForSingleObject(stop_, 0) == WAIT_TIMEOUT) {
    ComPtr<IMMDevice> device;
    std::wstring active_id;
    result = get_device(device);
    if (SUCCEEDED(result)) result = GetId(device.Get(), active_id);
    if (FAILED(result)) return CaptureError("Enable a Windows sound output, then try again", result);
    ComPtr<IAudioClient> client;
    result = device->Activate(__uuidof(IAudioClient), CLSCTX_INPROC_SERVER, nullptr,
                              reinterpret_cast<void**>(client.GetAddressOf()));
    if (SUCCEEDED(result)) {
      result = client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, 0, 0, &format, nullptr);
    }
    if (FAILED(result)) {
      return CaptureError("Could not capture this output in shared mode. Try another Windows sound output", result);
    }
    ComPtr<IAudioCaptureClient> capture;
    result = client->SetEventHandle(ready.get());
    if (SUCCEEDED(result)) result = client->GetService(IID_PPV_ARGS(&capture));
    if (SUCCEEDED(result)) result = client->Start();
    if (FAILED(result)) return CaptureError("Could not start loopback capture. Try another sound output", result);
    {
      const std::lock_guard<std::mutex> lock(mutex_);
      status_.endpoint = Utf8FromUtf16(active_id.c_str());
    }
    bool changed = false;
    auto next_check = Clock::now();
    while (true) {
      const DWORD wait = WaitForMultipleObjects(2, events, FALSE, 250);
      if (wait == WAIT_OBJECT_0) break;
      if (wait == WAIT_FAILED) {
        result = HRESULT_FROM_WIN32(GetLastError());
        break;
      }
      if (wait == WAIT_OBJECT_0 + 1) {
        UINT32 pending = 0;
        while (SUCCEEDED(result = capture->GetNextPacketSize(&pending)) && pending &&
               WaitForSingleObject(stop_, 0) == WAIT_TIMEOUT) {
          BYTE* data = nullptr;
          UINT32 count = 0;
          DWORD packet_flags = 0;
          result = capture->GetBuffer(&data, &count, &packet_flags, nullptr, nullptr);
          if (FAILED(result) || result == AUDCLNT_S_BUFFER_EMPTY) break;
          const auto* pcm = packet_flags & AUDCLNT_BUFFERFLAGS_SILENT ? nullptr : data;
          Store(pcm, count,
                (packet_flags & AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY) != 0);
          result = capture->ReleaseBuffer(count);
          if (FAILED(result)) break;
        }
      }
      if (use_default && (FAILED(result) || Clock::now() >= next_check)) {
        next_check = Clock::now() + std::chrono::milliseconds(250);
        ComPtr<IMMDevice> current;
        std::wstring current_id;
        const HRESULT current_result = get_device(current);
        changed = SUCCEEDED(current_result) && SUCCEEDED(GetId(current.Get(), current_id)) &&
                  current_id != active_id;
      }
      if (changed || FAILED(result)) break;
    }
    client->Stop();
    if (changed) {
      Store(nullptr, 0, true);
    } else if (FAILED(result)) {
      return CaptureError("Windows stopped providing audio. Check the sound output and start capture again", result);
    } else {
      break;
    }
  }
  return {};
}

}  // namespace audio_bridge
