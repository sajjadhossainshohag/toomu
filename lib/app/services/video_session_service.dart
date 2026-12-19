import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/utils/youtube_loudness.dart';
import '../core/utils/battery_drain.dart';
import '../core/utils/device_profile.dart';
import '../core/utils/frame_stats.dart';
import '../core/utils/host_os.dart';
import '../core/utils/open_files.dart';
import '../core/utils/subtitles.dart';
import '../core/utils/video_frame_rate.dart';
import '../core/utils/zero_copy.dart';
import '../data/models/video_item.dart';
import '../data/models/youtube_stream.dart';
import '../data/providers/local_video_provider.dart';
import '../data/repositories/video_resume_repository.dart';
import '../routes/app_pages.dart';
import '../modules/video_player/controllers/video_playback_controller.dart';
import '../modules/video_player/controllers/watch_details_controller.dart';
import 'data_saver_service.dart';
import 'diagnostics_service.dart';
import 'settings_service.dart';
import 'stream_proxy.dart';
import 'ytdlp_service.dart';

/// Owns the video player so playback can outlive the player screen:
/// with background play on, leaving the player keeps the audio going
/// (notification + mini bar), and reopening resumes the same session.
class VideoSessionService extends GetxService {
  static VideoSessionService get to => Get.find();

  static const _platform = MethodChannel('toomu/video');

  /// One player for the whole app, made on first use and then reused:
  /// a new mpv + video surface per video made opening the player stutter,
  /// and media_kit destroys a disposed mpv on the UI thread 5 s later (a
  /// stall right after closing).
  Player? _player;
  VideoController? _video;
  Player get player => _player!;
  bool get hasPlayer => _player != null;
  VideoController get video => _video!;

  /// A video is loaded (player screen open, or playing in the background).
  bool _active = false;
  bool private = false; // private folder: nothing of it may outlive the player or show outside the PIN

  final items = <VideoItem>[].obs;
  final index = 0.obs;

  /// Playing with no player screen open (shows the mini bar).
  final inBackground = false.obs;
  final playing = false.obs;

  /// Shrunk into the corner of the app (YouTube's minimize): still playing, picture on.
  final minimized = false.obs;

  /// The corner box's side and height, once the person has moved it (FloatingVideo.restRect); the player
  /// screen shrinks into the same spot.
  bool cornerLeft = false;
  double? cornerTop;

  /// Set by [reopen] from the corner box: the player screen opens at the corner and grows to full
  /// ([expandGesture]: with the finger, else by itself). Taken by the screen when it is built.
  bool expandFromCorner = false;
  PanelGesture? expandGesture;

  VideoItem? get current => items.isEmpty ? null : items[index.value];

  /// Set while a player screen is attached; receives PiP / button events.
  void Function(MethodCall call)? _screen;

  final List<StreamSubscription<dynamic>> _subs = [];

  VideoSessionService init() {
    // Buttons from the PiP window / background notification land here even
    // when no player screen is open.
    _platform.setMethodCallHandler((call) async {
      // Native notes for the diagnostics log (MainActivity).
      if (call.method == 'log') {
        debugPrint('${call.arguments}');
        return;
      }
      final screen = _screen;
      if (screen != null) return screen(call);
      if (call.method == 'action' && _active) {
        final action = call.arguments as String;
        if (action.startsWith('seek:')) {
          await player.seek(Duration(milliseconds: int.tryParse(action.substring(5)) ?? 0));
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
            await player.seek(player.state.position - const Duration(seconds: 10));
          case 'forward':
            await player.seek(player.state.position + const Duration(seconds: 10));
          case 'next':
            await _skip(1);
          case 'previous':
            if (player.state.position > const Duration(seconds: 3) || index.value == 0) {
              await player.seek(Duration.zero);
            } else {
              await _skip(-1);
            }
          case 'stop':
            mediaStopped();
            await stop();
        }
      }
    });
    return this;
  }

  /// Called by the player screen. Returns true when it re-joins the running
  /// session (same playlist position), so it must not reopen the file.
  bool attach(VideoPlaylist args, void Function(MethodCall call) onPlatformCall) {
    _screen = onPlatformCall;
    final same = _active &&
        args.items.length == items.length &&
        args.index == index.value &&
        args.items.isNotEmpty &&
        args.items[args.index].resumeKey == current?.resumeKey;
    _outsideBuild(() {
      inBackground.value = false;
      minimized.value = false;
    });
    if (same) {
      setVideoEnabled(true); // still audio only if that was chosen
      return true;
    }

    if (_active) _savePosition();
    private = args.private;
    _releaseDetails(args.items);
    items.assignAll(args.items);
    index.value = args.index.clamp(0, args.items.length - 1);
    _ensurePlayer();
    _active = true;
    newVideoChoices();
    player.setRate(1.0);
    player.setAudioTrack(AudioTrack.auto());
    player.setSubtitleTrack(SubtitleTrack.auto());
    return false;
  }

