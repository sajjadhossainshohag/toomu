import 'dart:math' as math;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../../core/utils/device_profile.dart';
import '../../../services/video_session_service.dart';
import '../../../widgets/floating_video.dart';
import '../controllers/video_playback_controller.dart';

/// How the watch page's player moves between full width and the corner box (YouTube's minimize).
/// [t]: 0 = the full player, 1 = the corner box.
abstract final class PanelMotion {
  /// The video's box: from the full player straight to the corner box, shrinking as it goes.
  static Rect videoRect(Rect full, Rect corner, double t) => Rect.lerp(full, corner, t.clamp(0.0, 1.0))!;

  /// The black behind the player: solid on the watch page, then the app shows through under a ~60 % scrim
  /// that fades away on the way to the corner.
  static double scrim(double t) {
    if (t <= 0) return 1;
    if (t < 0.15) return 1 - 0.4 * t / 0.15;
    return 0.6 * (1 - (t - 0.15) / 0.85).clamp(0.0, 1.0);
  }

  /// The watch page under the player fades out early in the drag.
  static double details(double t) => (1 - t / 0.35).clamp(0.0, 1.0);

  /// Where a let-go panel goes: true = the corner. A flick wins; otherwise past 40 % of the way.
  static bool toCorner(double t, double velocity) {
    if (velocity > 900) return true;
    if (velocity < -900) return false;
    return t > 0.4 && velocity > -300;
  }

  /// The status bar's icons: white over the watch page's black; once the app shows through (the scrim under
  /// ~30 %), the app's own (dark on a light theme).
  static SystemUiOverlayStyle statusBar(double t, Brightness app) =>
      scrim(t) >= 0.3 || app == Brightness.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark;

  /// The rest of the way takes up to ~250 ms.
  static Duration settleTime(double distance) => Duration(milliseconds: (260 * distance.abs()).clamp(120, 260).round());
}

/// The upright watch page: the player on top, its details under it. Dragged down (or on back / the chevron)
/// the player shrinks continuously into the corner box over the app; opened from the corner box it grows
/// out of it. Only the player's box and the details' offset and fade change per frame.
class WatchPanel extends StatefulWidget {
  const WatchPanel({required this.height, required this.top, required this.player, required this.details, super.key});

  /// The player's height at full width (it follows the video's shape) and the status bar above it.
  final double height;
  final double top;
  final Widget player;
  final Widget details;

  /// The black behind the panel; the app shows through it while the player moves.
  static const scrimKey = ValueKey('watch-scrim');

  /// Makes [context]'s route hide the screens below it ([opaque]) or show them. Only between frames.
  static void setRouteOpaque(BuildContext context, bool opaque) {
    if (!context.mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive || route.overlayEntries.isEmpty) return;
    // While the route itself animates in or out, it decides (TransitionRoute sets the first entry's opacity).
    if (route.animation?.isCompleted != true) return;
    final entry = route.overlayEntries.first;
    if (entry.opaque != opaque) entry.opaque = opaque;
  }

  @override
  State<WatchPanel> createState() => _WatchPanelState();
}

class _WatchPanelState extends State<WatchPanel> with SingleTickerProviderStateMixin implements PlayerPanel {
  final _session = VideoSessionService.to;
  late final VideoPlaybackController _player = Get.find<VideoPlaybackController>();
  late final AnimationController _t;
  PanelGesture? _gesture;
  double _travel = 1;
  bool _dragging = false;

  /// Where the panel was when the finger took it (caught mid-way, it goes on from there).
  double _dragFrom = 0;

  /// Bumped by each new animation: a replaced one must not finish its work.
  int _run = 0;

