import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:volume_controller/volume_controller.dart';

import '../../../core/utils/device_profile.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/frame_probe.dart';
import '../../../core/utils/host_os.dart';
import '../../../core/utils/throttle.dart';
import '../../../core/utils/video_frame_rate.dart';
import '../../../core/values/app_constants.dart';
import '../../../data/models/video_item.dart';
import '../../../data/repositories/video_resume_repository.dart';
import '../../../services/audio_player_service.dart';
import '../../../services/data_saver_service.dart';
import '../../../services/settings_service.dart';
import '../../../services/storage_service.dart';
import '../../../services/tv_link_service.dart';
import '../../../services/video_session_service.dart';
import '../../../widgets/option_sheet.dart';
import '../../../widgets/app_snackbar.dart';
import '../../youtube/controllers/youtube_controller.dart';
import 'live_seek.dart';
import 'watch_details_controller.dart';
import '../../../core/utils/subtitles.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart' show ClosedCaptionTrackInfo;
import '../../../core/utils/chapters.dart';
import '../../watch_together/views/watch_together_sheet.dart';
import '../../tv_link/views/tv_link_sheet.dart';
import '../../../services/watch_together_service.dart';
import '../views/player_menu_sheet.dart';
import '../../../routes/app_pages.dart';

/// What to play: a list (e.g. a folder) and where to start.
class VideoPlaylist {
  const VideoPlaylist(this.items, [this.index = 0, this.resolve, this.startAt]) : private = false;

  const VideoPlaylist.private(this.items, this.index)
      : resolve = null,
        startAt = null,
        private = true;

  final List<VideoItem> items;
  final int index;
  final bool private;

  /// Where items[index] starts (e.g. a line found in its subtitles), instead of where it was left.
  final Duration? startAt;

  // Set when items[index] is only a placeholder (title and YouTube id): the player opens at once and looks up
  // the stream itself.
  final Future<VideoItem> Function()? resolve;
}

/// Aspect modes cycled by the aspect button (MX-style).
enum VideoFit {
  fit('Fit', BoxFit.contain, null, Icons.fit_screen_rounded),
  crop('Crop', BoxFit.cover, null, Icons.crop_rounded),
  stretch('Stretch', BoxFit.fill, null, Icons.open_in_full_rounded),
  wide('16:9', BoxFit.contain, 16 / 9, Icons.crop_16_9_rounded),
  classic('4:3', BoxFit.contain, 4 / 3, Icons.crop_7_5_rounded);

  const VideoFit(this.label, this.boxFit, this.aspect, this.icon);

  final String label;
  final BoxFit boxFit;
  final double? aspect;
  final IconData icon;
}

/// Centre overlay shown while a gesture runs.
class GestureFeedback {
  const GestureFeedback({required this.icon, required this.text, this.level});

  final IconData icon;
  final String text;

  /// 0..1 bar (brightness / volume); null for none.
  final double? level;
}

enum _Drag { seek, brightness, volume, zoom, dismiss }

/// MX Player-style playback: libmpv (media_kit) plus gestures — swipe left
/// edge for brightness, right edge for volume, sideways to seek, double-tap
/// to skip ±10 s, hold for 2x, pinch to zoom — and lock, aspect, rotate, speed, tracks,
/// playlist and resume.
class VideoPlaybackController extends GetxController with WidgetsBindingObserver {
  /// Plays [args] in the player: the open one when there is one (under a sheet, the in-app browser opened from
  /// a description link…), brought back to the top; else a new player screen, waited for until it closes. A
  /// second player screen would find the open one's controller (GetX keeps it while registered) and never load
  /// [args]: the old video stayed on screen.
  static Future<void> open(VideoPlaylist args) async {
    if (Get.isRegistered<VideoPlaybackController>()) {
      Get.until((route) => route.settings.name == Routes.videoPlayer || route.isFirst);
      return Get.find<VideoPlaybackController>().load(args);
    }
    await Get.toNamed<void>(Routes.videoPlayer, arguments: args);
  }

  /// The player lives in [VideoSessionService] so audio can continue after
  /// this screen closes (background play) and the screen can re-join it.
  final _session = VideoSessionService.to;
  Player get player => _session.player;
  VideoController get video => _session.video;

  List<VideoItem> get items => _session.items;
  RxInt get index => _session.index;
  VideoItem get current => items[index.value];
  bool get hasNext => index.value < items.length - 1;
  bool get hasPrevious => index.value > 0;
  bool get canSkipNext => hasNext || (_details?.related.isNotEmpty ?? false);

  WatchDetailsController? get _details {
    final id = items.isEmpty ? null : current.youtubeId;
    return id != null && Get.isRegistered<WatchDetailsController>(tag: id)
        ? Get.find<WatchDetailsController>(tag: id)
        : null;
  }

  final playing = false.obs;
  final buffering = false.obs;
  final position = Duration.zero.obs;

  /// How often [position] follows the playing video while the controls are up.
  static const positionEvery = Duration(milliseconds: 100);
  late final _positionThrottle = Throttle<Duration>((v) => position.value = v, interval: positionEvery);
  final duration = Duration.zero.obs;
  final rate = 1.0.obs;

  final controlsVisible = true.obs;
  final locked = false.obs;
  // The aspect and pinch zoom last picked carry over to the next video and the next time the player opens.
  final fit = _savedFit().obs;
  final zoom = _savedZoom().obs;

  static StorageService? get _store => Get.isRegistered<StorageService>() ? StorageService.to : null;

  static VideoFit _savedFit() {
    final name = _store?.read<String>(AppConstants.kVideoFit);
    return VideoFit.values.firstWhere((f) => f.name == name, orElse: () => VideoFit.fit);
  }

  static double _savedZoom() => (_store?.read<num>(AppConstants.kVideoZoom)?.toDouble() ?? 1.0).clamp(1.0, 4.0);

  void _saveView() {
    final store = _store;
    if (store == null) return;
    unawaited(store.write(AppConstants.kVideoFit, fit.value.name));
    unawaited(store.write(AppConstants.kVideoZoom, zoom.value));
  }

  final feedback = Rxn<GestureFeedback>();
  final seekPreview = Rxn<Duration>();

  /// Double-tap skip ripple: negative = back, positive = forward (seconds).
  final skipRipple = 0.obs;

  /// Shown for a few seconds after resuming ("Resumed from 12:30").
  final resumedFrom = Rxn<Duration>();

  /// The video's chapters: from the file itself (mpv reads MKV/MP4 chapters), or for YouTube from its
  /// description. Empty when it has none.
  final chapters = <Chapter>[].obs;
  String? _chaptersFor;

  /// Where the shown chapters came from: 1 the description, 2 YouTube's own list, 3 the file itself.
  int _chaptersRank = 0;
  String? _chaptersReadFor;

  /// The chapter at [at] (the playing position by default), or null.
  Chapter? chapterAt([Duration? at]) {
    final i = Chapters.indexAt(chapters, at ?? position.value);
    return i < 0 ? null : chapters[i];
  }

  /// From the watch page: chapters read from the description, then YouTube's own list ([fromYouTube], with
  /// pictures, and YouTube's automatic chapters), which replaces them. A file's own chapters stay.
  void offerChapters(String youtubeId, List<Chapter> list, {bool fromYouTube = false}) {
    if (items.isEmpty || current.youtubeId != youtubeId || list.length < 2) return;
    final rank = fromYouTube ? 2 : 1;
    if (_chaptersFor == current.resumeKey && _chaptersRank >= rank) return;
    _chaptersFor = current.resumeKey;
    _chaptersRank = rank;
    chapters.assignAll(list);
  }