  void _ensurePlayer() {
    // Never disposed: media_kit destroys mpv on the UI thread, which froze the app ("not responding")
    // when the player was released in the background.
    if (_player != null) return;
    // mpv's warnings and errors go to the diagnostics log (why a file or
    // stream won't open).
    MediaKit.ensureInitialized(); // loads libmpv: on first video, not at app start
    _player = Player(
      configuration: PlayerConfiguration(
        title: 'Toomu',
        // media_kit's libmpv (Android and Windows) is built without mpv's on-screen controller: its osc=no only
        // logs "property not found" on every video. osd-level is set in _configure instead.
        osc: true,
        logLevel: MPVLogLevel.warn,
        // Read-ahead; media_kit also uses it for the seek-back cache, which _configure makes smaller.
        bufferSize: DeviceProfile.lowEnd ? 16 << 20 : 32 << 20,
      ),
    );
    _video = VideoController(
      _player!,
      configuration: Platform.isAndroid
          ? VideoControllerConfiguration(hwdec: _androidHwdecNow)
          : const VideoControllerConfiguration(),
    );
    _configure(_player!);
    // Android: the open-file count once a minute while a video plays (see [checkOpenFiles]).
    if (Platform.isAndroid) _filesTimer ??= Timer.periodic(const Duration(minutes: 1), (_) => checkOpenFiles());
    // Android: the battery every 30 s while a video plays, for the health line's drain.
    if (Platform.isAndroid) _batteryTimer ??= Timer.periodic(const Duration(seconds: 30), (_) => sampleBattery());
    _subs.addAll([
      player.stream.log.listen((l) => mpvLog('[mpv] ${l.level} ${l.prefix}: ${l.text.trim()}')),
      player.stream.playing.listen((v) {
        playing.value = _active && v;
        _markHardwareVideo();
        syncMedia();
      }),
      player.stream.duration.listen((_) => syncMedia()),
      // The video's frame rate once its picture is known (each video, each quality), for the screen rate.
      player.stream.videoParams.listen((v) {
        if (_active && videoFps.value == null && (v.dw ?? 0) > 0) unawaited(readFps());
      }),
      player.stream.rate.listen((_) => syncMedia()),
      // Seeks (from anywhere) move the media controls' seek bar.
      player.stream.position.listen(_checkDrift),
      player.stream.completed.listen((done) {
        if (!done || !_active || !inBackground.value) return;
        final item = current;
        final total = item?.duration ?? player.state.duration;
        if (item != null &&
            item.isStream &&
            total > Duration.zero &&
            player.state.position < total - const Duration(seconds: 10)) {
          _recoverInBackground(item); // cut off by the server, not the end
          return;
        }
        _savePosition(finished: true);
        if (index.value < items.length - 1) {
          _skip(1);
        } else {
          stop();
        }
      }),
    ]);
  }

  /// Player screen closing. With [keepPlaying] the audio continues in the
  /// background; otherwise the session ends.
  Future<void> detach({
    required bool keepPlaying,
    bool minimize = false,
    void Function(MethodCall call)? screen,
  }) async {
    // Up next: the new screen attaches before the replaced one closes; that one must not end the new video.
    if (screen != null && !identical(screen, _screen)) return;
    _screen = null;
    if (keepPlaying && _active && !private) {
      inBackground.value = true;
      minimized.value = minimize;
      if (!minimize) setVideoEnabled(false); // audio only until the player is reopened
      return;
    }
    await stop();
  }

  Future<void> stopIfPlaying(Iterable<String> paths) async {
    final path = current?.path;
    if (_active && path != null && paths.contains(path)) await stop();
  }

  /// Ends the session (mini bar ✕, notification Close, music starting…).
  Future<void> stop() async {
    _savePosition();
    _releaseDetails();
    inBackground.value = false;
    minimized.value = false;
    _endSession();
    await _stopMedia();
  }

  void _releaseDetails([Iterable<VideoItem> keep = const []]) {
    final kept = {for (final k in keep) k.youtubeId};
    for (final item in items) {
      final id = item.youtubeId;
      if (id != null && !kept.contains(id) && Get.isRegistered<WatchDetailsController>(tag: id)) {
        Get.delete<WatchDetailsController>(tag: id, force: true);
      }
    }
  }

  @visibleForTesting
  set debugActive(bool on) => _active = on;

  /// mpv's video is off (audio only). Kept after a video ends: mpv keeps it for the next file.
  bool _videoOff = false;

  /// The picture is being decoded (and, for YouTube, downloaded) now.
  bool get videoShown => !_videoOff;

  /// Records what [setVideoEnabled] sends to mpv (tests have no player).
  @visibleForTesting
  void Function(bool on)? debugVideoTrack;

