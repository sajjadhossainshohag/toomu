#ifndef RUNNER_AUDIO_BRIDGE_AUDIO_BRIDGE_PLUGIN_H_
#define RUNNER_AUDIO_BRIDGE_AUDIO_BRIDGE_PLUGIN_H_

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include "voice_player.h"
#include "wasapi_capture.h"

namespace audio_bridge {

class AudioBridgePlugin {
 public:
  explicit AudioBridgePlugin(flutter::BinaryMessenger* messenger);
  ~AudioBridgePlugin();

 private:
  VoicePlayer voice_;
  WasapiCapture capture_;
  flutter::MethodChannel<flutter::EncodableValue> channel_;
};

}  // namespace audio_bridge

#endif  // RUNNER_AUDIO_BRIDGE_AUDIO_BRIDGE_PLUGIN_H_
