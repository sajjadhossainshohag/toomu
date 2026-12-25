import 'dart:async';
import 'dart:math' as math;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:get/get.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../../core/theme/brand_colors.dart';
import '../../../core/theme/color_constants.dart';
import '../../../core/theme/design_metrics.dart';
import '../../../core/utils/chapters.dart';
import '../../../core/utils/decode_size.dart';
import '../../../core/utils/formatters.dart';
import '../../../widgets/obx_select.dart';
import '../../../widgets/option_sheet.dart';
import '../../../services/data_saver_service.dart';
import '../../../widgets/data_saver_badge.dart';
import '../controllers/video_playback_controller.dart';
import 'player_tap_area.dart';
import 'watch_details.dart';
import 'watch_panel.dart';
import '../../../services/watch_together_service.dart';

/// Full-screen MX-style player.
class VideoPlayerView extends GetView<VideoPlaybackController> {
  const VideoPlayerView({super.key});

  /// The seek bar's own layer and the playing time: all that a position report builds again.
  @visibleForTesting
  static const progressKey = ValueKey('player-progress');
  @visibleForTesting
  static const timeKey = ValueKey('player-time');

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // Locked: back does nothing (like MX); unlock first.
        if (controller.locked.value) {
          controller.showControls();
          return;
        }
        controller.back();
      },
      child: Scaffold(
        // See-through: the watch page shows the app around the player while it moves to the corner.
        backgroundColor: Colors.transparent,
        body: LayoutBuilder(
          builder: (context, constraints) => Obx(() {
            final String? youtubeId = controller.items.isEmpty ? null : controller.current.youtubeId;
            // Upright with a YouTube video: the player on top and the watch page under it, like YouTube.
            final bool watch =
                youtubeId != null && constraints.maxHeight > constraints.maxWidth && !controller.inPip.value;
            // Like YouTube: the player takes the video's shape, from 16:9 (wider videos are letterboxed) to 4:5.
            final double aspect = (controller.videoAspect.value ?? 16 / 9).clamp(4 / 5, 16 / 9);
            final Size box = watch ? Size(constraints.maxWidth, constraints.maxWidth / aspect) : constraints.biggest;
            controller.viewSize = box;
            controller.screenSize = constraints.biggest;
            controller.watching = watch;
            controller.viewTop = watch ? MediaQuery.paddingOf(context).top : 0;
            if (Get.isRegistered<DataSaverService>()) DataSaverService.to.playerView(box, MediaQuery.devicePixelRatioOf(context));
            // The status bar shows over the watch page, like YouTube; full screen hides the bars.
            controller.showSystemBars(watch);
            final content = _player(context, box, watch);
            if (!watch) {
              // Full screen: nothing of the app below shows (the route itself lets it, for the watch page).
              SchedulerBinding.instance.addPostFrameCallback((_) => WatchPanel.setRouteOpaque(context, true));
              return ColoredBox(
                color: ColorConstants.black,
                child: SizedBox.fromSize(size: box, child: content),
              );
            }
            // The box is at the top: the screen's bottom inset (gesture bar) belongs to the details below.
            // removeTop too: the top bar must not move down by the status bar a second time.
            final player = MediaQuery.removePadding(context: context, removeTop: true, removeBottom: true, child: content);
            final details = WatchDetails(key: ValueKey(youtubeId), videoId: youtubeId);
            // The status bar's icons are the panel's (white over the watch page, the app's once it shows).
            // The height changes once the video's shape is known: it slides there, like YouTube's.
            return TweenAnimationBuilder<double>(
              tween: Tween<double>(end: box.height),
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeOutCubic,
              // Swiped down, back or the chevron: the player shrinks into the corner over the app.
              builder: (_, height, _) => WatchPanel(
                height: height,
                top: MediaQuery.paddingOf(context).top,
                player: player,
                details: details,
              ),
            );
          }),
        ),
      ),
    );
  }

  // Our own size and scaler: media_kit's default shrinks captions by sqrt(box area / 1920×1080), ~6 px in the
  // small player. YouTube's look: white on a dark box, ~15 px upright, ~21 px full screen on a phone.
  static SubtitleViewConfiguration captions(Size box, TextScaler system) => SubtitleViewConfiguration(
    style: TextStyle(
      fontSize: (box.shortestSide * 0.055).clamp(15.0, 28.0),
      height: 1.3,
      color: Colors.white,
      fontWeight: FontWeight.w500,
      backgroundColor: const Color(0xBF080808),
    ),
    textScaler: system,
    padding: EdgeInsets.fromLTRB(16, 0, 16, box.shortestSide * 0.06),
  );

  Widget _player(BuildContext context, Size box, bool compact) => Stack(
    fit: StackFit.expand,
    children: <Widget>[
      // Video (zoom = pinch; fit/aspect = aspect button). The zoom wraps the same Video widget, so a pinch
      // only scales it each frame instead of building the video view again.
      Obx(
        () => controller.exiting.value
            ? const SizedBox.expand()
            : ClipRect(
                child: _Zoom(
                  // The same video view across turns (no black frame while it is made again). Phones that kept
                  // Flutter's old surface size after turning are fixed natively (MainActivity, StaleLayout).
                  child: Video(
                    controller: controller.video,
                    controls: NoVideoControls,
                    fill: ColorConstants.black,
                    // The controller decides (PiP / background play / pause).
                    pauseUponEnteringBackgroundMode: false,
                    resumeUponEnteringForegroundMode: false,
                    fit: controller.fit.value.boxFit,
                    aspectRatio: controller.fit.value.aspect,
                    subtitleViewConfiguration: captions(box, MediaQuery.textScalerOf(context)),
                  ),
                ),
              ),
      ),

      // Audio only: the video's picture (or a headphones sign) instead of a black screen.
      const _AudioOnlyCover(),

      // Everything below is hidden in picture-in-picture.
      Obx(
        () => controller.inPip.value
            ? const SizedBox.shrink()
            : Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  // Gestures. Taps act at once (no wait for a possible double tap).
                  PlayerTapArea(
                    onTap: controller.onTap,
                    onDoubleTap: controller.onDoubleTap,
                    onScaleStart: controller.onScaleStart,
                    onScaleUpdate: controller.onScaleUpdate,
                    onScaleEnd: controller.onScaleEnd,
                    canHold: () => controller.canHold,
                    onHoldStart: controller.startHold,
                    onHoldEnd: controller.endHold,
                  ),

                  // On its way to or from the corner box, the box is too small for them (and they're hidden).
                  Obx(
                    () => controller.panelMoving.value
                        ? const SizedBox.shrink()
                        : Stack(
                            fit: StackFit.expand,
                            children: <Widget>[
                              const _SkipRipples(),
                              // With the controls up, the play/pause button is the loader.
                              Obx(
                                () => controller.buffering.value && !controller.controlsVisible.value
                                    ? const Center(child: CircularProgressIndicator(color: Colors.white))
                                    : const SizedBox.shrink(),
                              ),
                              _Controls(compact: compact),
                              const _GestureFeedbackCard(),
                              const _HoldChip(),
                              _ResumedChip(compact: compact),
                            ],
                          ),
                  ),
                ],
              ),
      ),
    ],
  );
}