  /// Audio only, chosen in the player's Audio menu: no video decoded or, for streams with separate audio
  /// (YouTube), downloaded, even with the player open. Saves battery and data; lasts until turned off or
  /// another video is opened.
  final audioOnly = false.obs;

  /// Whether the player would show video now (it's visible); [audioOnly] still keeps it off.
  bool _videoWanted = true;

  /// Set when the player moves on by itself (autoplay, Next, Previous through Up next): the next video keeps
  /// [audioOnly].
  bool _carryAudioOnly = false;

  void carryAudioOnly() => _carryAudioOnly = audioOnly.value;

  /// Choices from the last video don't carry over (mpv keeps them), except [audioOnly] when the player moved
  /// on by itself.
  @visibleForTesting
  void newVideoChoices() {
    if (!_carryAudioOnly) audioOnly.value = false;
    _carryAudioOnly = false;
    setVideoEnabled(true);
  }

  void setAudioOnly(bool on) {
    audioOnly.value = on;
    _applyVideo();
  }

  /// Turns video decoding off while nobody can see it (background play)
  /// and back on when the player is visible again (unless [audioOnly]).
  void setVideoEnabled(bool on) {
    _videoWanted = on;
    _applyVideo();
  }

  void _applyVideo() {
    final on = _videoWanted && !audioOnly.value;
    if (!_active || _videoOff == !on) return;
    _videoOff = !on;
    _markHardwareVideo();
    _video?.notifier.value?.videoOff = !on; // a new surface in zero-copy mode must not turn it back on
    final debug = debugVideoTrack;
    if (debug != null) return debug(on);
    player.setVideoTrack(on ? VideoTrack.auto() : VideoTrack.no());
  }

  String? _lastMpvLog;
  int _badTimestamps = 0;
  static const _softwareAfter = 30;
  String? _hwdecBefore;

  /// This video fell back to the CPU ([_softwareDecode]).
  bool _softwareNow = false;

  /// Keeps DiagnosticsService's marker while the phone's hardware decoder is at work (Android, a video
  /// playing with its picture on), so a crash with no tombstone in that time is put down to the decoder.
  void _markHardwareVideo() => DiagnosticsService.hardwareVideo(
        hardwareVideoPlaying(
          android: Platform.isAndroid,
          hardware: _androidHwdecNow != 'no' && !_softwareNow,
          active: _active,
          playing: playing.value,
          pictureOn: !_videoOff,
        ),
        zeroCopy: _zeroCopyNow,
      );

  /// Set by the player screen: it is in picture-in-picture (a video opened then doesn't start zero-copy).
  bool inPip = false;

  /// This video is drawn zero-copy ([ZeroCopy]).
  bool _zeroCopyNow = false;
  bool get zeroCopyNow => _zeroCopyNow;

  /// Records the output and decoder [_useOutput] sets (tests have no player).
  @visibleForTesting
  void Function(String vo, String hwdec)? debugOutput;

  /// mpv's output and decoder for what plays next. A change of output goes the way media_kit takes a new surface
  /// for `mediacodec_embed`: the video track off (the decoder lets go of the surface), the decoder and the output
  /// set, then the track back on (unless the video is off), so the surface never has two users at once.
  /// Returns false when [vo] could not be set (the decoder is then the copy's, [androidHwdec] or the CPU).
  Future<bool> _useOutput(String vo, String hwdec) async {
    final debug = debugOutput;
    if (debug != null) {
      debug(vo, hwdec);
      return true;
    }
    final mpv = _player?.platform;
    if (mpv is! NativePlayer) return false;
    void log(Object e) => debugPrint('[Video] output $vo: $e');
    // The first video: media_kit_video may still be making its output (waited for only to leave mpv's own).
    var out = _video?.notifier.value;
    if (out == null && vo != ZeroCopy.copyOutput) {
      try {
        out = await _video?.platform.future.timeout(const Duration(seconds: 5));
      } catch (_) {}
    }
    final now = out?.output ?? ZeroCopy.copyOutput;
    if (now == vo) {
      await mpv.setProperty('hwdec', hwdec).catchError(log);
      return true;
    }
    if (out == null || out.output == null) {
      // Never the direct decoder without its own output: that is the surface race of mpv's `mediacodec`.
      await mpv.setProperty('hwdec', hwdec == ZeroCopy.hwdec ? _androidHwdecNow : hwdec).catchError(log);
      return false;
    }
    try {
      await mpv.setProperty('vid', 'no');
      await mpv.setProperty('hwdec', hwdec);
      await out.setOutput(vo);
      if (!_videoOff) await mpv.setProperty('vid', 'auto');
      return true;
    } catch (e) {
      log(e);
      return false;
    }
  }

  @visibleForTesting
  static bool hardwareVideoPlaying({
    required bool android,
    required bool hardware,
    required bool active,
    required bool playing,
    required bool pictureOn,
  }) =>
      android && hardware && active && playing && pictureOn;

