#ifndef RUNNER_AUDIO_BRIDGE_VOICE_PLAYER_H_
#define RUNNER_AUDIO_BRIDGE_VOICE_PLAYER_H_

#include <windows.h>
#include <mmdeviceapi.h>

#include <chrono>
#include <cstdint>
#include <mutex>
#include <string>
#include <thread>

#include "voice_buffer.h"

namespace audio_bridge {

// Plays the phone's voice on one of the PC's outputs: its speakers, or a virtual cable that other programs
// have as their microphone.
class VoicePlayer {
 public:
  ~VoicePlayer();
  // |endpoint_id| empty = the output Windows uses.
  HRESULT Start(const std::string& endpoint_id);
  void RequestStop();
  // 48 kHz, mono; from any thread.
  void Write(const int16_t* samples, size_t count) { buffer_.Write(samples, count); }
  // The voice comes out of |endpoint| now, or did a moment ago.
  bool SoundsOn(const std::string& endpoint);
  bool Failed();

 private:
  using Clock = std::chrono::steady_clock;

  void Run(const std::wstring& endpoint_id);
  // Plays until it is stopped (S_OK), another output becomes the default (S_FALSE) or it fails.
  HRESULT Play(IMMDeviceEnumerator* enumerator, const std::wstring& endpoint_id, bool& started);
  void SetEndpoint(const std::string& endpoint);

  // Start and RequestStop are called on the runner thread.
  HANDLE stop_ = nullptr;
  std::thread worker_;
  VoiceBuffer buffer_;
  std::mutex mutex_;
  std::string endpoint_;  // the last one it came out of
  bool playing_ = false;
  bool failed_ = false;
  Clock::time_point ended_{};
};

}  // namespace audio_bridge

#endif  // RUNNER_AUDIO_BRIDGE_VOICE_PLAYER_H_
