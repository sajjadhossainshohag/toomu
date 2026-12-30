#include "audio_bridge_plugin.h"

#include <flutter/standard_method_codec.h>

namespace audio_bridge {

AudioBridgePlugin::AudioBridgePlugin(flutter::BinaryMessenger* messenger)
    : channel_(messenger, "toomu/audio_bridge", &flutter::StandardMethodCodec::GetInstance()) {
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
}

}  // namespace audio_bridge