  @visibleForTesting
  void Function(String hwdec)? debugHwdec;

  @visibleForTesting
  void Function(String name, String value)? debugSet;

  @visibleForTesting
  void mpvLog(String line) {
    // Repeated frame timestamps: Android's hardware decoder breaks on some videos (picture lags or goes black,
    // audio plays on). Reopening only helps until it breaks again.
    if (line.contains('Invalid video timestamp')) {
      if (++_badTimestamps == _softwareAfter) unawaited(_softwareDecode());
      if (_badTimestamps > 3) return;
    }
    // mpv turns the sound off when an audio filter (YouTube's loudness) can't start: drop the filter instead.
    if (line.contains('Audio filter initialized failed')) unawaited(_dropAudioFilter());
    if (line != _lastMpvLog) debugPrint(line);
    _lastMpvLog = line;
  }

  Future<void> _dropAudioFilter() async {
    debugPrint('[Video] audio filter failed: playing without it, so the sound stays on');
    // mpv also turns the audio track off; clearing the filter alone left the video silent, so it is picked again.
    for (final (name, value) in const [('af', ''), ('aid', 'auto')]) {
      final debug = debugSet;
      if (debug != null) {
        debug(name, value);
        continue;
      }
      final mpv = _player?.platform;
      if (mpv is! NativePlayer) return;
      await mpv.setProperty(name, value).catchError((Object e) => debugPrint('[Video] audio filter: $e'));
    }
  }

  Future<void> _softwareDecode() async {
    debugPrint('[Video] $_softwareAfter broken frame timestamps: software decoding for this video');
    _softwareNow = true;
    _markHardwareVideo();
    if (_zeroCopyNow) {
      // A zero-copy output shows no frame decoded on the CPU: back to mpv's own renderer first.
      _zeroCopyNow = false;
      _markHardwareVideo();
      await _useOutput(ZeroCopy.copyOutput, 'no');
      return;
    }
    final debug = debugHwdec;
    if (debug != null) return debug('no');
    final mpv = _player?.platform;
    if (mpv is! NativePlayer) return;
    try {
      _hwdecBefore = await mpv.getProperty('hwdec');
      await mpv.setProperty('hwdec', 'no');
    } catch (e) {
      debugPrint('[Video] software decoding: $e');
    }
  }

  /// Next / previous video with no player screen open.
  Future<void> _skip(int delta) async {
    final to = index.value + delta;
    if (to < 0 || to >= items.length) return;
    _savePosition();
    index.value = to;
    await openItem(current!);
    syncMedia();
  }

  /// What to play when [failed] (a stream) stops working:
  ///  - fast links (no yt-dlp) → yt-dlp's links at the same quality;
  ///  - yt-dlp's links → the combined 360p stream.
  Future<VideoItem?> replacementFor(VideoItem failed) async {
    final id = failed.youtubeId;
    if (!failed.provisional || id == null) return failed.fallback;
    try {
      final info = await YtDlpService.to
          .info('https://www.youtube.com/watch?v=$id')
          .timeout(const Duration(seconds: 90));
      return YoutubeStream.pick(info,
              videoId: id,
              title: failed.title,
              preferred: failed.currentQuality?.quality ?? YoutubeStream.defaultQuality) ??
          failed.fallback;
    } catch (e) {
      debugPrint('[Video] yt-dlp links unavailable: $e');
      return failed.fallback;
    }
  }

  Future<void> _recoverInBackground(VideoItem failed) async {
    final at = player.state.position;
    final next = await replacementFor(failed);
    if (next == null || !_active || !identical(current, failed)) return;
    debugPrint('[Video] stream cut off in background; reconnecting');
    items[index.value] = next;
    await openItem(next, start: at);
  }

  /// Android's sound output, as in VLC: AudioTrack takes 5.1/7.1 and Android mixes it to the phone's stereo
  /// (center and bass channels included, the phone's own sound effects applied) the way it does for VLC and
  /// MX Player. media_kit's OpenSL ES output takes stereo only, so mpv mixed movies down itself and dropped the
  /// bass (LFE) channel: thin sound, voices lower than in other players. OpenSL ES stays as the fallback.
  static const androidAudioOptions = {'ao': 'audiotrack,opensles', 'audio-channels': 'auto'};