  /// Chapters stored in the file (mpv's chapter-list), once the file is open.
  Future<void> _readFileChapters() async {
    final mpv = player.platform;
    if (mpv is! NativePlayer || items.isEmpty) return;
    final key = current.resumeKey;
    if (_chaptersReadFor == key) return; // a file's own chapters win over the watch page's
    _chaptersReadFor = key;
    try {
      final count = int.tryParse(await mpv.getProperty('chapter-list/count')) ?? 0;
      final list = <Chapter>[];
      for (var i = 0; i < count && i < 500; i++) {
        final t = double.tryParse(await mpv.getProperty('chapter-list/$i/time'));
        if (t == null) continue;
        final title = (await mpv.getProperty('chapter-list/$i/title')).trim();
        list.add((
          start: Duration(milliseconds: (t * 1000).round()),
          title: title.isEmpty ? 'Chapter ${i + 1}' : title,
          thumb: null,
        ));
      }
      if (items.isEmpty || current.resumeKey != key) return;
      if (list.length >= 2) {
        _chaptersFor = key;
        _chaptersRank = 3;
        chapters.assignAll(list);
      } else {
        _chaptersFromDetails();
      }
    } catch (e) {
      debugPrint('[Video] chapters: $e');
    }
  }

  void _chaptersFromDetails() {
    final v = _details?.video.value;
    final id = items.isEmpty ? null : current.youtubeId;
    if (v == null || id == null) return; // a local file: the watch page is still the last YouTube video's
    offerChapters(id, Chapters.fromDescription(v.description, duration: v.duration));
  }

  final videoAspect = RxnDouble();

  void _syncAspect() {
    final w = player.state.width, h = player.state.height;
    if (w != null && h != null && w > 0 && h > 0) {
      videoAspect.value = w / h;
      onVideoShape(w / h);
    }
  }

  /// The video whose shape already turned the screen (once per video: turning it back yourself sticks).
  String? _shapedFor;

  /// Plays a video the way it was filmed, like MX: a landscape video turns the screen to landscape, a portrait
  /// one (a reel) upright; a square one, or a screen already the right way, is left alone. The turn holds like
  /// the rotate button's, until the phone is held that way. Not on the YouTube watch page, which has its own
  /// upright layout (the video above its details).
  @visibleForTesting
  void onVideoShape(double aspect) {
    if (items.isEmpty || inPip.value) return;
    final item = current;
    if (item.youtubeId != null || _shapedFor == item.resumeKey) return;
    _shapedFor = item.resumeKey;
    final landscape = aspect > 1.1 ? true : (aspect < 0.9 ? false : null);
    if (landscape == null || landscape == _viewIsLandscape) return;
    _turn(landscape);
  }

  /// Set by the view: the player's box (gestures are measured in it).
  Size viewSize = Size.zero;

  /// The whole screen; [viewSize] is only the player, a small box above the watch page while upright.
  Size screenSize = Size.zero;

  // ------------------------------------------- picture-in-picture / background

  static const _platform = MethodChannel('toomu/video');
  final _settings = SettingsService.to;

  final pipSupported = false.obs;
  final inPip = false.obs;
  RxBool get backgroundPlay => _settings.videoBackgroundPlay;

  final _resume = VideoResumeRepository.instance;
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _hideTimer, _feedbackTimer, _rippleTimer, _resumeTimer, _saveTimer, _healthTimer;
  String? _savedKey;
  Duration? _savedAt;

  late final void Function(MethodCall call) _screenHandler = _onPlatformCall;
  List<Worker> _frameRateWorkers = const [];