/// Scales the video with the pinch; the video widget itself stays the same.
class _Zoom extends GetView<VideoPlaybackController> {
  const _Zoom({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Obx(() => Transform.scale(scale: controller.zoom.value, child: child));
}

// ------------------------------------------------------------------ controls

class _Controls extends GetView<VideoPlaybackController> {
  const _Controls({required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final visible = controller.controlsVisible.value;
      final locked = controller.locked.value;
      return IgnorePointer(
        // Just shown by a tap: a second tap is a double tap (skip), not a press on the button now under it.
        ignoring: !visible || controller.tapWindow.value,
        child: AnimatedOpacity(
          // Up at once like MX; away a little slower.
          duration: Duration(milliseconds: visible ? 100 : 200),
          opacity: visible ? 1 : 0,
          child: locked ? const _LockedOverlay() : _FullControls(compact: compact),
        ),
      );
    });
  }
}

class _LockedOverlay extends GetView<VideoPlaybackController> {
  const _LockedOverlay();

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(left: 24),
        child: _CircleButton(icon: Icons.lock_rounded, onTap: controller.toggleLock, size: 54),
      ),
    ),
  );
}

class _FullControls extends GetView<VideoPlaybackController> {
  const _FullControls({required this.compact});

  // The small player above the watch page: the title is below it, and full screen replaces lock/aspect.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    const scrim = [Color(0xB3000000), Color(0x00000000)];
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // Top bar.
        Align(
          alignment: Alignment.topCenter,
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: scrim),
            ),
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: EdgeInsets.fromLTRB(4, 4, 8, compact ? 4 : 24),
                child: Row(
                  children: <Widget>[
                    if (compact)
                      IconButton(
                        onPressed: controller.minimize,
                        tooltip: 'Minimize',
                        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
                        icon: const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white, size: 30),
                      )
                    else
                      IconButton(
                        // Not Get.back: that closes at once, turning the
                        // screen upright during the close animation.
                        onPressed: controller.exit,
                        tooltip: 'Back',
                        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
                        icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                      ),
                    if (compact)
                      const Spacer()
                    else
                      Expanded(
                        child: Obx(
                          () => Text(
                            controller.current.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    const _TopActions(),
                  ],
                ),
              ),
            ),
          ),
        ),

        // Centre play/pause + prev/next.
        Center(
          child: Obx(
            () => Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _CircleButton(icon: Icons.skip_previous_rounded, onTap: controller.previous, size: compact ? 40 : 48),
                SizedBox(width: compact ? 22 : 28),
                _CircleButton(
                  icon: controller.playing.value ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  onTap: controller.playPause,
                  size: compact ? 54 : 68,
                  filled: true,
                  busy: controller.buffering.value,
                ),
                SizedBox(width: compact ? 22 : 28),
                _CircleButton(
                  icon: Icons.skip_next_rounded,
                  onTap: controller.canSkipNext ? controller.next : null,
                  size: compact ? 40 : 48,
                ),
              ],
            ),
          ),
        ),

        // Bottom bar: seek bar + lock / aspect.
        Align(
          alignment: Alignment.bottomCenter,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(begin: Alignment.bottomCenter, end: Alignment.topCenter, colors: scrim),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: EdgeInsets.fromLTRB(12, compact ? 4 : 24, compact ? 4 : 12, compact ? 0 : 8),
                child: compact
                    // In a Column like the full layout's: in a bare Row the Slider takes the whole player's height.
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              const Expanded(child: _SeekBar()),
                              _IconAction(
                                icon: Icons.fullscreen_rounded,
                                onTap: controller.rotate,
                                tooltip: 'Full screen',
                              ),
                            ],
                          ),
                        ],
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          const _SeekBar(),
                          Row(
                            children: <Widget>[
                              _IconAction(icon: Icons.lock_open_rounded, onTap: controller.toggleLock, tooltip: 'Lock'),
                              const Expanded(child: RepaintBoundary(child: _ChapterButton())),
                              Obx(
                                () => _IconAction(
                                  icon: controller.fit.value.icon,
                                  onTap: controller.cycleFit,
                                  tooltip: 'Aspect: ${controller.fit.value.label}',
                                ),
                              ),
                              // Out of the top bar: where YouTube keeps its full-screen button.
                              _IconAction(icon: Icons.screen_rotation_rounded, onTap: controller.rotate, tooltip: 'Rotate'),
                            ],
                          ),
                        ],
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The top bar's buttons: only the ones used every day (the quality when there are some to pick, subtitles when
/// the video has some, picture-in-picture where the phone has it, ⋮). Speed, audio, background play, Watch together and
/// Play on TV are in the ⋮ sheet
/// ([VideoPlaybackController.moreActions]).
class _TopActions extends GetView<VideoPlaybackController> {
  const _TopActions();