  /// mpv options media_kit doesn't set the way streams need them. Called
  /// right after the player is created and never awaited: these calls are
  /// queued behind the player's start-up just like `open()`, and ahead of
  /// it, so nothing ever waits on them.
  static void _configure(Player p) {
    final mpv = p.platform;
    if (mpv is! NativePlayer) return;
    void set(String name, String value) {
      mpv.setProperty(name, value).catchError((Object e) => debugPrint('[Video] mpv option $name: $e'));
    }

    if (Platform.isAndroid) androidAudioOptions.forEach(set);
    // YouTube streams come through the local stream proxy, which may hold a
    // read for a while (fast links running out, waiting for yt-dlp's):
    // media_kit's 5 s would make mpv give up and reconnect in a loop.
    set('network-timeout', '60');
    // Read ahead into the memory buffer only. On disk, read-ahead has
    // no size limit: more mobile data and more work for the phone.
    set('cache-on-disk', 'no');
    // Already-played video kept for seeking back: enough for a −10 s double-tap at 1080p, not a second full
    // buffer. Further back is fetched again.
    set('demuxer-max-back-bytes', '${DeviceProfile.lowEnd ? 6 << 20 : 12 << 20}');
    // Data saver: ~40 s of read-ahead instead of minutes (changed live by DataSaverService).
    if (Get.isRegistered<DataSaverService>()) DataSaverService.to.mpvOptions.forEach(set);
    // Sidecar subtitles are added explicitly in openItem; mpv's own search would add them twice.
    set('sub-auto', 'no');
    set('osd-level', '0');
    // One picture per video frame, timed by the audio: the video surface makes Flutter draw a frame for each
    // picture mpv hands it, so mpv's display-synced modes (redrawing at the screen's rate, blending frames)
    // would have the app redraw 60-120 times a second for a 24-30 fps video. mpv's defaults, kept on purpose.
    set('video-sync', 'audio');
    set('interpolation', 'no');
  }

  Future<void> logDecoder() async {
    final mpv = _player?.platform;
    if (mpv is! NativePlayer) return;
    try {
      final codec = await mpv.getProperty('video-codec');
      final hw = await mpv.getProperty('hwdec-current');
      await decoderStarted(hw);
      final fps = await readFps();
      debugPrint('[Video] decoding ${codec.split(' ').first} ${player.state.width}x${player.state.height}'
          '${fps == null ? '' : ' ${VideoFrameRate.label(fps)} fps'} with '
          '${hw.isEmpty || hw == 'no' ? 'software (CPU)' : 'hardware (${zeroCopyLabel(hw, zeroCopy: _zeroCopyNow)})'}');
    } catch (e) {
      debugPrint('[Video] decoder unknown: $e');
    }
  }

  /// mpv's decoder for the open video is known ([hwdec] = `hwdec-current`). A zero-copy video that came up on
  /// the CPU (mpv's direct decoder didn't start, and it fell back without a word: 1080p then played late) goes
  /// back to copy mode, which decodes in hardware.
  @visibleForTesting
  Future<void> decoderStarted(String hwdec) async {
    if (!_zeroCopyNow || (hwdec.isNotEmpty && hwdec != 'no') || _softwareNow) return;
    debugPrint('[Video] zero-copy decoder did not start: copy mode for this video');
    _zeroCopyNow = false;
    _markHardwareVideo();
    await _useOutput(ZeroCopy.copyOutput, _androidHwdecNow);
  }

  /// The playing video's own frame rate (mpv's, from the file or measured), or null before it is known. Kept in
  /// [videoFps], which the player screen sends to Android as the screen rate it wants while full screen.
  Future<double?> readFps() async {
    final mpv = _player?.platform;
    if (mpv is! NativePlayer) return null;
    Future<String?> prop(String name) => mpv.getProperty(name).then<String?>((v) => v, onError: (Object _) => null);
    final fps = VideoFrameRate.parse(await prop('container-fps'), await prop('estimated-vf-fps'));
    if (_active) videoFps.value = fps;
    return fps;
  }

  /// See [readFps]; null for a new video until it is read.
  final videoFps = Rxn<double>();

  /// Android's hardware decoding, copied into memory and drawn from there. mpv's direct path ("mediacodec",
  /// media_kit's pick) decodes into the video surface, which doesn't exist yet when a file opens ("Both surface
  /// and native_window are NULL", "Failed to flush codec") and was running each time long videos crashed after
  /// 20-50 minutes; the copy costs a little memory bandwidth, not a CPU decode.
  static const androidHwdec = 'mediacodec-copy';

  /// [androidHwdec], or the CPU after the phone's decoder crashed on this system version (SettingsService).
  static String get _androidHwdecNow => !Get.isRegistered<SettingsService>() ||
          SettingsService.to.hardwareDecoding
      ? androidHwdec
      : 'no';

  Future<void> logHealth(String after) async {
    final mpv = _player?.platform;
    if (mpv is! NativePlayer) return;
    try {
      final fps = await readFps();
      debugPrint(healthLine(
        after: after,
        hwdec: zeroCopyLabel(await mpv.getProperty('hwdec-current'), zeroCopy: _zeroCopyNow),
        dropped: await mpv.getProperty('frame-drop-count'),
        decoderDropped: await mpv.getProperty('decoder-frame-drop-count'),
        memoryMb: ProcessInfo.currentRss >> 20,
        heat: await DiagnosticsService.heatNow(),
        files: Platform.isAndroid ? (await OpenFiles.count())?.line : null,
        battery: Platform.isAndroid ? _battery.line() : null,
        video: VideoFrameRate.healthPart(width: player.state.width, height: player.state.height, fps: fps),
        frames: FrameStatsLog.video.line(),
      ));
      _battery.reset();
      FrameStatsLog.video.reset(hz: FrameStatsLog.hz);
    } catch (e) {
      debugPrint('[Video] health unknown: $e');
    }
  }

