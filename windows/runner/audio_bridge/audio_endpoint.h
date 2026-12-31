#ifndef RUNNER_AUDIO_BRIDGE_AUDIO_ENDPOINT_H_
#define RUNNER_AUDIO_BRIDGE_AUDIO_ENDPOINT_H_

#include <windows.h>
#include <mmdeviceapi.h>
#include <wrl/client.h>

#include <cstdio>
#include <memory>
#include <string>

namespace audio_bridge {

// What recording an output and playing on one have in common.

using Microsoft::WRL::ComPtr;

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

inline HRESULT CreateEnumerator(ComPtr<IMMDeviceEnumerator>& enumerator) {
  return CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_INPROC_SERVER,
                          IID_PPV_ARGS(&enumerator));
}

inline HRESULT GetId(IMMDevice* device, std::wstring& id) {
  LPWSTR raw = nullptr;
  const HRESULT result = device->GetId(&raw);
  const std::unique_ptr<wchar_t, decltype(&CoTaskMemFree)> owned(raw, CoTaskMemFree);
  if (SUCCEEDED(result)) id = raw;
  return result;
}

inline std::string CaptureError(const char* message, HRESULT result) {
  char code[16];
  std::snprintf(code, sizeof(code), "0x%08lX", static_cast<unsigned long>(result));
  return std::string(message) + " (" + code + ")";
}

// False for an id that can't be one; empty stays empty (the output Windows uses).
inline bool WideId(const std::string& id, std::wstring& wide) {
  wide.clear();
  if (id.empty()) return true;
  if (id.size() > 4096 || id.find('\0') != std::string::npos) return false;
  const int bytes = static_cast<int>(id.size());
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, id.data(), bytes, nullptr, 0);
  if (!length) return false;
  wide.resize(static_cast<size_t>(length));
  return MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, id.data(), bytes, wide.data(), length) != 0;
}

}  // namespace audio_bridge

#endif  // RUNNER_AUDIO_BRIDGE_AUDIO_ENDPOINT_H_