  @override
  Widget build(BuildContext context) => Obx(() {
    final private = controller.isPrivate;
    final quality = controller.qualityLabel;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const DataSaverBadge(),
        if (quality != null) _QualityButton(label: quality, onTap: controller.pickQuality),
        if (controller.hasSubtitles)
          _IconAction(
            icon: controller.subtitlesOn ? Icons.closed_caption_rounded : Icons.closed_caption_off_outlined,
            onTap: controller.pickSubtitle,
            tooltip: 'Subtitles',
            active: controller.subtitlesOn,
          ),
        if (controller.pipSupported.value)
          _IconAction(
            icon: Icons.picture_in_picture_alt_rounded,
            onTap: controller.enterPip,
            tooltip: 'Picture-in-picture',
          ),
        _IconAction(
          icon: Icons.more_vert_rounded,
          onTap: controller.moreActions,
          tooltip: 'More',
          // A room is on: shown on ⋮, where Watch together is.
          active: !private && WatchTogetherService.to.role.value != TogetherRole.none,
        ),
      ],
    );
  });
}

/// The seek bar and the times beside it. Only its moving parts follow the position, each in its own layer: the
/// bar ([VideoPlayerView.progressKey]) up to 10 times a second, the time when its second changes; nothing
/// around them (the controls, the video) is built or painted again for it.
class _SeekBar extends GetView<VideoPlaybackController> {
  const _SeekBar();

