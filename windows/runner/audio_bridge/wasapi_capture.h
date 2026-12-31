#ifndef RUNNER_AUDIO_BRIDGE_WASAPI_CAPTURE_H_
#define RUNNER_AUDIO_BRIDGE_WASAPI_CAPTURE_H_

#include <windows.h>
#include <mmdeviceapi.h>

#include <array>
#include <cstdint>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace audio_bridge {

constexpr DWORD kSampleRate = 48000;
constexpr WORD kChannels = 2;
using Frame = std::array<int16_t, kChannels>;
static_assert(sizeof(Frame) == 4);

struct Endpoint {
  std::string id;
  std::string name;
};

struct CaptureStatus {
  bool running = false;
  std::string endpoint;
  std::string error;
  int64_t frames = 0;
  int64_t discontinuities = 0;
  double peak = 0;
};

class WasapiCapture {
 public:
  // |on_sound| is called on the recording's thread when there is something new to read.
  // |own_voice_on| says whether the phone's voice comes out of an output: that one then gives silence.
  WasapiCapture(void (*on_sound)(), bool (*own_voice_on)(const std::string& endpoint))
      : on_sound_(on_sound), own_voice_on_(own_voice_on) {}
  ~WasapiCapture();
  static HRESULT ListEndpoints(std::vector<Endpoint>& endpoints);
  HRESULT Start(const std::string& endpoint_id);
  void RequestStop();
  CaptureStatus GetStatus();
  size_t ReadFrames(Frame* output, size_t capacity);

 private:
  std::string Run(const std::wstring& endpoint_id);
  // Records one output until it is stopped (S_OK), another output becomes the default (S_FALSE) or it fails.
  HRESULT Record(IMMDeviceEnumerator* enumerator, const std::wstring& endpoint_id, bool& started, const char*& problem);
  void Store(const BYTE* input, size_t count, bool discontinuity);

  void (*const on_sound_)();
  bool (*const own_voice_on_)(const std::string& endpoint);
  // Start and RequestStop are called on the runner thread.
  HANDLE stop_ = nullptr;
  std::thread worker_;
  std::mutex mutex_;
  CaptureStatus status_;
  // Keep the newest 200 ms so a stalled consumer cannot grow latency or memory.
  std::array<Frame, kSampleRate / 5> frames_{};
  size_t next_ = 0;
  size_t available_ = 0;
};

}  // namespace audio_bridge

#endif  // RUNNER_AUDIO_BRIDGE_WASAPI_CAPTURE_H_
