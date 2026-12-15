import 'dart:async';

/// Passes values on at most once per [interval], for UI that follows a fast stream (the player reports its
/// position every frame; a seek bar needs ~10 updates a second). The first value goes through at once; values
/// during the wait that follows are held, and the last of them goes through when the wait ends, so the UI
/// always ends on the latest value (a paused video shows where it stopped, not where it was 0.1 s before).
class Throttle<T> {
  Throttle(this.onValue, {required this.interval});

  final void Function(T value) onValue;

  /// Takes effect from the next wait.
  Duration interval;

  Timer? _wait;
  bool _held = false;
  late T _pending;

  void add(T value) {
    if (_wait?.isActive ?? false) {
      _pending = value;
      _held = true;
      return;
    }
    onValue(value);
    _startWait();
  }

  void _startWait() {
    _wait = Timer(interval, () {
      if (!_held) return;
      _held = false;
      onValue(_pending);
      _startWait();
    });
  }

  /// Drops a held value and the wait: the next value goes through at once (after a seek, whose target is
  /// shown directly; a held value from before it would jump the bar back).
  void cancel() {
    _wait?.cancel();
    _wait = null;
    _held = false;
  }
}
