// The phone's voice on the PC, minute by minute; built and run by test/audio_bridge_voice_buffer_test.dart.
#include "../../windows/runner/audio_bridge/voice_buffer.h"

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <vector>

using audio_bridge::VoiceBuffer;

namespace {
int failures = 0;
void Check(bool ok, const char* what, double value) {
  if (!ok) ++failures;
  std::printf("%s: %s (%.1f)\n", ok ? "ok" : "FAILED", what, value);
}

struct Phone {
  VoiceBuffer buffer;
  int16_t step[480];
  int at = 0;
  double due = 0;
  int last = 0, jump = 0;

  // 100 Hz, loud: from one sample to the next it moves by 105 at most.
  void Say(double ms) {
    due += ms * 48;
    std::vector<int16_t> data(static_cast<size_t>(due));
    due -= static_cast<double>(data.size());
    for (auto& s : data) s = static_cast<int16_t>(std::sin(2 * 3.14159265358979 * 100 * at++ / 48000.0) * 8000);
    if (!data.empty()) buffer.Write(data.data(), data.size());
  }

  // 10 ms of the speaker at a time, |ms| arriving before each; the steps without sound.
  int Play(int seconds, const std::function<double(int)>& ms) {
    int silent = 0;
    for (int i = 0; i < seconds * 100; ++i) {
      Say(ms(i));
      if (!buffer.Read(step, 480)) ++silent;
      for (int16_t s : step) {
        jump = std::max(jump, std::abs(s - last));
        last = s;
      }
    }
    return silent;
  }
};

double Steady(int) { return 10; }
}  // namespace

int main() {
  {
    VoiceBuffer b;
    std::vector<int16_t> in(9600);
    for (size_t i = 0; i < in.size(); ++i) in[i] = static_cast<int16_t>(i);
    b.Write(in.data(), in.size());
    std::vector<int16_t> out(4000);
    b.Read(out.data(), 480);
    // Windows asks for any number of samples.
    b.Read(out.data(), 441);
    b.Read(out.data() + 441, 7);
    b.Read(out.data() + 448, 1056);
    bool same = true;
    for (int i = 0; i < 1504; ++i) same = same && out[i] == 480 + i;
    Check(same, "the voice comes out exactly as it went in, in pieces of any size", out[0]);
  }
  {
    Phone p;
    p.Play(3, Steady);
    Check(p.Play(60, [](int i) { return i % 4 == 3 ? 40.0 : 0.0; }) == 0, "40 ms bursts play without gaps", 0);
  }
  {
    Phone p;
    p.Play(5, Steady);
    p.Play(1, [](int i) { return i < 30 ? 0.0 : i == 30 ? 310.0 : 10.0; });
    p.Play(3, Steady);
    Check(p.buffer.DelayMs() < 130, "a network hiccup does not leave the voice late", p.buffer.DelayMs());
    Check(p.jump < 200, "and leaving out what was late makes no click", p.jump);
  }
  {
    Phone p;
    p.Play(3, Steady);
    p.Play(60, [](int i) { return i % 300 < 15 ? 0.0 : i % 300 == 15 ? 160.0 : 10.0; });
    const int silent = p.Play(300, Steady);
    Check(silent == 0 && p.buffer.DelayMs() <= 60, "one bad minute does not leave the voice late for good",
          p.buffer.DelayMs());
  }
  for (double pace : {9.998, 10.002}) {
    Phone p;
    p.Play(3, [=](int) { return pace; });
    const int silent = p.Play(3600, [=](int) { return pace; });
    Check(silent == 0 && p.buffer.DelayMs() < 130, "an hour with another clock has no gaps and no growing delay",
          p.buffer.DelayMs());
  }
  {
    Phone p;
    p.Play(2, Steady);
    p.Play(1, [](int) { return 0.0; });
    Check(p.jump < 200, "a voice that stops fades out", p.jump);
    p.buffer.Clear();
    Check(p.buffer.DelayMs() == 0 && !p.buffer.Read(p.step, 480), "nothing is left of it", p.buffer.DelayMs());
  }
  {
    VoiceBuffer b;
    std::vector<int16_t> much(48000 * 5, 1000);
    b.Write(much.data(), much.size());
    Check(b.DelayMs() <= 2000, "a flood does not grow the memory", b.DelayMs());
  }
  return failures;
}