  static const time = TextStyle(
    color: Colors.white,
    fontSize: 12.5,
    fontWeight: FontWeight.w600,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  @override
  Widget build(BuildContext context) => Row(
    children: <Widget>[
      RepaintBoundary(
        child: ObxSelect<int>(
          key: VideoPlayerView.timeKey,
          select: () => controller.position.value.inSeconds,
          builder: (_, s) => Text(Formatters.duration(Duration(seconds: s)), style: time),
        ),
      ),
      const Expanded(child: RepaintBoundary(key: VideoPlayerView.progressKey, child: _SeekSlider())),
      Obx(() => Text(Formatters.duration(controller.duration.value), style: time)),
    ],
  );
}

/// How often the bar is drawn between position reports, so it glides like MX instead of stepping: once per
/// device pixel it moves (at most once per screen frame). Most videos are long enough that a report (10 a
/// second) moves it less than a pixel, and then there is nothing between reports (null).
@visibleForTesting
abstract final class SeekGlide {
  static Duration? every({required Duration total, required double trackPixels, required double rate}) {
    if (total <= Duration.zero || trackPixels <= 0 || rate <= 0) return null;
    final perPixel = total.inMicroseconds / trackPixels / rate;
    if (perPixel >= VideoPlaybackController.positionEvery.inMicroseconds) return null;
    return Duration(microseconds: math.max(perPixel, 1e6 / 120).round());
  }
}

class _SeekSlider extends StatefulWidget {
  const _SeekSlider();

  @override
  State<_SeekSlider> createState() => _SeekSliderState();
}

class _SeekSliderState extends State<_SeekSlider> {
  final controller = Get.find<VideoPlaybackController>();
  late final List<Worker> _workers;
  Timer? _glide;
  Duration? _glideEvery;
  Duration _reportedAt = Duration.zero; // frame time of the last report
  Duration? _reported;

  /// The track's length in device pixels, from the last layout.
  double _trackPixels = 0;

  /// The finger is on the bar: its chapter grows and a bubble shows where it lands.
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    _workers = [
      for (final rx in <RxInterface<Object?>>[
        controller.playing,
        controller.buffering,
        controller.controlsVisible,
        controller.seekPreview,
        controller.inPip,
      ])
        ever(rx, (_) => _syncGlide(redraw: true)),
    ];
  }

  bool get _gliding =>
      controller.playing.value &&
      !controller.buffering.value &&
      controller.controlsVisible.value &&
      controller.seekPreview.value == null &&
      !controller.inPip.value;

