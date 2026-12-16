import 'dart:math';

import 'package:flutter/gestures.dart' show DragStartBehavior, kTouchSlop;
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/utils/device_profile.dart';
import '../services/settings_service.dart';
import '../services/video_session_service.dart';

/// What a drag on the corner box does: grow the player back (up), or move the box (any other way).
enum CornerDrag { expand, move }

/// The minimized video in the bottom-right corner over every screen, like YouTube's: tap or drag it up to go
/// back to it (the player grows out of the box, WatchPanel), drag it elsewhere to move it.
class FloatingVideo extends StatefulWidget {
  const FloatingVideo({super.key});

  /// Where the box rests (also where the player screen shrinks to).
  static Rect restRect(Size screen, EdgeInsets padding, {required bool left, double? top}) {
    final width = min(screen.width * 0.46, 280.0);
    final height = width * 9 / 16;
    final highest = padding.top + 8;
    final lowest = max(highest, screen.height - padding.bottom - 8 - height);
    // Above the bottom tabs until the user moves it.
    final y = (top ?? screen.height - padding.bottom - 80 - height).clamp(highest, lowest);
    return Rect.fromLTWH(left ? 12 : screen.width - 12 - width, y, width, height);
  }

  @visibleForTesting
  static bool landsLeft(Rect dropped, double screenWidth, double velocityX) =>
      velocityX.abs() > 800 ? velocityX < 0 : dropped.center.dx < screenWidth / 2;

  /// Decided once the finger has moved [kTouchSlop]: mostly up (within ~35° of straight up) grows the player.
  @visibleForTesting
  static CornerDrag? dragIntent(Offset moved) {
    if (moved.distance < kTouchSlop) return null;
    return moved.dy < 0 && moved.dx.abs() < -moved.dy * 0.7 ? CornerDrag.expand : CornerDrag.move;
  }

  /// Which picture widget the corner video is on (a new one after each return to the app).
  @visibleForTesting
  static int surfaceOf(State<FloatingVideo> state) => (state as _FloatingVideoState)._surface;

  @override
  State<FloatingVideo> createState() => _FloatingVideoState();
}

class _FloatingVideoState extends State<FloatingVideo> with SingleTickerProviderStateMixin {
  final _session = VideoSessionService.to;
  late final AppLifecycleListener _life;
  late final AnimationController _shrink;
  late final Worker _minimizedWatch;
  /// Where a dropped box glides to its side from.
  Rect? _from;
  Rect _shown = Rect.zero;
  /// The finger's way so far, until it is clear whether it grows the player or moves the box.
  Offset _moved = Offset.zero;
  CornerDrag? _intent;
  /// Growing the player with the finger: the player screen follows this. The box's touch area stays
  /// (invisible) under the finger until it is let go.
  PanelGesture? _grow;
  /// Where the finger has it while dragging. Only the box's position listens: a setState per move built the
  /// video and its buttons again on every frame of the drag.
  final _dragged = ValueNotifier<Rect?>(null);
  int _surface = 0;

  @override
  void initState() {
    super.initState();
    _shrink = AnimationController(vsync: this, duration: const Duration(milliseconds: 300), value: 1);
    // The player screen shrank to exactly this box before handing over: the box shows at once, only its
    // buttons fade in.
    _minimizedWatch = ever(_session.minimized, (bool on) {
      _from = null;
      on && !DeviceProfile.reduceMotion ? _shrink.forward(from: 0) : _shrink.value = 1;
    });
    // Same rule as the full player: leaving the app pauses, unless background play is on (then audio only).
    _life = AppLifecycleListener(
      onPause: () {
        if (!_session.minimized.value) return;
        if (SettingsService.to.videoBackgroundPlay.value) {
          _session.setVideoEnabled(false);
        } else {
          _session.player.pause();
        }
      },
      onResume: () {
        // Android gave the video a new surface while the app was hidden; a picture widget made before
        // kept the old layout (the video in a corner or half the box, the rest blank).
        setState(() => _surface++);
        if (_session.minimized.value) _session.setVideoEnabled(true);
      },
    );
  }

  @override
  void dispose() {
    _minimizedWatch.dispose();
    _shrink.dispose();
    _life.dispose();
    _dragged.dispose();
    super.dispose();
  }

  void _drop(DragEndDetails d) {
    final dropped = _dragged.value;
    if (dropped == null) return;
    _dragged.value = null;
    setState(() {
      _session.cornerLeft = FloatingVideo.landsLeft(
        dropped,
        MediaQuery.sizeOf(context).width,
        d.velocity.pixelsPerSecond.dx,
      );
      _session.cornerTop = dropped.top;
      _from = DeviceProfile.reduceMotion ? null : dropped;
    });
    if (_from != null) _shrink.forward(from: 0);
  }