  Timer? _filesTimer;
  Timer? _batteryTimer;
  final _battery = BatteryDrain();

  /// One battery reading while a video plays (Android), for the next health line's drain.
  Future<void> sampleBattery() async {
    if (!_active || !playing.value) return;
    try {
      final m = await _diagnostics.invokeMapMethod<Object?, Object?>('battery');
      _battery.add(BatterySample.fromMap(m, DateTime.now()));
    } catch (_) {}
  }

  final _filesGuard = OpenFilesGuard();
  int _collects = 0;
  static const _diagnostics = MethodChannel('toomu/diagnostics');
  static const _mediaKitVideo = MethodChannel('com.alexmercerind/media_kit_video');

  /// Once a minute while a video plays (Android): counts the app's open files and steps in before the app runs
  /// out of them. Flutter 3.41's video texture left one file (the frame's sync fence) open per video frame
  /// until Java's garbage collector ran (flutter/flutter#188161, fixed in Flutter 3.44.7; kept as a safety
  /// net), and a HONOR phone on Android 17 was aborted
  /// ~22 minutes into every movie ("acquireNextBufferLocked failed to apply transaction. status=-24", too many
  /// open files). A collection closes those fences; if the count still climbs, the picture gets a new surface.
  Future<void> checkOpenFiles() async {
    if (!_active || !playing.value || _checkingFiles) return;
    _checkingFiles = true;
    try {
      final before = await OpenFiles.count();
      if (before == null) return;
      final step = _filesGuard.check(before.open, limit: before.limit, now: DateTime.now());
      if (step == OpenFilesAction.none) return;
      await _diagnostics.invokeMethod<void>('collectGarbage').catchError((Object _) {});
      _collects++;
      if (step == OpenFilesAction.refresh) {
        await _refreshPicture();
        debugPrint('[Video] ${before.line}: refreshed the picture');
      }
      // Logged the first time per video, and whenever collecting didn't help: not every minute of a movie.
      await Future<void>.delayed(const Duration(seconds: 3));
      final after = await OpenFiles.count();
      if (after == null) return;
      if (_collects == 1 || after.open > before.open * 0.8) {
        debugPrint('[Video] ${before.line}: collected Java\'s leftovers → ${after.open} open');
      }
    } catch (e) {
      debugPrint('[Video] open files check: $e');
    } finally {
      _checkingFiles = false;
    }
  }

  bool _checkingFiles = false;

  /// A new picture surface for the video (media_kit_video's `VideoOutputManager.Refresh`, Toomu's patch): a new
  /// ImageReader, the old one closed once its frames are shown; mpv moves to the new surface at the same spot.
  Future<void> _refreshPicture() async {
    final p = _player;
    if (p == null) return;
    try {
      await _mediaKitVideo.invokeMethod<void>('VideoOutputManager.Refresh', {'handle': (await p.handle).toString()});
    } catch (e) {
      debugPrint('[Video] picture refresh: $e');
    }
  }

  @visibleForTesting
  static String healthLine({
    required String after,
    required String hwdec,
    required String dropped,
    required String decoderDropped,
    required int memoryMb,
    required String heat,
    String? files,
    String? battery,
    String? video,
    String? frames,
  }) {
    final decoder = hwdec.isEmpty || hwdec == 'no' ? 'software decoding (CPU)' : 'hardware decoding ($hwdec)';
    return '[Video] after $after: $decoder; frames dropped $dropped (late to the screen), '
        '$decoderDropped (decoder too slow); app memory $memoryMb MB; phone $heat${files == null ? '' : '; $files'}'
        '${battery == null ? '' : '; $battery'}${video == null ? '' : '; $video'}${frames == null ? '' : '; $frames'}';
  }

