#include "audio_bridge_plugin.h"

#include <flutter/standard_method_codec.h>

namespace audio_bridge {

namespace {
std::mutex capture_mutex;
WasapiCapture* active_capture = nullptr;

std::mutex listener_mutex;
void (*listener)() = nullptr;

void TellListener() {
  const std::lock_guard<std::mutex> lock(listener_mutex);
  if (listener) listener();
}
}  // namespace

extern "C" __declspec(dllexport) size_t ToomuAudioBridgeRead(Frame* output,
                                                            size_t frames) {
  const std::lock_guard<std::mutex> lock(capture_mutex);
  return active_capture ? active_capture->ReadFrames(output, frames) : 0;
}

// |callback| is called from the recording's thread whenever new sound can be read. Once this returned for
// |on| = false it isn't any more; another callback set meanwhile (sharing again) stays.
extern "C" __declspec(dllexport) void ToomuAudioBridgeListen(void (*callback)(), bool on) {
  const std::lock_guard<std::mutex> lock(listener_mutex);
  if (on) {
    listener = callback;
  } else if (listener == callback) {
    listener = nullptr;
  }
}

AudioBridgePlugin::AudioBridgePlugin(flutter::BinaryMessenger* messenger)
    : capture_(&TellListener),
      channel_(messenger, "toomu/audio_bridge", &flutter::StandardMethodCodec::GetInstance()) {
  {
    const std::lock_guard<std::mutex> lock(capture_mutex);
    active_capture = &capture_;
  }
  using flutter::EncodableList;
  using flutter::EncodableMap;
  using flutter::EncodableValue;
  channel_.SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "listEndpoints") {
      std::vector<Endpoint> endpoints;
      const HRESULT hr = WasapiCapture::ListEndpoints(endpoints);
      if (FAILED(hr)) {
        result->Error("endpoints", "Check that Windows Audio is running and a sound output is enabled.",
                      EncodableValue(static_cast<int32_t>(hr)));
        return;
      }
      EncodableList list;
      for (const auto& endpoint : endpoints) {
        list.emplace_back(EncodableMap{
            {EncodableValue("id"), EncodableValue(endpoint.id)},
            {EncodableValue("name"), EncodableValue(endpoint.name)},
        });
      }
      result->Success(EncodableValue(list));
    } else if (call.method_name() == "startCapture") {
      const auto* endpoint = call.arguments() ? std::get_if<std::string>(call.arguments()) : nullptr;
      if (!endpoint) {
        result->Error("endpoint", "Select a Windows sound output.");
        return;
      }
      const HRESULT hr = capture_.Start(*endpoint);
      if (FAILED(hr)) {
        result->Error("start", "Could not start capture. Stop any active capture and try again.",
                      EncodableValue(static_cast<int32_t>(hr)));
      } else {
        result->Success();
      }
    } else if (call.method_name() == "stopCapture") {
      capture_.RequestStop();
      result->Success();
    } else if (call.method_name() == "captureStatus") {
      const auto status = capture_.GetStatus();
      result->Success(EncodableValue(EncodableMap{
          {EncodableValue("running"), EncodableValue(status.running)},
          {EncodableValue("endpoint"), EncodableValue(status.endpoint)},
          {EncodableValue("frames"), EncodableValue(status.frames)},
          {EncodableValue("discontinuities"), EncodableValue(status.discontinuities)},
          {EncodableValue("peak"), EncodableValue(status.peak)},
          {EncodableValue("error"), EncodableValue(status.error)},
      }));
    } else {
      result->NotImplemented();
    }
  });
}

AudioBridgePlugin::~AudioBridgePlugin() {
  channel_.SetMethodCallHandler(nullptr);
  const std::lock_guard<std::mutex> lock(capture_mutex);
  if (active_capture == &capture_) active_capture = nullptr;
}

}  // namespace audio_bridge