  void _panStart(DragStartDetails _) {
    _moved = Offset.zero;
    _intent = null;
  }

  void _panUpdate(DragUpdateDetails d) {
    if (_intent == null) {
      _moved += d.delta;
      final intent = FloatingVideo.dragIntent(_moved);
      if (intent == null) return;
      _intent = intent;
      if (intent == CornerDrag.move) {
        _dragged.value = _shown.shift(_moved);
      } else if (DeviceProfile.reduceMotion) {
        _session.reopen();
      } else {
        setState(() => _grow = PanelGesture()..move(_moved.dy));
        _session.reopen(gesture: _grow);
      }
      return;
    }
    final grow = _grow;
    if (grow != null) {
      grow.move(d.delta.dy);
    } else if (_intent == CornerDrag.move) {
      _dragged.value = _dragged.value?.shift(d.delta);
    }
  }

  void _panEnd(DragEndDetails d) {
    final grow = _grow;
    if (grow != null) {
      setState(() => _grow = null);
      grow.release(d.velocity.pixelsPerSecond.dy);
    } else {
      _drop(d);
    }
    _intent = null;
  }

  void _panCancel() {
    final grow = _grow;
    if (grow != null) {
      setState(() => _grow = null);
      grow.release(0);
    }
    _dragged.value = null;
    _intent = null;
  }

  @override
  Widget build(BuildContext context) => Obx(() {
    final shown = _session.minimized.value;
    if (!shown && _grow == null) return const SizedBox.shrink();
    final media = MediaQuery.of(context);
    final rest = FloatingVideo.restRect(media.size, media.padding, left: _session.cornerLeft, top: _session.cornerTop);
    return AnimatedBuilder(
      animation: Listenable.merge([_shrink, _dragged]),
      builder: (_, child) {
        final from = _from;
        _shown = _dragged.value ?? (from == null ? rest : Rect.lerp(from, rest, Curves.easeOutCubic.transform(_shrink.value))!);
        return Positioned.fromRect(
          rect: _shown,
          child: Material(
            // Growing the player: the screen draws the picture; only this touch area is left under the finger.
            type: shown ? MaterialType.canvas : MaterialType.transparency,
            color: Colors.black,
            elevation: shown ? 10 : 0,
            borderRadius: shown ? BorderRadius.circular(12) : null,
            clipBehavior: Clip.antiAlias,
            child: child,
          ),
        );
      },
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          if (shown)
            Video(
              key: ValueKey(_surface),
              controller: _session.video,
              controls: NoVideoControls,
              fill: Colors.black,
              pauseUponEnteringBackgroundMode: false,
              resumeUponEnteringForegroundMode: false,
              subtitleViewConfiguration: const SubtitleViewConfiguration(visible: false),
            )
          else
            const SizedBox.expand(),
          GestureDetector(
            key: const ValueKey('corner-touch'),
            behavior: HitTestBehavior.opaque,
            // The first move carries the way from the touch-down: the direction is known at once and the box
            // stays under the finger (from where the pan won, a box move or growing the player waited for
            // another touch slop on top of the pan's own).
            dragStartBehavior: DragStartBehavior.down,
            onTap: _session.reopen,
            onPanStart: _panStart,
            onPanUpdate: _panUpdate,
            onPanEnd: _panEnd,
            onPanCancel: _panCancel,
          ),
          if (shown)
            Align(
              alignment: Alignment.topRight,
              child: FadeTransition(
                opacity: _from != null ? kAlwaysCompleteAnimation : _shrink,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Obx(
                      () => _Button(
                        icon: _session.playing.value ? Icons.pause_rounded : Icons.play_arrow_rounded,
                        label: _session.playing.value ? 'Pause' : 'Play',
                        onTap: _session.player.playOrPause,
                      ),
                    ),
                    _Button(icon: Icons.close_rounded, label: 'Close', onTap: _session.stop),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  });
}

class _Button extends StatelessWidget {
  const _Button({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    child: InkResponse(
      onTap: onTap,
      radius: 20,
      child: Container(
        margin: const EdgeInsets.all(4),
        padding: const EdgeInsets.all(4),
        decoration: const BoxDecoration(color: Color(0x99000000), shape: BoxShape.circle),
        child: Icon(icon, color: Colors.white, size: 20),
      ),
    ),
  );
}