  @override
  void initState() {
    super.initState();
    final fromCorner = _session.expandFromCorner && !DeviceProfile.reduceMotion;
    final gesture = fromCorner ? _session.expandGesture : null;
    _session
      ..expandFromCorner = false
      ..expandGesture = null;
    _t = AnimationController(vsync: this, value: fromCorner ? 1 : 0)..addListener(_moved);
    _moved();
    _player.panel = this;
    if (gesture != null) {
      _gesture = gesture..addListener(_follow); // first followed once the geometry is known
      _dragging = true;
    } else if (fromCorner) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _animateTo(0);
      });
    }
    SchedulerBinding.instance.addPostFrameCallback((_) => _syncRoute());
  }

  Rect _full = Rect.zero, _corner = Rect.zero;
  /// The player's own route: the one the hand-over closes.
  ModalRoute<dynamic>? _route;
  bool _placed = false;

  void _measure() {
    final media = MediaQuery.of(context);
    _full = Rect.fromLTWH(0, widget.top, media.size.width, widget.height);
    _corner = FloatingVideo.restRect(media.size, media.padding, left: _session.cornerLeft, top: _session.cornerTop);
    // The finger's way from full to the corner: down to the box, but never only a few pixels when the box was
    // moved up to the top (a small pull would throw the player into the corner).
    _travel = math.max(1.0, math.max(_corner.top - _full.top, (media.size.height - _full.top) * 0.4));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _measure();
    if (!_placed) {
      _placed = true;
      _follow();
    }
  }

  @override
  void didUpdateWidget(WatchPanel old) {
    super.didUpdateWidget(old);
    _measure();
  }

  @override
  void dispose() {
    _gesture?.removeListener(_follow);
    if (identical(_player.panel, this)) _player.panel = null;
    // Gone mid-way (turned to full screen, picture-in-picture): the controls must not stay hidden. After the
    // frame: the controls' Obx can't be marked dirty while the tree is being torn down.
    if (_t.value > 0) {
      final player = _player;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (player.panel == null) player.panelMoving.value = false;
      });
    }
    _t.dispose();
    super.dispose();
  }

  void _moved() {
    final moving = _t.value > 0;
    if (_player.panelMoving.value != moving) _player.panelMoving.value = moving;
  }

  /// Settled at full: the screens below aren't drawn. Moving: they show around the player.
  void _syncRoute({bool moving = false}) =>
      WatchPanel.setRouteOpaque(context, !moving && _t.value == 0 && !_dragging && !_t.isAnimating);

  void _follow() {
    final g = _gesture;
    if (g == null) return;
    final v = g.velocity;
    if (v != null) {
      g.removeListener(_follow);
      _gesture = null;
      release(v);
      return;
    }
    _t.value = (1 + g.dy / _travel).clamp(0.0, 1.0);
  }

  @override
  void drag(double dy) {
    _run++;
    _t.stop();
    if (!_dragging) {
      _dragging = true;
      _dragFrom = _t.value;
      _player.controlsVisible.value = false;
      _syncRoute();
    }
    _t.value = (_dragFrom + dy / _travel).clamp(0.0, 1.0);
  }

  @override
  void release(double velocity) {
    _dragging = false;
    _animateTo(PanelMotion.toCorner(_t.value, velocity) ? 1 : 0);
  }

  @override
  void collapse() {
    _player.controlsVisible.value = false;
    _animateTo(1);
  }

  Future<void> _animateTo(double target) async {
    final run = ++_run;
    _syncRoute(moving: target != _t.value);
    if (DeviceProfile.reduceMotion || _t.value == target) {
      _t.value = target;
    } else {
      // Not stopped by a new drag: a stopped TickerFuture never completes, and run says it was replaced.
      await _t.animateTo(target, duration: PanelMotion.settleTime(target - _t.value), curve: Curves.easeOutCubic);
    }
    if (!mounted || run != _run) return;
    if (target == 1) {
      // After the frame that draws it exactly on the corner box (this tick's): the box then takes over
      // at the same spot, with nothing between.
      if (DeviceProfile.reduceMotion) {
        _player.handOver(route: _route);
      } else {
        SchedulerBinding.instance.addPostFrameCallback((_) {
          if (mounted && run == _run) _player.handOver(route: _route);
        });
        SchedulerBinding.instance.ensureVisualUpdate();
      }
    } else {
      _syncRoute();
    }
  }

  @override
  Widget build(BuildContext context) {
    final full = _full, corner = _corner;
    final app = Theme.of(context).brightness;
    return AnimatedBuilder(
      animation: _t,
      builder: (context, _) {
        final t = _t.value;
        final video = PanelMotion.videoRect(full, corner, t);
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: PanelMotion.statusBar(t, app),
          child: Stack(
            children: <Widget>[
              Positioned.fill(
                child: IgnorePointer(
                  child: ColoredBox(
                    key: WatchPanel.scrimKey,
                    color: Colors.black.withValues(alpha: PanelMotion.scrim(t)),
                  ),
                ),
              ),
              // Laid out once at its full size; only moved along under the player and faded.
              Positioned(
                left: 0,
                right: 0,
                top: full.bottom,
                bottom: 0,
                child: IgnorePointer(
                  ignoring: t > 0,
                  child: Transform.translate(
                    offset: Offset(0, video.bottom - full.bottom),
                    child: Opacity(opacity: PanelMotion.details(t), child: widget.details),
                  ),
                ),
              ),
              Positioned.fromRect(
                rect: video,
                // The corner box's look (FloatingVideo), reached at the end: rounded, raised.
                child: PhysicalModel(
                  color: Colors.black,
                  elevation: 10 * t,
                  borderRadius: BorderRadius.circular(12 * t),
                  clipBehavior: t > 0 ? Clip.antiAlias : Clip.none,
                  child: widget.player,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