  @override
  void onInit() {
    super.onInit();
    FrameProbe.watch('player open');
    final args = Get.arguments as VideoPlaylist;
    _resolve = args.resolve;
    _startAt = args.startAt;
    final rejoined = _session.attach(args, _screenHandler);
    WidgetsBinding.instance.addObserver(this);

    _followPhone();
    VolumeController.instance.showSystemUI = false;
    _watchLevels();

    // Music and video shouldn't play at once.
    unawaited(AudioPlayerService.to.pause());

    _subs.addAll([
      player.stream.playing.listen((v) {
        playing.value = v;
        if (!v) endHold();
        if (!inPip.value) v ? _scheduleHide() : showControls(autoHide: false);
        _syncPlatform();
      }),
      player.stream.buffering.listen((v) => buffering.value = v),
      // mpv reports the position every frame; the seek bar and time need at most 10 updates a second (once a
      // second while hidden). The last report always gets through: paused, the bar shows where it stopped.
      player.stream.position.listen((v) {
        if (seekPreview.value != null) return;
        final every = controlsVisible.value && !inPip.value ? positionEvery : const Duration(seconds: 1);
        if (every != _positionThrottle.interval) {
          _positionThrottle
            ..interval = every
            ..cancel(); // the controls just came up: this report shows at once, not after the hidden wait
        }
        _positionThrottle.add(v);
      }),
      player.stream.duration.listen((v) {
        duration.value = v;
        if (v > Duration.zero) unawaited(_readFileChapters());
      }),
      player.stream.rate.listen((v) => rate.value = v),
      player.stream.tracks.listen(_followTracks),
      player.stream.track.listen(_followTrack),
      player.stream.completed.listen((done) {
        if (done) onCompleted();
      }),
      player.stream.error.listen(onPlayerError),
      player.stream.width.listen((_) {
        _syncAspect();
        _syncPlatform();
      }),
      player.stream.height.listen((_) => _syncAspect()),
    ]);
    watchFrameRate();
    if (!HostOs.isWindows) _platform.invokeMethod<bool>('pipSupported').then((v) => pipSupported.value = (v ?? false) && !_session.private);
    _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) => _savePosition(onlyIfMoved: true));
    // Long playback: a line every 10 minutes (decoder, dropped frames, memory, heat), so a video that stops
    // after an hour shows how the phone was doing before it did.
    _healthTimer = Timer.periodic(const Duration(minutes: 10), (_) {
      if (items.isNotEmpty && playing.value) unawaited(_session.logHealth('${position.value.inMinutes} min'));
    });
    if (rejoined) {
      // Back from the mini bar: same file, keep playing where it is.
      playing.value = player.state.playing;
      position.value = player.state.position;
      duration.value = player.state.duration;
      rate.value = player.state.rate;
      _followTracks(player.state.tracks);
      _followTrack(player.state.track);
      _syncPlatform();
      unawaited(_readFileChapters());
      final at = _startAt;
      _startAt = null;
      if (at != null) unawaited(player.seek(at)); // a subtitle line picked in search: jump there
      player.play();
    } else {
      _open();
    }
  }

  @override
  void onClose() {
    endHold(); // the sound may go on without this screen
    _stopWatchingStart();
    _savePosition();
    for (final s in _subs) {
      s.cancel();
    }
    for (final t in [_hideTimer, _feedbackTimer, _rippleTimer, _resumeTimer, _saveTimer, _healthTimer, _tapWindowTimer]) {
      t?.cancel();
    }
    WidgetsBinding.instance.removeObserver(this);
    _liveSeek.cancel();
    _positionThrottle.cancel();
    releaseFrameRate();
    if (!HostOs.isWindows) _platform.invokeMethod<void>('updatePip', {'autoEnter': false, 'playing': false});
    // Background play on + playing → the audio continues after leaving the
    // player (notification + mini bar); otherwise the session ends.
    // Opened from the corner box but not as the watch page (it never took them): not for the next screen.
    _session
      ..expandFromCorner = false
      ..expandGesture = null;
    final keepPlaying = _minimizing || (backgroundPlay.value && playing.value);
    _session.detach(keepPlaying: keepPlaying, minimize: _minimizing, screen: _screenHandler);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _stopFollowingPhone();
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    ScreenBrightness.instance.resetApplicationScreenBrightness();
    VolumeController.instance.removeListener();
    VolumeController.instance.showSystemUI = true;
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) endHold();
    // Back in sight, or going into PiP ("inactive": visible). The screen coming back on with the PiP window showing
    // reports nothing here: Android's onStart sends 'pipShown' for that.
    if (state == AppLifecycleState.resumed || (state == AppLifecycleState.inactive && inPip.value)) {
      _session.setVideoEnabled(true);
      DataSaverService.shown();
      return;
    }
    if (state != AppLifecycleState.paused) return;
    _savePosition();
    // In PiP the activity is visible, so this only fires when the app is
    // really gone (Home without PiP, screen off): keep playing only with
    // background play on, otherwise pause like MX. PiP with the screen off plays on; the data saver turns its
    // picture off like background play's.
    if (inPip.value) return DataSaverService.hiddenInPip();
    if (!backgroundPlay.value || _session.private) {
      player.pause();
    } else {
      // Audio only while nobody can see it: decoding and drawing frames
      // for a hidden video is most of the battery (and heat) cost.
      _session.setVideoEnabled(false);
    }
  }

  // ---------------------------------------- picture-in-picture / background

  /// Tells Android the video's shape and play state: PiP window aspect +
  /// buttons, auto-enter on Home (only while playing), and the system media
  /// controls for background play.
  void _syncPlatform() {
    final w = player.state.width ?? current.width;
    final h = player.state.height ?? current.height;
    if (!HostOs.isWindows) {
      _platform.invokeMethod<void>('updatePip', {
        'width': w == 0 ? 16 : w,
        'height': h == 0 ? 9 : h,
        'playing': playing.value,
        'autoEnter': _settings.videoAutoPip.value && playing.value && !_session.private,
      });
    }
    _session.syncMedia();
  }

  Future<void> enterPip() async {
    if (!pipSupported.value) return;
    controlsVisible.value = false;
    final w = player.state.width ?? current.width;
    final h = player.state.height ?? current.height;
    await _platform.invokeMethod<bool>('enterPip', {
      'width': w == 0 ? 16 : w,
      'height': h == 0 ? 9 : h,
      'playing': playing.value,
      'autoEnter': _settings.videoAutoPip.value && playing.value && !_session.private,
    });
  }

  void toggleBackgroundPlay() {
    final on = !backgroundPlay.value;
    _settings.setVideoBackgroundPlay(on);
    _flash(
      on ? Icons.headphones_rounded : Icons.headset_off_rounded,
      on ? 'Background play on' : 'Background play off',
    );
    _syncPlatform();
    showControls();
  }

  /// The app went into picture-in-picture ([entered]) or came back out.
  @visibleForTesting
  Future<void> pipChanged(bool entered) async {
    inPip.value = entered;
    if (entered) {
      // A sheet or dialog open over the player (comments, the ⋮ sheet) would fill the small window: only the
      // video goes into it, as on YouTube.
      Get.key.currentState?.popUntil((route) => route is! PopupRoute);
      controlsVisible.value = false;
      feedback.value = null;
    } else {
      // Closing the PiP window (vs. expanding it) leaves the app stopped:
      // pause like MX.
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        await player.pause();
      } else {
        showControls();
      }
    }
  }

  Future<dynamic> _onPlatformCall(MethodCall call) async {
    switch (call.method) {
      case 'pipChanged':
        await pipChanged(call.arguments == true);
      case 'pipShown':
        // The screen came back on with the PiP window showing (no lifecycle change reaches Flutter): the picture
        // the data saver turned off while the screen was off comes back.
        if (inPip.value) DataSaverService.shown();
      case 'action':
        final action = call.arguments as String;
        if (action.startsWith('seek:')) {
          seekTo(Duration(milliseconds: int.tryParse(action.substring(5)) ?? 0));
          return;
        }
        switch (action) {
          case 'playPause':
            await player.playOrPause();
          case 'play':
            await player.play();
          case 'pause':
            await player.pause();
          case 'rewind':
            seekBy(-10);
          case 'forward':
            seekBy(10);
          case 'next':
            await next();
          case 'previous':
            await previous();
          case 'stop':
            _session.mediaStopped();
            await player.pause();
        }
    }
  }

  // --------------------------------------------------------------- loading

  Future<VideoItem> Function()? _resolve;
  Duration? _startAt;

  Future<void> _open() async {
    resumedFrom.value = null;
    chapters.clear();
    _chaptersFor = null;
    _chaptersRank = 0;
    _chaptersReadFor = null;
    final resolve = _resolve;
    if (resolve != null) {
      _resolve = null;
      final pending = current;
      buffering.value = true;
      // The shared player may still hold the video left playing in the mini bar.
      await player.stop();
      final VideoItem found;
      try {
        found = await resolve();
      } catch (e) {
        debugPrint('[Video] no stream to play: $e');
        if (!isClosed) await exit();
        return;
      }
      if (isClosed || !identical(current, pending)) return;
      items[index.value] = found;
    }
    final item = current;
    // Resume point decided up front so the player starts right there (no
    // load, then seek, then load again).
    final saved = _resume.positionOf(item.resumeKey);
    final total = item.duration ?? Duration.zero;
    final resumeAt = saved != null && (total == Duration.zero || saved < total - VideoResumeRepository.margin)
        ? saved
        : null;
    final startAt = _startAt;
    _startAt = null; // only for the video it was asked for
    final sw = Stopwatch()..start();
    await _openWithSubtitles(item, () => _session.openItem(item, play: true, start: startAt ?? resumeAt));
    if (resumeAt != null) {
      resumedFrom.value = resumeAt;
      _resumeTimer?.cancel();
      _resumeTimer = Timer(const Duration(seconds: 6), () => resumedFrom.value = null);
    }
    if (item.isStream) {
      _logStart(sw);
      _watchStreamStart(item);
    } else {
      // Which decoder a file got (streams log it once they play).
      Timer(const Duration(seconds: 5), () {
        if (!isClosed && items.isNotEmpty && identical(current, item)) unawaited(_session.logDecoder());
      });
      _watchFileLoad(item);
    }
    _syncPlatform(); // new title for the notification / PiP aspect
  }

  @visibleForTesting
  Future<void> onPlayerError(String e) {
    debugPrint('[Video] $e');
    _lastError = e;
    return _streamFailed();
  }

  /// mpv's last error message (shown if a file won't load).
  String? _lastError;

  /// Local files: if nothing has loaded a few seconds after opening, say so
  /// on screen with mpv's reason, instead of a silent black screen.
  void _watchFileLoad(VideoItem item) {
    _lastError = null;
    Timer(const Duration(seconds: 6), () {
      if (isClosed || !identical(current, item) || player.state.duration > Duration.zero) return;
      debugPrint(
        '[Video] file not loaded after 6 s: ${item.path ?? item.uri} '
        '(playing=${player.state.playing}, buffering=${player.state.buffering}, error=$_lastError)',
      );
      showSnack(
        "Can't play this video",
        _lastError ?? 'The player could not open this file.',
        duration: const Duration(seconds: 6),
      );
    });
  }

  /// Diagnostics: how long until the stream actually plays.
  void _logStart(Stopwatch sw) {
    final from = player.state.position;
    player.stream.position
        .firstWhere((p) => p > from)
        .timeout(const Duration(seconds: 30))
        .then<void>((_) {
          debugPrint(
            '[Video] stream playing after ${sw.elapsedMilliseconds} ms'
            '${current.provisional ? ' (fast links)' : ''}',
          );
          _session.logDecoder();
          // Lag and heat with numbers: the app's drawing while it plays, then dropped frames and the phone's heat.
          final item = current;
          bool still() => !isClosed && identical(current, item);
          Timer(const Duration(seconds: 10), () {
            if (still()) FrameProbe.watch('playing', window: const Duration(seconds: 10));
          });
          Timer(const Duration(seconds: 20), () {
            if (still()) _session.logHealth('20 s');
          });
        })
        .catchError((Object _) => debugPrint('[Video] stream not playing after 30 s'));
  }

  /// A stream that never starts need not report an error: the spinner just turned for ever.
  static const startWithin = Duration(seconds: 20);
  Timer? _startTimer;
  StreamSubscription<Duration>? _startSub;

  /// Moves on from [item] if it has not played [startWithin] after it was opened and nothing more arrives.
  void _watchStreamStart(VideoItem item) {
    _stopWatchingStart();
    _lastError = null;
    if (!item.isStream) return;
    var started = false;
    Duration? last;
    var buffered = Duration.zero;
    // Playing: the position moves on in small steps (the jump to where it resumes is not one).
    _startSub = player.stream.position.listen((p) {
      final before = last;
      last = p;
      if (before != null && p > before && p - before < const Duration(seconds: 5)) started = true;
    });
    void check() {
      if (isClosed || items.isEmpty || !identical(current, item)) return;
      final s = player.state;
      // Playing, or loaded and paused.
      if (started || (!s.playing && s.duration > Duration.zero)) return _stopWatchingStart();
      // A slow network: given more time while the buffer grows.
      if (s.buffer > buffered) {
        buffered = s.buffer;
        _startTimer = Timer(startWithin, check);
        return;
      }
      _stopWatchingStart();
      debugPrint('[Video] stream not started after ${startWithin.inSeconds} s');
      _streamFailed(force: true, play: s.playing || buffering.value);
    }

    _startTimer = Timer(startWithin, check);
  }

  void _stopWatchingStart() {
    _startTimer?.cancel();
    _startSub?.cancel();
    _startSub = null;
  }

  /// The stream already reported as not playing (said once).
  VideoItem? _gaveUpOn;

  void _giveUp(VideoItem item) {
    if (identical(_gaveUpOn, item)) return;
    _gaveUpOn = item;
    _stopWatchingStart();
    debugPrint(
      '[Video] stream failed; nothing left to try (playing=${player.state.playing}, '
      'loaded=${player.state.duration > Duration.zero}, error=$_lastError)',
    );
    showSnack(
      "Can't play this video",
      'It stopped loading. Check your connection and try again.',
      duration: const Duration(seconds: 6),
    );
  }

  /// A YouTube stream that won't play: switch once to its simpler
  /// combined stream, at the same position.
  bool _switching = false;

  ///  - fast links (no yt-dlp) → yt-dlp's links, same quality;
  ///  - yt-dlp's links → the combined 360p stream;
  ///  - nothing left → say so.
  /// [force]: it certainly failed (cut off), skip the "is it stuck" check.
  Future<void> _streamFailed({bool force = false, bool play = true}) async {
    if (!current.isStream || _switching) return;
    final failed = current;
    _switching = true;
    try {
      if (!force) {
        // mpv also reports harmless errors: only switch if playback is
        // really stuck a few seconds later.
        final before = player.state.position;
        await Future<void>.delayed(const Duration(seconds: 3));
        final moved = player.state.position - before > const Duration(milliseconds: 500);
        // Paused on purpose isn't stuck; never loaded, or "playing"
        // without moving, is.
        final stuck = !moved && (player.state.playing || player.state.duration == Duration.zero);
        if (isClosed || !stuck || !identical(current, failed)) return;
      }
      final next = await _session.replacementFor(failed);
      if (isClosed || !identical(current, failed)) return;
      if (next == null) return _giveUp(failed);
      debugPrint(
        '[Video] stream failed; switching to '
        '${failed.provisional ? 'yt-dlp links' : (next.quality ?? 'the combined stream')}',
      );
      await _switchStream(next, play: play);
    } finally {
      _switching = false;
    }
  }

  void startOver() {
    resumedFrom.value = null;
    player.seek(Duration.zero);
  }

  // A paused video isn't saved again and again; every few seconds of playing only its own entry is written.
  void _savePosition({bool onlyIfMoved = false}) {
    if (_session.private || items.isEmpty || duration.value == Duration.zero) return;
    final key = current.resumeKey;
    final at = position.value;
    if (onlyIfMoved && key == _savedKey && at == _savedAt) return;
    _savedKey = key;
    _savedAt = at;
    onlyIfMoved ? _resume.tick(key, at, duration.value) : _resume.save(key, at, duration.value);
  }

  // -------------------------------------------------------------- controls

  void playPause() {
    player.playOrPause();
    showControls();
  }

  /// The video reached its end: the next one in the list, or for a YouTube video on its own the first Up next
  /// video (YouTube's Autoplay, unless turned off in Settings).
  @visibleForTesting
  Future<void> onCompleted() async {
    if (items.isEmpty) return;
    // A stream that "ends" well before its length was cut off by the
    // server: reconnect at that point instead of moving on.
    final total = current.duration ?? duration.value;
    if (current.isStream && total > Duration.zero && position.value < total - const Duration(seconds: 10)) {
      _streamFailed(force: true);
      return;
    }
    if (!_session.private) _resume.save(current.resumeKey, duration.value, duration.value); // finished
    if (hasNext) {
      await next();
    } else if (current.youtubeId != null && _settings.videoAutoplayNext.value && canSkipNext) {
      await next();
    }
  }

  /// The video ended on a TV (TV Link; the phone's own player is paused): the next one, as when it ends here.
  Future<void> endedOnTv() async {
    if (items.isEmpty) return;
    if (!_session.private) _resume.save(current.resumeKey, duration.value, duration.value); // finished
    if (hasNext || (current.youtubeId != null && _settings.videoAutoplayNext.value && canSkipNext)) await next();
  }

  Future<void> next() async {
    if (!hasNext) {
      // A YouTube video on its own: the first Up next video, like YouTube.
      final details = _details;
      if (details == null || details.related.isEmpty) return;
      _session.carryAudioOnly();
      await Get.find<YoutubeController>().watchInPlace(details.related.first, from: details.video.value);
      return;
    }
    _savePosition();
    index.value++;
    await _open();
  }

  Future<void> load(VideoPlaylist args) {
    endHold();
    _resolve = args.resolve;
    _startAt = args.startAt;
    _session.attach(args, _screenHandler);
    return _open();
  }

  Future<void> previous() async {
    final back = !hasPrevious &&
        current.youtubeId != null &&
        Get.isRegistered<YoutubeController>() &&
        Get.find<YoutubeController>().canWatchBack;
    // MX: "previous" restarts the video when more than 3 s in.
    if (position.value > const Duration(seconds: 3) || (!hasPrevious && !back)) {
      await player.seek(Duration.zero);
      return;
    }
    if (back) {
      _session.carryAudioOnly();
      await Get.find<YoutubeController>().watchBack();
      return;
    }
    _savePosition();
    index.value--;
    await _open();
  }

  DateTime? _lastSeekAt;

  void seekBy(int seconds) {
    // Repeated taps add up from the last target; otherwise start from the
    // live position (position.value is only refreshed a few times a second).
    final now = DateTime.now();
    final chained = _lastSeekAt != null && now.difference(_lastSeekAt!) < const Duration(seconds: 1);
    _lastSeekAt = now;
    final base = chained ? position.value : player.state.position;
    final target = _clampPosition(base + Duration(seconds: seconds));
    _positionThrottle.cancel();
    position.value = target;
    player.seek(target);
  }

  void seekTo(Duration d) {
    seekPreview.value = null;
    _positionThrottle.cancel();
    position.value = d;
    _liveSeek.end(d);
    _scheduleHide();
  }

  /// While dragging: the picture follows the finger (fast keyframe seeks, a few a second).
  void previewSeek(Duration d) {
    // A tick when the drag crosses into another chapter, like YouTube's bar.
    if (chapters.length >= 2) {
      final from = Chapters.indexAt(chapters, seekPreview.value ?? position.value);
      if (Chapters.indexAt(chapters, d) != from) unawaited(HapticFeedback.selectionClick());
    }
    seekPreview.value = d;
    _positionThrottle.cancel();
    position.value = d;
    _hideTimer?.cancel();
    _liveSeek.drag(d);
  }

  late final _liveSeek = LiveSeek(fast: _fastSeek, exact: (d) => player.seek(d));

  /// To the nearest keyframe: shows a frame quickly; the exact seek follows when the finger lets go.
  void _fastSeek(Duration d) {
    final mpv = player.platform;
    if (mpv is! NativePlayer) return;
    unawaited(
      mpv.command(['seek', (d.inMilliseconds / 1000).toStringAsFixed(3), 'absolute+keyframes']).catchError((_) {}),
    );
  }

  Duration _clampPosition(Duration d) {
    final max = duration.value;
    if (d < Duration.zero) return Duration.zero;
    return max > Duration.zero && d > max ? max : d;
  }

  void toggleControls() {
    if (controlsVisible.value) {
      _hideControls();
    } else {
      showControls();
    }
  }

  void showControls({bool autoHide = true}) {
    controlsVisible.value = true;
    if (autoHide) {
      _scheduleHide();
    } else {
      _hideTimer?.cancel();
    }
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (!playing.value) return;
    _hideTimer = Timer(const Duration(milliseconds: 3500), () => controlsVisible.value = false);
  }

  void toggleLock() {
    locked.value = !locked.value;
    _flash(locked.value ? Icons.lock_rounded : Icons.lock_open_rounded, locked.value ? 'Locked' : 'Unlocked');
    showControls();
  }

  void cycleFit() {
    fit.value = VideoFit.values[(fit.value.index + 1) % VideoFit.values.length];
    zoom.value = 1;
    _saveView();
    _flash(fit.value.icon, fit.value.label);
    showControls();
  }

  static const followPhone = [
    DeviceOrientation.portraitUp,
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ];

  bool get _viewIsLandscape => screenSize.width > screenSize.height;

  /// Turns with the phone when its auto-rotate is on, stays upright when off. On Android the app reads
  /// that setting itself (MainActivity.followPhone): Flutter's own "follow the phone" left YouTube
  /// videos upright on some phones with auto-rotate on.
  void _followPhone() {
    if (!Platform.isAndroid) {
      SystemChrome.setPreferredOrientations(followPhone);
      return;
    }
    _platform.invokeMethod<bool>('followPhone', {'on': true}).then(
      (auto) => debugPrint('[Video] follows the phone (auto-rotate ${auto == true ? 'on' : 'off'})'),
      onError: (Object e) {
        debugPrint('[Video] follow the phone failed: $e');
        SystemChrome.setPreferredOrientations(followPhone);
      },
    );
  }

  /// Before the player sets the orientation itself (leaving; the rotate button off Android).
  void _stopFollowingPhone() {
    if (Platform.isAndroid) unawaited(_platform.invokeMethod<void>('followPhone', {'on': false}).catchError((_) {}));
  }

  bool? _systemBars;

  void showSystemBars(bool show) {
    if (_systemBars == show) return;
    _systemBars = show;
    SystemChrome.setEnabledSystemUIMode(show ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky);
  }

  void rotate() {
    showControls();
    _turn(!_viewIsLandscape);
  }

  void _turn(bool landscape) {
    if (Platform.isAndroid) {
      // Like YouTube: the choice holds until the phone is turned that way, then the screen follows the
      // phone again (auto-rotate on). MainActivity also lays Flutter's view out again if a phone
      // (Realme) kept its old size after turning.
      _platform.invokeMethod<void>('rotateTo', {'landscape': landscape}).catchError((Object e) {
        debugPrint('[Video] rotate failed: $e');
        _rotateWithFlutter(landscape);
      });
      return;
    }
    _rotateWithFlutter(landscape);
  }

  void _rotateWithFlutter(bool landscape) {
    _stopFollowingPhone();
    SystemChrome.setPreferredOrientations(
      landscape ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight] : [DeviceOrientation.portraitUp],
    );
  }

  /// Leaving: turn upright *before* the screen closes. Turning during the
  /// close animation re-laid out the page behind it mid-flight — a flicker
  /// on some phones. The picture is hidden while the screen turns.
  final exiting = false.obs;

  /// Set by the view: the small player above the watch page is showing.
  bool get watching => _watching;
  bool _watching = false;
  set watching(bool v) {
    if (v == _watching) return;
    _watching = v;
    _syncFrameRate();
  }

  /// Follows what decides the screen rate ([_syncFrameRate]); called by [onInit].
  @visibleForTesting
  void watchFrameRate() {
    _frameRateWorkers = [
      for (final rx in <RxInterface<Object?>>[playing, inPip, _session.videoFps, _session.audioOnly, _session.minimized])
        ever(rx, (_) => _syncFrameRate()),
    ];
  }

  /// The player screen closes (or shrinks into the corner box): the app's usual rate again.
  @visibleForTesting
  void releaseFrameRate() {
    for (final w in _frameRateWorkers) {
      w.dispose();
    }
    _frameRateWorkers = const [];
    _syncFrameRate(closing: true);
  }

  /// The screen rate last asked of Android for the playing video (null: the app's usual, fastest rate).
  double? _sentFps;

  /// While the video plays full screen, Android's screen runs at a rate that suits its frames (MainActivity →
  /// DisplayRate: 30 fps → 60 Hz on a 120 Hz phone) instead of the fastest; anything else gives the usual back.
  void _syncFrameRate({bool closing = false}) {
    if (HostOs.isWindows) return;
    final fps = closing
        ? null
        : VideoFrameRate.wanted(
            android: HostOs.isAndroid,
            playing: playing.value,
            fullScreen: !_watching && !_session.minimized.value,
            inPip: inPip.value,
            pictureOn: !_session.audioOnly.value,
            fps: _session.videoFps.value,
          );
    if (fps == _sentFps) return;
    _sentFps = fps;
    _platform.invokeMethod<void>('videoFrameRate', {'fps': fps}).catchError((Object _) {});
  }

  bool _minimizing = false;

  /// Back on the watch page shrinks the video into the corner, like YouTube; elsewhere it leaves.
  void back() => watching ? minimize() : exit();

  /// The watch page's panel (VideoPlayerView): moves the player between full and the corner box.
  PlayerPanel? panel;

  /// The player is on its way to or from the corner box: the controls and chips aren't laid out in the
  /// shrinking box.
  final panelMoving = false.obs;

  /// Shrinks the player into the corner box (animated on the watch page; at once with reduce motion, or
  /// without [animate] when another screen opens over it right away: it would hide the animation, and the
  /// player's own route must be gone before that screen is pushed).
  void minimize({bool animate = true}) {
    // Still looking the stream up: there is nothing to keep playing in the corner yet. Private files never go there.
    if (current.uri.isEmpty || _session.private) {
      exit();
      return;
    }
    final p = panel;
    if (!animate || p == null || !watching || DeviceProfile.reduceMotion) {
      handOver();
      return;
    }
    controlsVisible.value = false;
    p.collapse();
  }

  /// The player is where the corner box will be: the box takes the picture and this screen closes.
  /// [route]: the player's own route, closed even when something was opened over it meanwhile (Get.back would
  /// close that instead).
  void handOver({Route<dynamic>? route}) {
    if (_minimizing || exiting.value) return;
    if (current.uri.isEmpty || _session.private) {
      exit();
      return;
    }
    _minimizing = true;
    exiting.value = true; // the corner box draws the picture from this frame on
    _session.handOver();
    if (route != null && !route.isCurrent) {
      if (route.isActive) Get.removeRoute(route);
    } else {
      Get.back();
    }
  }

  double viewTop = 0;

  Future<void> exit() async {
    if (exiting.value) return;
    exiting.value = true;
    FrameProbe.watch('player close', window: const Duration(milliseconds: 1800));
    if (_viewIsLandscape) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      _stopFollowingPhone();
      await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
      // Until the window is upright (or ~0.5 s at most).
      for (var i = 0; i < 10; i++) {
        final size = screenSize;
        if (size != Size.zero && size.height >= size.width) break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
    Get.back();
  }

  bool get isPrivate => _session.private;

  /// Watch together: start a room with this video, join a friend's, or see who's in it.
  Future<void> watchTogether() async {
    _hideTimer?.cancel();
    await WatchTogetherSheet.show(fromPlayer: true);
    _scheduleHide();
  }

  /// Play on TV: the video goes to a TV's (or laptop's) browser on the same Wi-Fi; this becomes its remote.
  Future<void> playOnTv() async {
    _hideTimer?.cancel();
    await TvLinkSheet.show();
    _scheduleHide();
  }

  // ------------------------------------------------------------ ⋮ sheet

  /// The file's subtitle and audio tracks and the ones on, from mpv: the top bar's CC button and the ⋮ sheet's
  /// values follow them.
  final subtitleTracks = <SubtitleTrack>[].obs;
  final subtitleTrack = Rxn<SubtitleTrack>();
  final audioTracks = <AudioTrack>[].obs;
  final audioTrack = Rxn<AudioTrack>();

  /// Bumped when a YouTube video's list of subtitles comes in (it isn't a track until one is picked).
  final _captionsIn = 0.obs;

  static bool _real(String id) => id != 'auto' && id != 'no';

  void _followTracks(Tracks t) {
    subtitleTracks.assignAll(t.subtitle.where((s) => _real(s.id)));
    audioTracks.assignAll(t.audio.where((a) => _real(a.id)));
  }

  void _followTrack(Track t) {
    subtitleTrack.value = t.subtitle;
    audioTrack.value = t.audio;
  }

  /// The video has subtitles to show: its own, added ones, or YouTube's.
  bool get hasSubtitles {
    _captionsIn.value;
    if (subtitleTracks.isNotEmpty) return true;
    final id = items.isEmpty ? null : current.youtubeId;
    return (_captions[id] ?? const []).isNotEmpty;
  }

  /// Subtitles are on screen now.
  bool get subtitlesOn {
    final t = subtitleTrack.value;
    return t != null && _real(t.id);
  }

  /// The playing quality as the top bar and the ⋮ sheet name it ("1080p", "Auto"); null for a file without
  /// qualities to pick.
  String? get qualityLabel {
    final item = items.isEmpty ? null : current;
    if (item == null || item.qualities.isEmpty) return null;
    return item.currentQuality?.shortLabel ?? item.quality ?? 'Auto';
  }

  /// The ⋮ sheet's rows, most used first: Quality, Playback speed and Subtitles on top, the rest below a divider; a row is left out where its button used to be (private folder,
  /// no picture-in-picture, one audio track, a file without qualities).
  List<PlayerMenuEntry> get menuEntries {
    final quality = qualityLabel;
    final r = rate.value;
    final sub = subtitleTrack.value;
    final audio = audioTrack.value;
    final bg = backgroundPlay.value;
    final room = !isPrivate && WatchTogetherService.to.role.value != TogetherRole.none;
    final tv = !isPrivate && Get.isRegistered<TvLinkService>() && TvLinkService.to.active;
    return [
      if (quality != null)
        PlayerMenuEntry(action: PlayerMenuAction.quality, icon: Icons.tune_rounded, label: 'Quality', value: quality),
      PlayerMenuEntry(
        action: PlayerMenuAction.speed,
        icon: Icons.slow_motion_video_rounded,
        label: 'Playback speed',
        value: r == 1 ? 'Normal' : '${r}x',
      ),
      PlayerMenuEntry(
        action: PlayerMenuAction.subtitles,
        icon: Icons.closed_caption_rounded,
        label: 'Subtitles',
        value: subtitlesOn ? _trackLabel(sub!.title, sub.language, sub.id) : 'Off',
      ),
      if (audioTracks.length > 1)
        PlayerMenuEntry(
          action: PlayerMenuAction.audioTrack,
          icon: Icons.audiotrack_rounded,
          label: 'Audio track',
          value: audio == null || !_real(audio.id) ? null : _trackLabel(audio.title, audio.language, audio.id),
          group: 1,
        ),
      PlayerMenuEntry(
        action: PlayerMenuAction.audioOnly,
        icon: Icons.headphones_rounded,
        label: 'Audio only',
        value: audioOnly.value ? 'On' : 'Off',
        group: 1,
        active: audioOnly.value,
      ),
      PlayerMenuEntry(
        action: PlayerMenuAction.backgroundPlay,
        icon: bg ? Icons.headphones_rounded : Icons.headset_off_rounded,
        label: 'Background play',
        value: bg ? 'On' : 'Off',
        group: 1,
        active: bg,
      ),
      if (!isPrivate)
        PlayerMenuEntry(
          action: PlayerMenuAction.watchTogether,
          icon: Icons.groups_rounded,
          label: 'Watch together',
          value: room ? 'In a room' : null,
          group: 2,
          active: room,
        ),
      if (!isPrivate)
        PlayerMenuEntry(
          action: PlayerMenuAction.tv,
          icon: Icons.cast_rounded,
          label: 'Play on TV',
          value: tv ? 'On a TV' : null,
          group: 2,
          active: tv,
        ),
    ];
  }

  /// The top bar's ⋮: everything not needed every day. The controls stay up while it is open (the video plays
  /// on under it); a row's own picker opens after it closes.
  Future<void> moreActions() async {
    _hideTimer?.cancel();
    final picked = await PlayerMenuSheet.show(menuEntries);
    switch (picked) {
      case PlayerMenuAction.quality:
        await pickQuality();
      case PlayerMenuAction.speed:
        await pickSpeed();
      case PlayerMenuAction.subtitles:
        await pickSubtitle();
      case PlayerMenuAction.audioTrack:
        await pickAudioTrack();
      case PlayerMenuAction.audioOnly:
        toggleAudioOnly();
      case PlayerMenuAction.backgroundPlay:
        toggleBackgroundPlay();
      case PlayerMenuAction.pip:
        await enterPip();
      case PlayerMenuAction.watchTogether:
        await watchTogether();
      case PlayerMenuAction.tv:
        await playOnTv();
      case null:
        _scheduleHide();
    }
  }

  /// Audio only on or off (the ⋮ sheet; the Audio menu has it too).
  void toggleAudioOnly() {
    _session.setAudioOnly(!audioOnly.value);
    _flash(
      audioOnly.value ? Icons.headphones_rounded : Icons.videocam_rounded,
      audioOnly.value ? 'Audio only' : 'Video on',
    );
    showControls();
  }

  Future<void> pickSpeed() async {
    _hideTimer?.cancel();
    final picked = await showOptionSheet<double>(
      title: 'Playback speed',
      selected: rate.value,
      options: [
        for (final r in const [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0])
          SheetOption(value: r, label: r == 1.0 ? 'Normal' : '${r}x'),
      ],
    );
    if (picked != null) setSpeed(picked);
    _scheduleHide();
  }

  // --------------------------------------------------------- stream quality

  /// Streams only: the quality menu (current one checked). The choice is
  /// also remembered for the next YouTube video.
  Future<void> pickQuality() async {
    final options = current.qualities;
    if (options.isEmpty) return;
    _hideTimer?.cancel();
    final now = current.currentQuality;
    final names = StreamQuality.menuLabels(options);
    final picked = await showOptionSheet<StreamQuality>(
      title: 'Quality',
      selected: now,
      options: [
        for (final (i, q) in options.indexed)
          SheetOption(
            value: q,
            label: names[i],
            subtitle: [
              if (q.codec != null) q.codec!,
              if (q.quality >= 1440 && q.codec != 'H.264') 'may heat the phone',
            ].join(' · '),
          ),
      ],
    );
    _scheduleHide();
    if (picked == null || identical(picked, now)) return;
    StorageService.to.write(AppConstants.kStreamQuality, picked.quality);
    if (Get.isRegistered<DataSaverService>()) DataSaverService.to.manualQuality(current.resumeKey); // theirs wins
    await _switchStream(current.withQuality(picked));
  }

  /// Another stream of the same video (the data saver's quality for the view), at the same position.
  Future<void> switchTo(VideoItem item) => _switchStream(item);

  /// Plays [item] in place of the current one, at the same position.
  Future<void> _switchStream(VideoItem item, {bool? play}) async {
    final at = player.state.position;
    final wasPlaying = play ?? (player.state.playing || buffering.value);
    _savePosition();
    items[index.value] = item;
    buffering.value = true;
    // A new stream drops the subtitles mpv had: they are added again.
    await _openWithSubtitles(item, () => _session.openItem(item, play: wasPlaying, start: at));
    _watchStreamStart(item);
    _syncPlatform(); // new aspect for PiP
  }

  RxBool get audioOnly => _session.audioOnly;

  /// The Audio menu: audio only (no picture) on or off, and the audio track when there are several.
  Future<void> pickAudioTrack() async {
    _hideTimer?.cancel();
    final tracks = player.state.tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
    const listen = 'audio-only';
    final picked = await showOptionSheet<Object>(
      title: 'Audio',
      selected: tracks.isEmpty ? null : player.state.track.audio,
      options: [
        SheetOption<Object>(
          value: listen,
          label: audioOnly.value ? 'Show the video again' : 'Audio only',
          subtitle: audioOnly.value
              ? null
              : current.isStream
                  ? 'No picture: saves battery and data'
                  : 'No picture: saves battery',
          icon: audioOnly.value ? Icons.videocam_rounded : Icons.headphones_rounded,
        ),
        for (final t in tracks) SheetOption<Object>(value: t, label: _trackLabel(t.title, t.language, t.id)),
      ],
    );
    if (picked == listen) {
      _session.setAudioOnly(!audioOnly.value);
    } else if (picked is AudioTrack) {
      await player.setAudioTrack(picked);
    }
    _scheduleHide();
  }

  // YouTube captions for the Subtitles menu: the list when the video opens, a track only when it is picked.
  final _captions = <String, List<ClosedCaptionTrackInfo>>{};
  final _captionsPending = <String, Future<void>>{};

  Future<void> _openWithSubtitles(VideoItem item, Future<void> Function() open) async {
    final id = item.youtubeId;
    if (id == null || player.platform is! NativePlayer || !Get.isRegistered<YoutubeController>()) return open();
    if (!_captions.containsKey(id) && !_captionsPending.containsKey(id)) {
      _captionsPending[id] = Get.find<YoutubeController>()
          .captionTracks(id)
          .then((list) {
            if (isClosed) return;
            _captions[id] = list;
            _captionsIn.value++;
          }, onError: (Object e) => debugPrint('[Video] YouTube subtitles for $id: $e'))
          .whenComplete(() => _captionsPending.remove(id));
    }
    // The track shown now comes back on in the new stream (a quality switch or a replaced stream).
    final keep = player.state.track.subtitle.title;
    final opening = ++_subtitlesOpen;
    // mpv attaches subtitles to a loaded file only, and says nothing when there is none yet: so the wait for this
    // file's duration starts before it is opened (a new file, even the same video in another quality, goes from no
    // duration to its length).
    final loaded = keep == null
        ? null
        : player.stream.duration.firstWhere((d) => d > Duration.zero).timeout(const Duration(minutes: 5));
    try {
      await open();
    } catch (_) {
      loaded?.ignore();
      rethrow;
    }
    if (loaded != null) unawaited(_restoreCaption(id, keep!, loaded, opening));
  }

  // Only the newest open adds the track back: an older one finishing late would add it a second time.
  int _subtitlesOpen = 0;

  Future<void> _restoreCaption(String id, String keep, Future<Duration> loaded, int opening) async {
    try {
      final track = Subtitles.keptTrack(await _captionsOf(id), keep);
      if (track == null) return;
      final path = await Get.find<YoutubeController>().captionFile(id, track);
      await loaded;
      if (path == null || isClosed || opening != _subtitlesOpen || current.youtubeId != id) return;
      await (player.platform as NativePlayer).command(['sub-add', path, 'select', keep, track.language.code]);
    } on TimeoutException {
      debugPrint('[Video] YouTube subtitles for $id: the video never started');
    } catch (e) {
      debugPrint('[Video] YouTube subtitles for $id: $e');
    } finally {
      loaded.ignore();
    }
  }

  Future<List<ClosedCaptionTrackInfo>> _captionsOf(String id) async {
    await _captionsPending[id];
    return _captions[id] ?? const [];
  }

  Future<void> pickSubtitle() async {
    _hideTimer?.cancel();
    final tracks = player.state.tracks.subtitle.where((t) => t.id != 'auto' && t.id != 'no').toList();
    final id = current.youtubeId;
    final shown = {for (final t in tracks) t.title};
    final captions = [
      for (final c in _captions[id] ?? const <ClosedCaptionTrackInfo>[])
        if (!shown.contains(Subtitles.titleOf(c))) c,
    ];
    final picked = await showOptionSheet<Object>(
      title: 'Subtitles',
      selected: player.state.track.subtitle,
      options: [
        SheetOption(value: SubtitleTrack.no(), label: 'Off'),
        for (final t in tracks) SheetOption(value: t, label: _trackLabel(t.title, t.language, t.id)),
        for (final c in captions) SheetOption(value: c, label: Subtitles.titleOf(c)),
      ],
    );
    if (picked is SubtitleTrack) {
      await player.setSubtitleTrack(picked);
    } else if (picked is ClosedCaptionTrackInfo && id != null) {
      await _addCaption(id, picked);
    } else if (picked == null && tracks.isEmpty && captions.isEmpty) {
      showSnack(
        'Subtitles',
        _captionsPending.containsKey(id)
            ? 'Still loading this video\'s subtitles. Try again in a moment.'
            : 'This video has no subtitles.',
        duration: const Duration(seconds: 2),
      );
    }
    _scheduleHide();
  }

  Future<void> _addCaption(String id, ClosedCaptionTrackInfo track) async {
    String? path;
    try {
      path = await Get.find<YoutubeController>().captionFile(id, track);
    } catch (e) {
      debugPrint('[Video] YouTube subtitles for $id: $e');
    }
    if (isClosed || current.youtubeId != id) return;
    if (path == null) {
      showSnack(
        'Subtitles',
        'These subtitles could not be loaded. Try again in a moment.',
        duration: const Duration(seconds: 2),
      );
      return;
    }
    await (player.platform as NativePlayer).command([
      'sub-add',
      path,
      'select',
      Subtitles.titleOf(track),
      track.language.code,
    ]);
  }

  static String _trackLabel(String? title, String? language, String id) =>
      [title, language?.toUpperCase()].whereType<String>().where((s) => s.isNotEmpty).join(' • ').ifEmpty('Track $id');

  // -------------------------------------------------------------- gestures

  _Drag? _drag;
  Offset _dragStart = Offset.zero, _dragStartGlobal = Offset.zero;
  double _startZoom = 1, _startBrightness = 0.5, _startVolume = 0.5;
  Duration _startPosition = Duration.zero;

  /// Known before a swipe starts: waiting for them at the start (two calls to Android) left the first moves
  /// of a brightness or volume swipe starting from 50 %, then jumping.
  double? _brightness, _volume;

  void _watchLevels() {
    ScreenBrightness.instance.application.then((v) => _brightness ??= v, onError: (Object _) {});
    // Also follows the volume keys.
    VolumeController.instance.addListener((v) => _volume = v);
  }

  /// The speed while a finger rests on the playing video, as in YouTube.
  static const holdSpeed = 2.0;

  final holding = false.obs;
  double _speedBeforeHold = 1;

  /// Fingers that came down during a hold don't seek or zoom, also after it ends.
  bool _swipeOff = false;

  @visibleForTesting
  void setSpeed(double v) => unawaited(player.setRate(v));

  /// Only while the video plays, at less than 2x (a hold never slows it down), and not in a Watch together room,
  /// where the speed is everyone's.
  bool get canHold =>
      playing.value &&
      !locked.value &&
      !inPip.value &&
      !panelMoving.value &&
      rate.value < holdSpeed &&
      (_session.private || WatchTogetherService.to.role.value == TogetherRole.none);

  void startHold() {
    if (holding.value || !canHold) return;
    holding.value = true;
    _speedBeforeHold = rate.value;
    setSpeed(holdSpeed);
    unawaited(HapticFeedback.selectionClick());
    _hideControls();
  }

  /// Back to the speed before the hold: the finger let go, or the video paused, changed or left the screen.
  void endHold() {
    if (!holding.value) return;
    holding.value = false;
    setSpeed(_speedBeforeHold);
  }

  void onScaleStart(ScaleStartDetails d) {
    _swipeOff = holding.value;
    if (locked.value || _swipeOff) return;
    _drag = d.pointerCount >= 2 ? _Drag.zoom : null;
    _dragStart = d.localFocalPoint;
    _dragStartGlobal = d.focalPoint;
    _startZoom = zoom.value;
    _startPosition = position.value;
    _startBrightness = _brightness ?? 0.5;
    _startVolume = _volume ?? 0.5;
  }

  void onScaleUpdate(ScaleUpdateDetails d) {
    if (locked.value || _swipeOff || viewSize == Size.zero) return;
    if (d.pointerCount >= 2) _drag = _Drag.zoom;
    final delta = d.localFocalPoint - _dragStart;
    if (_drag == null) {
      if (delta.distance < 14) return; // ignore jitter
      _drag = delta.dx.abs() > delta.dy.abs()
          ? _Drag.seek
          // The small player above the watch page: down shrinks it into the corner, like YouTube.
          : watching && delta.dy > 0
          ? _Drag.dismiss
          : (_dragStart.dx < viewSize.width / 2 ? _Drag.brightness : _Drag.volume);
    }
    switch (_drag!) {
      case _Drag.dismiss:
        // The box shrinks under the finger: measured on the screen, not in the moving box.
        panel?.drag(d.focalPoint.dy - _dragStartGlobal.dy);
      case _Drag.zoom:
        zoom.value = (_startZoom * d.scale).clamp(1.0, 4.0);
        _show(Icons.zoom_in_rounded, '${(zoom.value * 100).round()}%');
      case _Drag.seek:
        // A full-width swipe = 90 s, like MX's fine seek.
        final offset = Duration(milliseconds: (delta.dx / viewSize.width * 90000).round());
        final target = _clampPosition(_startPosition + offset);
        previewSeek(target);
        final diff = target - _startPosition;
        final sign = diff.isNegative ? '−' : '+';
        _show(
          diff.isNegative ? Icons.fast_rewind_rounded : Icons.fast_forward_rounded,
          '$sign${Formatters.duration(diff.abs())}\n'
          '${Formatters.duration(target)} / ${Formatters.duration(duration.value)}',
        );
      case _Drag.brightness:
        final v = (_startBrightness - delta.dy / (viewSize.height * 0.8)).clamp(0.0, 1.0);
        _brightness = v;
        ScreenBrightness.instance.setApplicationScreenBrightness(v);
        _show(Icons.brightness_6_rounded, '${(v * 100).round()}%', level: v);
      case _Drag.volume:
        final v = (_startVolume - delta.dy / (viewSize.height * 0.8)).clamp(0.0, 1.0);
        _volume = v;
        VolumeController.instance.setVolume(v);
        _show(v == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded, '${(v * 100).round()}%', level: v);
    }
  }

  void onScaleEnd(ScaleEndDetails d) {
    if (_swipeOff) return;
    if (_drag == _Drag.zoom) _saveView();
    if (_drag == _Drag.dismiss) {
      final p = panel;
      if (p == null) {
        if (d.velocity.pixelsPerSecond.dy > 900) minimize();
      } else {
        p.release(d.velocity.pixelsPerSecond.dy);
      }
    }
    if (_drag == _Drag.seek && seekPreview.value != null) seekTo(seekPreview.value!);
    _drag = null;
    _hideFeedbackSoon();
  }

  /// Left third: −10 s, right third: +10 s (repeated taps add up), middle:
  /// play/pause.
  void onDoubleTap(Offset at) {
    if (locked.value || viewSize == Size.zero) return;
    // The first tap of the two already showed or hid the controls (taps act at once): put them back.
    final before = _visibleBeforeTap;
    if (before != null && controlsVisible.value != before) before ? showControls() : _hideControls();
    final x = at.dx / viewSize.width;
    if (x > 0.35 && x < 0.65) {
      playPause();
      return;
    }
    final step = x <= 0.35 ? -10 : 10;
    skipRipple.value = skipRipple.value.sign == step.sign ? skipRipple.value + step : step;
    seekBy(step);
    _rippleTimer?.cancel();
    _rippleTimer = Timer(const Duration(milliseconds: 800), () => skipRipple.value = 0);
  }

  /// Controls before the last single tap, so a double tap can undo what its first tap did.
  bool? _visibleBeforeTap;

  /// Right after a tap showed the controls (a double tap's window): they don't take touches yet.
  final tapWindow = false.obs;
  Timer? _tapWindowTimer;

  void onTap(Offset at) {
    _visibleBeforeTap = controlsVisible.value;
    if (locked.value) {
      // Only the unlock button appears while locked.
      showControls();
      return;
    }
    toggleControls();
    if (controlsVisible.value) {
      tapWindow.value = true;
      _tapWindowTimer?.cancel();
      _tapWindowTimer = Timer(kDoubleTapTimeout, () => tapWindow.value = false);
    }
  }

  void _hideControls() {
    controlsVisible.value = false;
    _hideTimer?.cancel();
  }

  void _show(IconData icon, String text, {double? level}) {
    _feedbackTimer?.cancel();
    feedback.value = GestureFeedback(icon: icon, text: text, level: level);
  }

  void _flash(IconData icon, String text) {
    _show(icon, text);
    _hideFeedbackSoon();
  }

  void _hideFeedbackSoon() {
    _feedbackTimer?.cancel();
    _feedbackTimer = Timer(const Duration(milliseconds: 700), () => feedback.value = null);
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}

/// The watch page's player panel, driven by the controller's gestures and back.
abstract interface class PlayerPanel {
  /// A finger pulling the player down by [dy] logical pixels since it touched it.
  void drag(double dy);

  /// The finger let go at [velocity] pixels a second (down positive): into the corner or back to full.
  void release(double velocity);

  /// Shrink into the corner, then hand over to the corner box (back, the chevron).
  void collapse();
}
