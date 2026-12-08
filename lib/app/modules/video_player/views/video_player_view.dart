import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../../core/theme/brand_colors.dart';
import '../../../core/theme/color_constants.dart';
import '../../../core/utils/chapters.dart';
import '../../../core/utils/formatters.dart';
import '../../../widgets/option_sheet.dart';
import '../controllers/video_playback_controller.dart';
import 'player_tap_area.dart';
import 'watch_details.dart';

/// Full-screen MX-style player.
class VideoPlayerView extends GetView<VideoPlaybackController> {
  const VideoPlayerView({super.key});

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
        backgroundColor: ColorConstants.black,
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
            // The status bar shows over the watch page, like YouTube; full screen hides the bars.
            controller.showSystemBars(watch);
            final content = _player(context, box, watch);
            if (!watch) return SizedBox.fromSize(size: box, child: content);
            // The height changes once the video's shape is known: it slides there, like YouTube's.
            final player = TweenAnimationBuilder<double>(
              tween: Tween<double>(end: box.height),
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeOutCubic,
              builder: (_, height, child) => SizedBox(width: box.width, height: height, child: child),
              child: content,
            );
            // Built once here, not on each frame of a swipe down: only the offset and the fade follow the finger.
            final page = Column(
              children: <Widget>[
                // The box is at the top: the screen's bottom inset (gesture bar) belongs to the details below.
                // removeTop too: this context is outside the SafeArea, so its padding still has the cutout,
                // and the top bar would move down by it a second time.
                SafeArea(
                  bottom: false,
                  child: MediaQuery.removePadding(
                    context: context,
                    removeTop: true,
                    removeBottom: true,
                    child: player,
                  ),
                ),
                Expanded(
                  child: _FadeWithPull(child: WatchDetails(key: ValueKey(youtubeId), videoId: youtubeId)),
                ),
              ],
            );
            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: SystemUiOverlayStyle.light,
              // Swiped down: the page follows the finger, then shrinks into the corner or springs back.
              child: Obx(
                () => AnimatedContainer(
                  duration: controller.dismissDragging ? Duration.zero : const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  transform: Matrix4.translationValues(0, controller.dismissDrag.value, 0),
                  child: page,
                ),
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
                  ),