  /// Opens [item] in the player (at [start] if given): a file, or a stream
  /// with its separate audio track. YouTube media goes through the stream
  /// proxy (fast, piece by piece; see StreamProxy).
  Future<void> openItem(VideoItem item, {bool play = true, Duration? start}) async {
    final p = player;
    String route(String url) => item.isStream
        ? StreamProxy.to.wrap(url, headers: item.httpHeaders, videoId: item.youtubeId, partial: item.partial)
        : url;
    final video = route(item.playable);
    final audioUri = item.audioUri;
    final path = item.path;
    if (path != null) {
      final file = File(path);
      final exists = file.existsSync();
      debugPrint('[Video] opening file ${path.split('/').last} '
          '(${exists ? '${(file.lengthSync() / 1048576).toStringAsFixed(1)} MB' : 'MISSING'})');
    }
    final mpv = p.platform;
    _filesGuard.reset();
    _battery.reset();
    videoFps.value = null;
    FrameStatsLog.video.reset(hz: FrameStatsLog.hz);
    _collects = 0;
    _badTimestamps = 0;
    _softwareNow = false;
    final hwdec = _hwdecBefore;
    _hwdecBefore = null;
    if (Platform.isAndroid || debugOutput != null) await _androidOutputFor(item);
    if (mpv is NativePlayer) {
      if (hwdec != null && !Platform.isAndroid) {
        await mpv.setProperty('hwdec', hwdec).catchError((Object e) => debugPrint('[Video] hwdec: $e'));
      }
      // YouTube's loudness normalization: a loud video is turned down to YouTube's level, as in its app, with
      // the player's volume (the phone's mpv has no volume filter). Set per open, so other videos play as they
      // are; `af` is cleared too, as builds before this one left a loudness filter there.
      for (final (name, value) in [('af', ''), ('volume', YoutubeLoudness.mpvVolume(item.youtubeId))]) {
        await mpv.setProperty(name, value).catchError((Object e) => debugPrint('[Video] loudness: $e'));
      }
      try {
        // mpv keeps sub-files for every later file, so it is reset per open.
        await mpv.command(['change-list', 'sub-files', 'clr', '']);
        for (final s in path == null ? const <String>[] : Subtitles.sidecarsOf(path)) {
          await mpv.command(['change-list', 'sub-files', 'append', s]);
        }
      } catch (e) {
        debugPrint('[Video] subtitle files: $e');
      }
    }
    await p.open(
      Media(
        audioUri == null ? video : edl(video, route(audioUri)),
        httpHeaders: item.httpHeaders.isEmpty ? null : item.httpHeaders,
        start: start != null && start > Duration.zero ? start : null,
      ),
      play: play,
    );
  }

  /// Android: the decoder Settings asks for (also undoes the software fallback of the last video), drawn
  /// zero-copy where that is being tried and suits [item].
  Future<void> _androidOutputFor(VideoItem item) async {
    _zeroCopyNow = zeroCopyFor(item);
    _markHardwareVideo();
    final ok = await _useOutput(
      _zeroCopyNow ? ZeroCopy.output : ZeroCopy.copyOutput,
      _zeroCopyNow ? ZeroCopy.hwdec : _androidHwdecNow,
    );
    if (!ok && _zeroCopyNow) {
      _zeroCopyNow = false;
      _markHardwareVideo();
    }
  }

  @visibleForTesting
  Future<void> debugUseOutputFor(VideoItem item) => _androidOutputFor(item);

  /// mpv's `hwdec-current` as the log says it: "mediacodec, zero-copy" while drawn zero-copy.
  @visibleForTesting
  static String zeroCopyLabel(String hwdec, {required bool zeroCopy}) =>
      zeroCopy && hwdec.isNotEmpty && hwdec != 'no' ? '$hwdec, zero-copy' : hwdec;

  /// Whether [item] is drawn zero-copy: Android, the Diagnostics test on and safe on this build
  /// ([SettingsService.zeroCopyAllowed]), and a video that suits it ([ZeroCopy.use]).
  @visibleForTesting
  bool zeroCopyFor(VideoItem item) => ZeroCopy.use(
        android: Platform.isAndroid || debugOutput != null,
        allowed: Get.isRegistered<SettingsService>() && SettingsService.to.zeroCopyAllowed,
        private: private,
        inPip: inPip,
        item: item,
      );

  /// One mpv "file" made of a video stream and a separate audio stream
  /// (mpv's EDL format, with the same headers mpv's own YouTube support
  /// uses): one buffer for both, both opened while loading.
  /// `%N%` = the next N bytes are taken literally (URLs contain ';' etc.).
  @visibleForTesting
  static String edl(String video, String audio) {
    String part(String s) => '!new_stream;!no_clip;!no_chapters;%${utf8.encode(s).length}%$s';
    return 'edl://${part(video)};${part(audio)}';
  }

