import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// Calls [onStart] as soon as a finger rests on [child] (a press that is about to become a tap), before it
/// lifts; a finger that moves off to scroll starts nothing, or calls [onCancel] if it already started.
/// Doesn't take part in the gesture arena: [child]'s own taps and the list's scrolling work as before.
class PressStart extends StatefulWidget {
  const PressStart({required this.onStart, this.onCancel, required this.child, super.key});

  final VoidCallback onStart;

  /// The press [onStart] was called for turned into a scroll (or was taken by the system).
  final VoidCallback? onCancel;
  final Widget child;

  @override
  State<PressStart> createState() => _PressStartState();
}

class _PressStartState extends State<PressStart> {
  // A scroll gives itself away by moving within this time; a tap doesn't.
  static const _delay = Duration(milliseconds: 50);

  Timer? _timer;
  Offset _down = Offset.zero;

  /// [PressStart.onStart] was called for the finger that is down now.
  bool _started = false;

  void _fire() {
    _timer?.cancel();
    _timer = null;
    _started = true;
    widget.onStart();
  }

  void _cancel() {
    _timer?.cancel();
    _timer = null;
    if (_started) {
      _started = false;
      widget.onCancel?.call();
    }
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: (e) {
          // A right click (menu) or another mouse button doesn't open the video.
          if (e.buttons & kPrimaryButton == 0) return;
          _down = e.position;
          _started = false;
          _timer?.cancel();
          _timer = Timer(_delay, _fire);
        },
        onPointerMove: (e) {
          if ((e.position - _down).distance > kTouchSlop) _cancel();
        },
        onPointerUp: (_) {
          if (_timer != null) _fire();
          _started = false; // a tap: what started is wanted
        },
        onPointerCancel: (_) => _cancel(),
        child: widget.child,
      );
}