                  const _SkipRipples(),
                  // With the controls up, the play/pause button is the loader.
                  Obx(
                    () => controller.buffering.value && !controller.controlsVisible.value
                        ? const Center(child: CircularProgressIndicator(color: Colors.white))
                        : const SizedBox.shrink(),
                  ),
                  _Controls(compact: compact),
                  const _GestureFeedbackCard(),
                  _ResumedChip(compact: compact),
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

/// The watch page fades as it is pulled down; the page itself isn't built again.
class _FadeWithPull extends GetView<VideoPlaybackController> {
  const _FadeWithPull({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Obx(() {
    // Always an Opacity (at 1 it paints the page directly): swapping it in and out would rebuild the page.
    return Opacity(opacity: (1 - controller.dismissDrag.value / 300).clamp(0.0, 1.0), child: child);
  });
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
    // The top bar's width: the player spans the screen (inside the safe
    // area), less the bar's own padding.
    final room = MediaQuery.sizeOf(context).width - MediaQuery.paddingOf(context).horizontal - 12;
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
                        icon: const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white, size: 30),
                      )
                    else
                      IconButton(
                        // Not Get.back: that closes at once, turning the
                        // screen upright during the close animation.
                        onPressed: controller.exit,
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
                    // On a narrow phone the buttons don't all fit (a long quality
                    // like "1080p60" pushed Rotate off the screen): past the room
                    // left by the back button (and a little of the title), they
                    // shrink a little instead. Height stays the bar's own.
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: math.max(0, room - 48 - (compact ? 0 : 96))),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                                // YouTube streams: quality menu.
                                Obx(() {
                                  if (controller.items.isEmpty) return const SizedBox.shrink();
                                  final item = controller.current;
                                  if (item.qualities.isEmpty) return const SizedBox.shrink();
                                  return _TextButton(
                                    label: item.currentQuality?.shortLabel ?? item.quality ?? 'Quality',
                                    onTap: controller.pickQuality,
                                  );
                                }),
                                Obx(
                                  () => _TextButton(
                                    label: controller.rate.value == 1 ? '1x' : '${controller.rate.value}x',
                                    onTap: controller.pickSpeed,
                                  ),
                                ),
                                Obx(
                                  () => _IconAction(
                                    icon: controller.backgroundPlay.value ? Icons.headphones_rounded : Icons.headset_off_rounded,
                                    onTap: controller.toggleBackgroundPlay,
                                    tooltip: 'Background play',
                                    active: controller.backgroundPlay.value,
                                  ),
                                ),
                                Obx(
                                  () => controller.pipSupported.value
                                      ? _IconAction(
                                          icon: Icons.picture_in_picture_alt_rounded,
                                          onTap: controller.enterPip,
                                          tooltip: 'Picture-in-picture',
                                        )
                                      : const SizedBox.shrink(),
                                ),
                                _IconAction(icon: Icons.audiotrack_rounded, onTap: controller.pickAudioTrack, tooltip: 'Audio'),
                                _IconAction(icon: Icons.subtitles_rounded, onTap: controller.pickSubtitle, tooltip: 'Subtitles'),
                                _IconAction(icon: Icons.screen_rotation_rounded, onTap: controller.rotate, tooltip: 'Rotate'),
                          ],
                        ),
                      ),
                    ),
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
                              const Expanded(child: _ChapterButton()),
                              Obx(
                                () => _IconAction(
                                  icon: controller.fit.value.icon,
                                  onTap: controller.cycleFit,
                                  tooltip: 'Aspect: ${controller.fit.value.label}',
                                ),
                              ),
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

/// The player reports its position a few times a second; in between, the bar moves on by itself (from
/// the last report at the playback rate) so it glides like MX instead of stepping. Only while playing with
/// the controls up: otherwise there is no ticker and no frame each tick.
class _SeekBar extends StatefulWidget {
  const _SeekBar();

  @override
  State<_SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<_SeekBar> with SingleTickerProviderStateMixin {
  final controller = Get.find<VideoPlaybackController>();
  late final Ticker _ticker = createTicker(_onTick);
  Duration _now = Duration.zero; // the ticker's clock
  Duration _reportedAt = Duration.zero;
  Duration? _reported;
  late final List<Worker> _workers;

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
        ever(rx, (_) => _syncTicker()),
    ];
    _syncTicker();
  }

  bool get _gliding =>
      controller.playing.value &&
      !controller.buffering.value &&
      controller.controlsVisible.value &&
      controller.seekPreview.value == null &&
      !controller.inPip.value;

  void _syncTicker() {
    if (!mounted) return;
    if (_gliding && !_ticker.isActive) {
      _now = Duration.zero;
      _reported = null; // start from the next report
      _ticker.start();
    } else if (!_gliding && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) => setState(() => _now = elapsed);

  @override
  void dispose() {
    for (final w in _workers) {
      w.dispose();
    }
    _ticker.dispose();
    super.dispose();
  }

  /// Where the bar is drawn: the last report, plus the time since it while gliding (never more than a
  /// second ahead, in case the player stalls without saying so).
  double _shownMs(Duration pos, double total) {
    if (_reported != pos) {
      _reported = pos;
      _reportedAt = _now;
    }
    var ms = pos.inMilliseconds.toDouble();
    if (_ticker.isActive) {
      final ahead = ((_now - _reportedAt).inMicroseconds / 1000 * controller.rate.value).clamp(0.0, 1000.0);
      ms += ahead;
    }
    return ms.clamp(0, total).toDouble();
  }

  @override
  Widget build(BuildContext context) {
    const time = TextStyle(
      color: Colors.white,
      fontSize: 12.5,
      fontWeight: FontWeight.w600,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    return Obx(() {
      final total = controller.duration.value.inMilliseconds.toDouble();
      final pos = _shownMs(controller.position.value, total);
      return Row(
        children: <Widget>[
          Text(Formatters.duration(controller.position.value), style: time),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: BrandColors.of(context).accent,
                inactiveTrackColor: Colors.white24,
                thumbColor: Colors.white,
                trackShape: controller.chapters.length < 2 || total <= 0
                    ? null
                    : ChapterTrackShape([
                        for (final c in controller.chapters.skip(1)) c.start.inMilliseconds / total,
                      ]),
              ),
              child: Slider(
                value: total <= 0 ? 0 : pos,
                max: total <= 0 ? 1 : total,
                onChanged: total <= 0 ? null : (v) => controller.previewSeek(Duration(milliseconds: v.round())),
                onChangeEnd: total <= 0 ? null : (v) => controller.seekTo(Duration(milliseconds: v.round())),
              ),
            ),
          ),
          Text(Formatters.duration(controller.duration.value), style: time),
        ],
      );
    });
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
                child: Image.network(art, fit: BoxFit.cover, errorBuilder: (_, _, _) => const SizedBox.shrink()),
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