  /// [redraw]: not called from a build, so a bar left ahead by a stopped glide can be drawn at its report.
  void _syncGlide({bool redraw = false}) {
    if (!mounted) return;
    final every = _gliding
        ? SeekGlide.every(total: controller.duration.value, trackPixels: _trackPixels, rate: controller.rate.value)
        : null;
    if (every == _glideEvery) return;
    final wasGliding = _glide != null;
    _glide?.cancel();
    _glideEvery = every;
    // Gliding again (played after a pause, buffered): the time is counted from the next frame, not from the
    // last report before the pause (the bar jumped a second ahead).
    if (!wasGliding) _reported = null;
    // Stopped (paused, buffering, controls hidden): the bar goes back to the last report instead of staying
    // where the glide had taken it.
    if (wasGliding && every == null && redraw) setState(() {});
    _glide = every == null
        ? null
        : Timer.periodic(every, (_) {
            if (mounted) setState(() {});
          });
  }

  @override
  void dispose() {
    for (final w in _workers) {
      w.dispose();
    }
    _glide?.cancel();
    super.dispose();
  }

  /// Where the bar is drawn: the last report, plus the time since it while gliding (never more than a
  /// second ahead, in case the player stalls without saying so).
  double _shownMs(Duration pos, double total) {
    final now = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    if (_reported != pos) {
      _reported = pos;
      _reportedAt = now;
    }
    var ms = pos.inMilliseconds.toDouble();
    if (_glide != null) {
      ms += ((now - _reportedAt).inMicroseconds / 1000 * controller.rate.value).clamp(0.0, 1000.0);
    }
    return ms.clamp(0, total).toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Obx(() {
      final total = controller.duration.value.inMilliseconds.toDouble();
      final pos = _shownMs(controller.position.value, total);
      final chapters = controller.chapters.toList();
      final preview = controller.seekPreview.value;
      final segmented = chapters.length >= 2 && total > 0;
      return LayoutBuilder(
        builder: (context, box) {
          _trackPixels = math.max(0.0, box.maxWidth - 2 * SeekBubble.inset) * dpr;
          _syncGlide(); // the length, rate or track changed
          return Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: BrandColors.of(context).accent,
                  inactiveTrackColor: Colors.white24,
                  thumbColor: Colors.white,
                  trackShape: segmented
                      ? ChapterTrackShape(
                          [for (final c in chapters.skip(1)) c.start.inMilliseconds / total],
                          focus: _dragging ? Chapters.indexAt(chapters, preview ?? controller.position.value) : null,
                        )
                      : null,
                ),
                child: Slider(
                  value: total <= 0 ? 0 : pos,
                  max: total <= 0 ? 1 : total,
                  onChangeStart: total <= 0 ? null : (_) => setState(() => _dragging = true),
                  onChanged: total <= 0
                      ? null
                      : (v) => controller.previewSeek(
                          Chapters.snap(chapters, Duration(milliseconds: v.round()), controller.duration.value),
                        ),
                  onChangeEnd: total <= 0
                      ? null
                      : (v) {
                          setState(() => _dragging = false);
                          controller.seekTo(
                            Chapters.snap(chapters, Duration(milliseconds: v.round()), controller.duration.value),
                          );
                        },
                ),
              ),
              if (_dragging && preview != null && total > 0)
                SeekBubble(
                  width: box.maxWidth,
                  fraction: (preview.inMilliseconds / total).clamp(0.0, 1.0),
                  time: Formatters.duration(preview),
                  chapter: segmented ? controller.chapterAt(preview)?.title : null,
                ),
            ],
          );
        },
      );
    });
  }
}

/// Above the seek bar while it's dragged: the chapter there (YouTube's way) and the time it lands on.
@visibleForTesting
class SeekBubble extends StatelessWidget {
  const SeekBubble({super.key, required this.width, required this.fraction, required this.time, this.chapter});

  final double width;
  final double fraction;
  final String time;
  final String? chapter;

  /// The Slider's track starts this far in from each side.
  static const inset = 24.0;
  static const boxWidth = 200.0;

