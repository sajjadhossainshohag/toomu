#ifndef RUNNER_AUDIO_BRIDGE_VOICE_BUFFER_H_
#define RUNNER_AUDIO_BRIDGE_VOICE_BUFFER_H_

#include <algorithm>
#include <array>
#include <climits>
#include <cstddef>
#include <cstdint>
#include <mutex>
#include <vector>

namespace audio_bridge {

// The phone's voice between the network and the PC's output (48 kHz, mono, 16 bit): SoundBuffer.kt the other
// way round, with the same rules. It keeps |spare_| at its lowest point in each second, follows the phone's
// clock by 0.4 %, cuts late sound out without a click, grows when it runs dry and tries less after a calm while.
class VoiceBuffer {
 public:
  void Write(const int16_t* samples, size_t count) {
    const std::lock_guard<std::mutex> lock(mutex_);
    const size_t from = count > kCapacity ? count - kCapacity : 0;
    const int added = static_cast<int>(count - from);
    if (size_ + added > kCapacity) Drop(size_ + added - kCapacity);
    for (size_t i = from; i < count; ++i) ring_[(head_ + static_cast<size_t>(size_) + i - from) % kCapacity] = samples[i];
    size_ += added;
  }

  // Any number of samples, silence where there are none. False when all of it is silence.
  bool Read(int16_t* out, size_t count) {
    const std::lock_guard<std::mutex> lock(mutex_);
    bool any = false;
    for (size_t i = 0; i < count; ++i) {
      if (used_ == kStep) {
        sounding_ = Next();
        used_ = 0;
      }
      any = any || sounding_;
      out[i] = step_[static_cast<size_t>(used_++)];
    }
    return any;
  }

  void Clear() {
    const std::lock_guard<std::mutex> lock(mutex_);
    head_ = size_ = 0;
    step_.fill(0);
    used_ = kStep;
    sounding_ = false;
    Restart();
    calm_ = 0;
    patience_ = kCalm;
    worst_ = INT_MAX;
    lowered_ = false;
  }

  int DelayMs() {
    const std::lock_guard<std::mutex> lock(mutex_);
    return (size_ + kStep - used_) / kMs;
  }

 private:
  static constexpr int kMs = 48;
  static constexpr int kStep = 10 * kMs;
  static constexpr int kMinSpare = 40 * kMs, kMaxSpare = 200 * kMs, kMore = 20 * kMs, kJump = 80 * kMs;
  static constexpr int kCapacity = 2000 * kMs - kStep;
  static constexpr int kNudge = 2;                      // samples of a step, while catching up
  static constexpr int kWindow = 100, kFirstWindow = 20;  // steps
  static constexpr int kCalm = 3000, kMaxCalm = 32 * kCalm;

  bool Next() {
    if (filling_) {
      if (size_ < spare_ + kStep) {
        step_.fill(0);
        return false;
      }
      filling_ = false;
      Take(kStep);
      for (int i = 0; i < kStep; ++i) At(i) = static_cast<int16_t>(At(i) * i / kStep);
      return true;
    }
    if (size_ < kStep + kNudge) {
      const int left = std::min(size_, kStep);
      Take(left);
      for (int i = 0; i < kStep; ++i) At(i) = i < left ? static_cast<int16_t>(At(i) * (left - 1 - i) / left) : int16_t{0};
      RanDry();
      return left > 0;
    }
    if (cut_ > 0) {
      BlendOver();
    } else {
      Take(kStep + nudge_);
    }
    lowest_ = std::min(lowest_, size_);
    if (++steps_ == window_) Settle();
    return true;
  }

  void RanDry() {
    spare_ = std::min(kMaxSpare, spare_ + kMore);
    if (lowered_) patience_ = std::min(kMaxCalm, patience_ * 2);
    lowered_ = false;
    calm_ = 0;
    worst_ = INT_MAX;
    Restart();
  }

  void Settle() {
    worst_ = std::min(worst_, lowest_);
    calm_ += steps_;
    if (calm_ >= patience_) {
      if (spare_ > kMinSpare && worst_ >= 2 * kMore) {
        spare_ = std::max(kMinSpare, spare_ - kMore);
        lowered_ = true;
      }
      calm_ = 0;
      worst_ = INT_MAX;
    }
    const int extra = lowest_ - spare_;
    nudge_ = extra > kJump ? 0 : extra > 10 * kMs ? kNudge : extra < -10 * kMs ? -kNudge : 0;
    if (extra > kJump) cut_ = extra;
    lowest_ = INT_MAX;
    steps_ = 0;
    window_ = kWindow;
  }

  // Leaves |cut_| samples out: the voice before them goes over into the voice after them.
  void BlendOver() {
    Take(kStep);
    const auto before = step_;
    Drop(std::min(cut_, size_ - kStep) - kStep);
    cut_ = 0;
    Take(kStep);
    for (int i = 0; i < kStep; ++i) {
      At(i) = static_cast<int16_t>((before[static_cast<size_t>(i)] * (kStep - i) + At(i) * i) / kStep);
    }
  }

  void Restart() {
    filling_ = true;
    nudge_ = cut_ = steps_ = 0;
    window_ = kFirstWindow;
    lowest_ = INT_MAX;
  }

  void Drop(int count) {
    head_ = (head_ + static_cast<size_t>(count)) % kCapacity;
    size_ -= count;
  }

  // |count| samples as one step, stretched by the difference when it is a nudge away.
  void Take(int count) {
    for (int i = 0; i < kStep; ++i) {
      if (count == kStep || count < kStep - kNudge) {
        At(i) = i < count ? Peek(i) : int16_t{0};
        continue;
      }
      const double spot = static_cast<double>(i) * (count - 1) / (kStep - 1);
      const int whole = static_cast<int>(spot);
      const int from = Peek(whole), to = Peek(std::min(whole + 1, count - 1));
      At(i) = static_cast<int16_t>(from + (to - from) * (spot - whole));
    }
    Drop(count);
  }

  int16_t& At(int i) { return step_[static_cast<size_t>(i)]; }
  int16_t Peek(int i) const { return ring_[(head_ + static_cast<size_t>(i)) % kCapacity]; }

  std::mutex mutex_;
  std::vector<int16_t> ring_ = std::vector<int16_t>(kCapacity);
  std::array<int16_t, kStep> step_{};
  size_t head_ = 0;
  int size_ = 0;
  int used_ = kStep;
  bool sounding_ = false;
  bool filling_ = true;
  bool lowered_ = false;
  int spare_ = kMinSpare;
  int nudge_ = 0;
  int cut_ = 0;
  int steps_ = 0;
  int window_ = kFirstWindow;
  int lowest_ = INT_MAX;
  int worst_ = INT_MAX;
  int calm_ = 0;
  int patience_ = kCalm;
};

}  // namespace audio_bridge

#endif  // RUNNER_AUDIO_BRIDGE_VOICE_BUFFER_H_