/// The seek bar's track with a small gap where each chapter starts, like YouTube's.
@visibleForTesting
class ChapterTrackShape extends RoundedRectSliderTrackShape {
  const ChapterTrackShape(this.marks);

  /// Where chapters start, 0..1 along the track (the first chapter's 0 left out).
  final List<double> marks;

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
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
      additionalActiveTrackHeight: additionalActiveTrackHeight,
    );
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final gap = Paint()..color = Colors.black.withValues(alpha: 0.75);
    for (final f in marks) {
      if (f <= 0 || f >= 1) continue;
      final x = textDirection == TextDirection.rtl ? rect.right - rect.width * f : rect.left + rect.width * f;
      context.canvas.drawRect(Rect.fromLTRB(x - 1, rect.top - 2, x + 1, rect.bottom + 2), gap);
    }
  }
}

/// The playing chapter's title under the seek bar (or the one being dragged to); tap for the list.
class _ChapterButton extends GetView<VideoPlaybackController> {
  const _ChapterButton();

  Future<void> _pick() async {
    final list = controller.chapters.toList();
    final now = controller.chapterAt();
    final pick = await showOptionSheet<Chapter>(
      title: 'Chapters',
      selected: now,
      options: <SheetOption<Chapter>>[
        for (final c in list) SheetOption(value: c, label: c.title, subtitle: Formatters.duration(c.start)),
      ],
    );
    if (pick != null) controller.seekTo(pick.start);
  }

  @override
  Widget build(BuildContext context) => Obx(() {
    if (controller.chapters.length < 2) return const SizedBox.shrink();
    final c = controller.chapterAt(controller.seekPreview.value ?? controller.position.value);
    if (c == null) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: _pick,
        style: TextButton.styleFrom(
          foregroundColor: Colors.white,
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        icon: const Icon(Icons.segment_rounded, size: 18),
        label: Text(
          c.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
      ),
    );
  });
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

class _IconAction extends StatelessWidget {
  const _IconAction({required this.icon, required this.onTap, this.tooltip, this.active = false});

  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;

  /// Toggled-on state (e.g. background play) is drawn in the brand accent.
  final bool active;

  @override
  // Compact (36 dp) so the top bar's seven actions + title fit a portrait
  // phone without overflowing.
  Widget build(BuildContext context) => IconButton(
    onPressed: onTap,
    tooltip: tooltip,
    visualDensity: VisualDensity.compact,
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints.tightFor(width: 36, height: 40),
    iconSize: 22,
    icon: Icon(icon, color: active ? BrandColors.of(context).accent : Colors.white),
  );
}

class _TextButton extends StatelessWidget {
  const _TextButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onTap,
    // TextButton's default 64 dp minimum width is too wide for the bar.
    style: TextButton.styleFrom(
      minimumSize: const Size(40, 40),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    child: Text(
      label,
      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
    ),
  );
}