  @override
  Widget build(BuildContext context) {
    final x = inset + (width - 2 * inset) * fraction;
    final double left = (x - boxWidth / 2).clamp(0.0, math.max(0.0, width - boxWidth));
    final align = ((x - left) / boxWidth * 2 - 1).clamp(-1.0, 1.0);
    return Positioned(
      left: left,
      width: math.min(boxWidth, width),
      bottom: 40,
      child: IgnorePointer(
        child: Align(
          alignment: Alignment(align, 1),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.78), borderRadius: BorderRadius.circular(8)),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (chapter != null)
                  Text(
                    chapter!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                Text(
                  time,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Shown over the (stopped) video while it plays as audio only.
class _AudioOnlyCover extends GetView<VideoPlaybackController> {
  const _AudioOnlyCover();

  @override
  Widget build(BuildContext context) => Obx(() {
    if (!controller.audioOnly.value || controller.items.isEmpty) return const SizedBox.shrink();
    final art = controller.current.thumbnailUrl;
    return IgnorePointer(
      child: ColoredBox(
        color: ColorConstants.black,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            if (art != null)
              Opacity(
                opacity: 0.35,
                child: Image.network(
                  art,
                  fit: BoxFit.cover,
                  cacheWidth: context.decodeCover(MediaQuery.sizeOf(context)).width,
                  cacheHeight: context.decodeCover(MediaQuery.sizeOf(context)).height,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(Icons.headphones_rounded, color: Colors.white70, size: 44),
                  SizedBox(height: 8),
                  Text(
                    'Audio only',
                    style: TextStyle(color: Colors.white70, fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  });
}

/// The seek bar in pieces, one per chapter with a gap between them, like YouTube's; the piece being dragged
/// over ([focus]) grows thicker.
@visibleForTesting
class ChapterTrackShape extends SliderTrackShape with BaseSliderTrackShape {
  const ChapterTrackShape(this.marks, {this.focus});

  /// Where chapters start, 0..1 along the track (the first chapter's 0 left out).
  final List<double> marks;

  /// The chapter under the finger while dragging.
  final int? focus;

  static const gap = 2.0;

  /// The pieces' left and right edges along the track, left to right, for a track [width] long.
  static List<(double, double)> segments(List<double> marks, double width) {
    final edges = <double>[0, ...marks.where((f) => f > 0 && f < 1), 1];
    return <(double, double)>[
      for (var i = 0; i + 1 < edges.length; i++)
        (width * edges[i] + (i == 0 ? 0 : gap / 2), width * edges[i + 1] - (i + 2 == edges.length ? 0 : gap / 2)),
    ];
  }

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final canvas = context.canvas;
    final played = Paint()..color = sliderTheme.activeTrackColor ?? Colors.white;
    final rest = Paint()..color = sliderTheme.inactiveTrackColor ?? Colors.white24;
    final rtl = textDirection == TextDirection.rtl;
    final pieces = segments(marks, rect.width);
    for (var i = 0; i < pieces.length; i++) {
      var (l, r) = pieces[i];
      if (r - l < 0.5) continue;
      if (rtl) (l, r) = (rect.width - r, rect.width - l);
      final h = rect.height * (i == focus ? 2 : 1);
      final piece = RRect.fromLTRBR(
        rect.left + l,
        rect.center.dy - h / 2,
        rect.left + r,
        rect.center.dy + h / 2,
        Radius.circular(h / 2),
      );
      canvas.drawRRect(piece, rest);
      final x = thumbCenter.dx;
      final done = rtl
          ? Rect.fromLTRB(math.max(piece.left, x), piece.top, piece.right, piece.bottom)
          : Rect.fromLTRB(piece.left, piece.top, math.min(piece.right, x), piece.bottom);
      if (done.width <= 0) continue;
      canvas
        ..save()
        ..clipRRect(piece)
        ..drawRect(done, played)
        ..restore();
    }
  }
}

/// The playing chapter's title under the seek bar, as YouTube shows it ("• Intro ›"); while dragging, the one
/// the finger is over. Tap for the chapters panel.
class _ChapterButton extends GetView<VideoPlaybackController> {
  const _ChapterButton();

  Future<void> _pick() async {
    final pick = await ChaptersSheet.show(controller.chapters.toList(), controller.chapterAt());
    if (pick != null) controller.seekTo(pick.start);
  }

  // Built again when the chapter changes, not on each position report.
  @override
  Widget build(BuildContext context) => ObxSelect<Chapter?>(
    select: () => controller.chapters.length < 2
        ? null
        : controller.chapterAt(controller.seekPreview.value ?? controller.position.value),
    builder: (context, c) {
      if (c == null) return const SizedBox.shrink();
      return Align(
        alignment: Alignment.centerLeft,
        child: Tooltip(
          message: 'Chapters',
          child: InkWell(
            onTap: _pick,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Text('•  ', style: TextStyle(color: Colors.white70, fontSize: 13)),
                  Flexible(
                    child: Text(
                      c.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded, color: Colors.white, size: 18),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// YouTube's chapters panel: each chapter with its picture (when YouTube has one), title and start time; the
/// playing one marked and scrolled to. Returns the chapter picked.
class ChaptersSheet extends StatelessWidget {
  const ChaptersSheet({super.key, required this.chapters, this.playing});

  final List<Chapter> chapters;
  final Chapter? playing;

  static Future<Chapter?> show(List<Chapter> chapters, Chapter? playing) => Get.bottomSheet<Chapter>(
    ChaptersSheet(chapters: chapters, playing: playing),
    isScrollControlled: true,
  );

  static const _rowHeight = 76.0;

  @override
  Widget build(BuildContext context) {
    final ink = ColorConstants.textOn(context.isDark);
    final accent = BrandColors.of(context).accent;
    final at = playing == null ? -1 : chapters.indexOf(playing!);
    final pictures = chapters.any((c) => c.thumb != null);
    return AppSheet(
      title: 'Chapters',
      child: ListView.builder(
        shrinkWrap: true,
        controller: ScrollController(initialScrollOffset: math.max(0, at - 1) * _rowHeight),
        itemExtent: _rowHeight,
        itemCount: chapters.length,
        itemBuilder: (context, i) {
          final c = chapters[i];
          final now = i == at;
          return Material(
            color: now ? accent.withValues(alpha: 0.12) : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              key: ValueKey('chapter-$i'),
              borderRadius: BorderRadius.circular(10),
              onTap: () => Get.back(result: c),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                child: Row(
                  children: <Widget>[
                    if (pictures)
                      Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: SizedBox(
                            width: 112,
                            height: 63,
                            child: ColoredBox(
                              color: ink.withValues(alpha: 0.08),
                              child: c.thumb == null
                                  ? null
                                  : Image.network(
                                      c.thumb!,
                                      fit: BoxFit.cover,
                                      cacheWidth: context.decodeCover(const Size(112, 63)).width,
                                      cacheHeight: context.decodeCover(const Size(112, 63)).height,
                                      errorBuilder: (_, _, _) => const SizedBox.shrink(),
                                    ),
                            ),
                          ),
                        ),
                      ),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            c.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: ink, height: 1.25),
                          ),
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: now ? accent : ink.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              Formatters.duration(c.start),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: now ? Colors.white : ink.withValues(alpha: 0.8),
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// ------------------------------------------------------------------ overlays

class _GestureFeedbackCard extends GetView<VideoPlaybackController> {
  const _GestureFeedbackCard();

  @override
  Widget build(BuildContext context) => Obx(() {
    final f = controller.feedback.value;
    if (f == null) return const SizedBox.shrink();
    return Center(
      child: IgnorePointer(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(f.icon, color: Colors.white, size: 30),
              const SizedBox(height: 8),
              Text(
                f.text,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              if (f.level != null) ...<Widget>[
                const SizedBox(height: 10),
                SizedBox(
                  width: 140,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: f.level,
                      minHeight: 5,
                      backgroundColor: Colors.white24,
                      color: BrandColors.of(context).accent,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  });
}

/// "2x" at the top while a finger rests on the video.
class _HoldChip extends GetView<VideoPlaybackController> {
  const _HoldChip();

  @override
  Widget build(BuildContext context) => Obx(() {
    if (!controller.holding.value) return const SizedBox.shrink();
    return IgnorePointer(
      child: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: Container(
            margin: const EdgeInsets.only(top: 14),
            padding: const EdgeInsets.fromLTRB(14, 6, 10, 6),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(20),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text('2x', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700)),
                SizedBox(width: 4),
                Icon(Icons.fast_forward_rounded, color: Colors.white, size: 18),
              ],
            ),
          ),
        ),
      ),
    );
  });
}

class _SkipRipples extends GetView<VideoPlaybackController> {
  const _SkipRipples();

  @override
  Widget build(BuildContext context) => Obx(() {
    final s = controller.skipRipple.value;
    if (s == 0) return const SizedBox.shrink();
    final forward = s > 0;
    return IgnorePointer(
      child: Align(
        alignment: forward ? Alignment.centerRight : Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: 0.35,
          heightFactor: 1,
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.12),
              borderRadius: BorderRadius.horizontal(
                left: forward ? const Radius.circular(400) : Radius.zero,
                right: forward ? Radius.zero : const Radius.circular(400),
              ),
            ),
            alignment: Alignment.center,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(forward ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded, color: Colors.white, size: 34),
                const SizedBox(height: 4),
                Text(
                  '${forward ? '+' : '−'}${s.abs()}s',
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  });
}

class _ResumedChip extends GetView<VideoPlaybackController> {
  const _ResumedChip({required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) => Obx(() {
    final from = controller.resumedFrom.value;
    if (from == null) return const SizedBox.shrink();
    return SafeArea(
      child: Align(
        alignment: Alignment.bottomLeft,
        child: Padding(
          padding: EdgeInsets.fromLTRB(compact ? 12 : 20, 0, 20, compact ? 48 : 110),
          child: Material(
            color: Colors.black.withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    'Resumed from ${Formatters.duration(from)}',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(width: 6),
                  TextButton(
                    onPressed: controller.startOver,
                    child: Text('Start over', style: TextStyle(color: BrandColors.of(context).accent)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  });
}

// ------------------------------------------------------------------- buttons

class _CircleButton extends StatelessWidget {
  const _CircleButton({
    required this.icon,
    required this.onTap,
    this.size = 48,
    this.filled = false,
    this.busy = false,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final bool filled;
  final bool busy;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: onTap == null ? 0.4 : 1,
    child: Material(
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      color: Colors.transparent,
      child: Ink(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: filled ? BrandColors.of(context).pillGradient : null,
          color: filled ? null : Colors.black.withValues(alpha: 0.35),
        ),
        child: InkWell(
          onTap: onTap,
          child: SizedBox.square(
            dimension: size,
            child: busy
                ? Padding(
                    padding: EdgeInsets.all(size * 0.25),
                    child: const CircularProgressIndicator(color: Colors.white, strokeWidth: 3),
                  )
                : Icon(icon, color: Colors.white, size: size * 0.55),
          ),
        ),
      ),
    ),
  );
}

/// The top bar's quality: the playing one ("1080p") as a small outlined label, a tap opens the picker.
class _QualityButton extends StatelessWidget {
  const _QualityButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: 'Quality',
    child: InkResponse(
      onTap: onTap,
      radius: 28,
      child: SizedBox(
        height: 48,
        child: Center(
          widthFactor: 1,
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 6),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              border: Border.all(color: Colors.white70, width: 1.2),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              label,
              maxLines: 1,
              // A small label in a full bar: larger text would push ⋮ off a narrow phone.
              textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.2),
              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700, height: 1.2),
            ),
          ),
        ),
      ),
    ),
  );
}

class _IconAction extends StatelessWidget {
  const _IconAction({required this.icon, required this.onTap, this.tooltip, this.active = false});

  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;

  /// Toggled-on state (e.g. background play) is drawn in the brand accent.
  final bool active;

  @override
  // 48 dp: a full tap target (the top bar has room since the rest moved under ⋮).
  Widget build(BuildContext context) => IconButton(
    onPressed: onTap,
    tooltip: tooltip,
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints.tightFor(width: 48, height: 48),
    iconSize: 22,
    icon: Icon(icon, color: active ? BrandColors.of(context).accent : Colors.white),
  );
}
