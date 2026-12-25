import 'dart:async';

import 'package:flutter/gestures.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// The player's touch surface: taps, double taps, swipes and holds.
///
/// Flutter's own double-tap holds every single tap back ~300 ms to see if a second one follows, so the
/// controls came up late (MX and YouTube show them at once). Here every tap acts at once; a second tap
/// soon after and close by is a double tap (skip), and more quick taps keep skipping. The player undoes
/// the first tap's show/hide when it turns out to be a double tap.
///
/// A finger that rests on it is a hold ([onHoldStart] … [onHoldEnd]), only when [canHold] says so as the finger
/// comes down: otherwise a rest changes nothing, and a swipe after it or a slow tap still works.
class PlayerTapArea extends StatefulWidget {
  const PlayerTapArea({
    required this.onTap,
    required this.onDoubleTap,
    this.onScaleStart,
    this.onScaleUpdate,
    this.onScaleEnd,
    this.canHold,
    this.onHoldStart,
    this.onHoldEnd,
    super.key,
  });

  final ValueChanged<Offset> onTap;
  final ValueChanged<Offset> onDoubleTap;
  final GestureScaleStartCallback? onScaleStart;
  final GestureScaleUpdateCallback? onScaleUpdate;
  final GestureScaleEndCallback? onScaleEnd;
  final bool Function()? canHold;
  final VoidCallback? onHoldStart;

  /// The finger let go, or the system took the touch away. Can come without a start.
  final VoidCallback? onHoldEnd;

  @override
  State<PlayerTapArea> createState() => _PlayerTapAreaState();
}

class _PlayerTapAreaState extends State<PlayerTapArea> {
  Timer? _window;
  Offset? _last;

  void _onTapUp(TapUpDetails d) {
    final at = d.localPosition;
    final last = _last;
    final double = _window?.isActive == true && last != null && (at - last).distance <= kDoubleTapSlop;
    _last = at;
    _window?.cancel();
    _window = Timer(kDoubleTapTimeout, () => _last = null);
    double ? widget.onDoubleTap(at) : widget.onTap(at);
  }

  @override
  void dispose() {
    _window?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    behavior: HitTestBehavior.opaque,
    gestures: {
      _HoldRecognizer: GestureRecognizerFactoryWithHandlers<_HoldRecognizer>(
        () => _HoldRecognizer(() => widget.canHold?.call() ?? false),
        (r) => r
          ..onLongPressStart = ((_) => widget.onHoldStart?.call())
          ..onLongPressEnd = ((_) => widget.onHoldEnd?.call())
          ..onLongPressCancel = (() => widget.onHoldEnd?.call()),
      ),
    },
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: _onTapUp,
      onScaleStart: widget.onScaleStart,
      onScaleUpdate: widget.onScaleUpdate,
      onScaleEnd: widget.onScaleEnd,
    ),
  );
}

/// A long press that takes part only when [canHold] allows it, and gives way to a pinch.
class _HoldRecognizer extends LongPressGestureRecognizer {
  _HoldRecognizer(this.canHold);

  final bool Function() canHold;

  /// A finger is down; [_held] once it rested long enough.
  bool _down = false, _held = false;

  @override
  bool isPointerAllowed(PointerDownEvent event) => (_down || canHold()) && super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    // A second finger before the hold started: a pinch.
    if (_down && !_held) resolve(GestureDisposition.rejected);
    _down = true;
    super.addAllowedPointer(event);
  }

  @override
  void didExceedDeadline() {
    _held = true;
    super.didExceedDeadline();
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _down = _held = false;
    super.didStopTrackingLastPointer(pointer);
  }
}