  /// Artwork bytes for the media controls.
  Future<Uint8List?> _art(VideoItem item) async {
    if (item.id != null) return VideoThumbCache.load(item.id!);
    final url = item.thumbnailUrl;
    if (url == null) return null;
    try {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      final res = await (await client.getUrl(Uri.parse(url))).close();
      if (res.statusCode != 200) return null;
      final bytes = await consolidateHttpClientResponseBytes(res);
      client.close();
      return bytes;
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------- system media controls

  /// The Android media session (notification, lock screen, headset
  /// buttons) is up.
  bool _mediaOn = false;
  String? _artFor;
  Duration _sentPosition = Duration.zero;
  DateTime _sentAt = DateTime.now();
  bool _syncing = false, _syncAgain = false;

  /// Shows / updates the system media controls while background play is on
  /// (removes them when it's turned off). Safe to call often.
  Future<void> syncMedia() async {
    if (_syncing) {
      _syncAgain = true;
      return;
    }
    _syncing = true;
    try {
      do {
        _syncAgain = false;
        await _syncMediaOnce();
      } while (_syncAgain);
    } finally {
      _syncing = false;
    }
  }

  Future<void> _syncMediaOnce() async {
    final item = current;
    if (!_active || item == null || HostOs.isWindows) return;
    final enabled = SettingsService.to.videoBackgroundPlay.value && !private;
    if (!enabled) {
      if (_mediaOn) await _stopMedia();
      return;
    }
    final state = player.state;
    if (!state.playing && !_mediaOn) return; // nothing to show yet

    final args = <String, Object?>{
      'title': item.title,
      'subtitle': item.folder ?? 'Toomu',
      'playing': state.playing,
      'position': state.position.inMilliseconds,
      'duration': (state.duration > Duration.zero ? state.duration : item.duration ?? Duration.zero)
          .inMilliseconds,
      'speed': state.rate,
      'hasNext': index.value < items.length - 1,
    };
    final newItem = _artFor != item.resumeKey;
    if (newItem) {
      args['art'] = await _art(item);
    }
    if (!_active) return;
    try {
      final ok = await _platform.invokeMethod<bool>(_mediaOn ? 'updateBackground' : 'startBackground', args);
      if (ok == true) {
        _mediaOn = true;
        _artFor = item.resumeKey;
        _sentPosition = state.position;
        _sentAt = DateTime.now();
      }
    } on PlatformException catch (e) {
      debugPrint('[Video] media controls: $e');
    }
  }

  /// Resyncs when the real position strays from what the controls show
  /// (a seek, a stall).
  void _checkDrift(Duration position) {
    if (!_mediaOn || !_active) return;
    final elapsed = DateTime.now().difference(_sentAt);
    final expected = player.state.playing
        ? _sentPosition + elapsed * player.state.rate
        : _sentPosition;
    if ((position - expected).abs() > const Duration(milliseconds: 1500)) syncMedia();
  }

  /// The user closed the media controls (they're already gone).
  void mediaStopped() {
    _mediaOn = false;
    _artFor = null;
  }

  Future<void> _stopMedia() async {
    final wasOn = _mediaOn;
    mediaStopped();
    if (wasOn) await _platform.invokeMethod<void>('stopBackground');
  }

  /// Mini bar or corner tap: back to the full player, same session. From the corner box the player grows
  /// out of it (following [gesture], the finger dragging the box up, when given).
  void reopen({PanelGesture? gesture}) {
    if (!_active) return;
    expandFromCorner = minimized.value;
    expandGesture = minimized.value ? gesture : null;
    Get.toNamed(Routes.videoPlayer, arguments: VideoPlaylist(items.toList(), index.value));
  }

  /// The player screen has shrunk into the corner and is closing: the corner box takes the picture in the
  /// same frame the screen stops drawing it (no gap, no two pictures). The screen's detach confirms it.
  void handOver() {
    if (!_active || private) return;
    _outsideBuild(() {
      inBackground.value = true;
      minimized.value = true;
    });
  }

  void _savePosition({bool finished = false}) {
    final item = current;
    // Private files leave no trace in the resume positions, which Android backs up.
    if (!_active || item == null || private) return;
    final total = player.state.duration;
    VideoResumeRepository.instance.save(item.resumeKey, finished ? total : player.state.position, total);
  }

  /// Unloads the video; the player itself stays for the next one.
  /// Called whenever the video session ends (watch together ends its room then).
  final onSessionEnd = <void Function()>[];

  void _endSession() {
    if (!_active) return;
    _active = false;
    for (final f in onSessionEnd.toList()) {
      f();
    }
    // _videoOff stays: mpv keeps video off for later files too, so the next video must turn it back on.
    _player?.stop();
    _outsideBuild(() {
      playing.value = false;
      videoFps.value = null;
    });
    DiagnosticsService.hardwareVideo(false);
  }

  /// The player screen attaches while it is being built (its controller is
  /// created then). Changing state other widgets watch (the mini bar) in
  /// the middle of a build is an error, so such changes wait until the
  /// frame is done.
  void _outsideBuild(void Function() change) {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => change());
    } else {
      change();
    }
  }
}

/// A finger dragging the corner box up: the player screen, opened under it, follows [dy] (logical pixels,
/// negative = up) until [release] says how fast it was let go (pixels a second, negative = up).
class PanelGesture extends ChangeNotifier {
  double dy = 0;
  double? velocity;

  void move(double by) {
    dy += by;
    notifyListeners();
  }

  void release(double v) {
    velocity = v;
    notifyListeners();
  }
}
