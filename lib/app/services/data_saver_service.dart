import 'dart:async';
import 'dart:ui' show PlatformDispatcher, Size;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';

import '../core/utils/data_saver.dart';
import '../core/utils/device_profile.dart';
import '../core/utils/host_os.dart';
import '../core/values/app_constants.dart';
import '../data/models/video_item.dart';
import '../data/models/youtube_stream.dart';
import '../modules/video_player/controllers/video_playback_controller.dart';
import 'settings_service.dart';
import 'storage_service.dart';
import 'stream_proxy.dart';
import 'video_session_service.dart';

/// Smart data saver: less mobile data for YouTube streams with no visible loss of picture (DataSaver has the
/// rules). While it is on (Auto: the network is metered; or Always):
///  - the smallest codec of the same picture the phone decodes in hardware (YoutubeStream.saverCodecs);
///  - about 40 s of read-ahead instead of mpv's minutes;
///  - no more pixels than the player's view shows (inline, mini player, PiP; full screen gets the full
///    quality), stepping back up when it grows;
///  - picture off while it can't be seen in picture-in-picture (screen off).
/// It also meters what streams take, per day, network and video, and what the saver saved (measured only).
class DataSaverService extends GetxService with WidgetsBindingObserver {
  DataSaverService({MethodChannel? channel, Stream<dynamic>? networkEvents})
      : _channel = channel ?? const MethodChannel('toomu/data_saver'),
        _events = networkEvents;

  static DataSaverService get to => Get.find();

  /// The saver is on right now (false when the service isn't there, as in most tests).
  static bool get isActive => Get.isRegistered<DataSaverService>() && to.active.value;

  final MethodChannel _channel;
  final Stream<dynamic>? _events;
  StreamSubscription<dynamic>? _networkSub;
  final List<Worker> _workers = [];
  Timer? _tick;

  final metered = false.obs;
  final network = NetworkKind.other.obs;
  final active = false.obs;

  /// Bumped when the meter changes (the Data saver page listens).
  final meterVersion = 0.obs;
  DataMeter _meter = DataMeter();

  /// The data meter, with what streamed since the last tick added.
  DataMeter get meter {
    _flushStreamed(notify: false); // read in the page's build: no rebuild from here
    return _meter;
  }

  /// Bytes streamed per video since the last tick: the proxy reports every network packet (hundreds a second on
  /// a fast line), so they are added to the meter, and the page told, once per tick.
  final Map<String?, int> _streamed = {};
  bool _dirty = false;
  DateTime _savedAt = DateTime.now();

  HardwareDecoders hardware = HardwareDecoders.unknown;

  /// The time (tests set their own).
  DateTime Function() clock = DateTime.now;

  SettingsService get _settings => SettingsService.to;
  StorageService get _storage => StorageService.to;

  /// Its own file: written every minute while streaming, where the settings file holds the history and the feed.
  StorageService get _meterStorage => StorageService.dataMeter;
  VideoSessionService? get _session => Get.isRegistered<VideoSessionService>() ? VideoSessionService.to : null;

  DataSaverService init() {
    _meter = DataMeter.fromJson(_meterStorage.read<Map<dynamic, dynamic>>(AppConstants.kDataMeter));
    final cached = _storage.read<Map<dynamic, dynamic>>(AppConstants.kHardwareDecoders);
    final build = DeviceProfile.systemBuild;
    final known = cached != null && build.isNotEmpty && cached['build'] == build;
    if (known) hardware = HardwareDecoders.fromJson(cached);
    _workers.add(ever(_settings.dataSaverMode, (_) => _update()));
    if (HostOs.isAndroid || _events != null) {
      unawaited(_channel
          .invokeMapMethod<String, Object?>('network')
          .then((m) => m == null ? null : applyNetwork(m), onError: (Object e) => debugPrint('[DataSaver] network: $e')));
      _networkSub = (_events ?? const EventChannel('toomu/data_saver/network').receiveBroadcastStream()).listen(
        (m) => m is Map ? applyNetwork(m) : null,
        onError: (Object e) => debugPrint('[DataSaver] network events: $e'),
      );
      if (!known && build.isNotEmpty) unawaited(_askDecoders(build));
    }
    if (Get.isRegistered<StreamProxy>()) StreamProxy.to.meter = countStreamed;
    final session = _session;
    if (session != null) _workers.add(ever(session.minimized, _miniPlayer));
    WidgetsBinding.instance.addObserver(this);
    _tick = Timer.periodic(const Duration(seconds: 5), (_) => _onTick());
    _update();
    return this;
  }

  Future<void> _askDecoders(String build) async {
    try {
      final m = await _channel.invokeMapMethod<String, Object?>('hardwareDecoders');
      if (m == null) return;
      hardware = HardwareDecoders.fromJson(m);
      _storage.write(AppConstants.kHardwareDecoders, {'build': build, ...hardware.toJson()});
      debugPrint('[DataSaver] hardware decoders: AV1 ${hardware.av1}, VP9 ${hardware.vp9}, H.264 ${hardware.h264}');
      _update();
    } catch (e) {
      debugPrint('[DataSaver] decoders unknown: $e');
    }
  }

  void applyNetwork(Map<dynamic, dynamic> m) {
    _flushStreamed(); // what came so far went over the network before
    _offByNetwork = true;
    metered.value = m['metered'] == true;
    network.value = NetworkKind.parse(m['kind'] as String?);
    _update();
    _offByNetwork = false;
  }

  /// The saver went off because the network changed (not by the person's choice): Wi-Fi may come and go.
  bool _offByNetwork = false;

  /// The saver is off because the network changed last (Wi-Fi came), not because the person turned it off.
  bool _offWithWifi = false;

  void _update() {
    final on = DataSaver.active(_settings.dataSaverMode.value, metered: metered.value, windows: HostOs.isWindows);
    final changed = on != active.value;
    active.value = on;
    YoutubeStream.saverCodecs = on
        ? DataSaver.codecOrder(
            hw: hardware,
            hardwareDecoding: _settings.hardwareDecoding,
            windows: HostOs.isWindows,
            lowEnd: DeviceProfile.lowEnd,
          )
        : null;
    YoutubeStream.saverCap = on ? _capAtStart : null;
    if (changed) {
      _offWithWifi = !on && _offByNetwork;
      debugPrint('[DataSaver] ${on ? 'on' : 'off'} (${_settings.dataSaverMode.value.label}, '
          '${network.value.label}${metered.value ? ', metered' : ''})');
      applyReadAhead();
      reconsiderQuality();
    }
  }

  // ------------------------------------------------------------------ read-ahead

  /// mpv's read-ahead options for now (VideoSessionService sets them when it makes the player).
  Map<String, String> get mpvOptions => DataSaver.mpvReadAhead(saver: active.value, lowEnd: DeviceProfile.lowEnd);

  @visibleForTesting
  void Function(String name, String value)? debugMpv;

  /// Live, mid-playback: mpv takes these options for the open file too.
  void applyReadAhead() {
    final debug = debugMpv;
    if (debug != null) return mpvOptions.forEach(debug);
    final session = _session;
    if (session == null || !session.hasPlayer) return;
    final mpv = session.player.platform;
    if (mpv is! NativePlayer) return;
    mpvOptions.forEach((name, value) {
      mpv.setProperty(name, value).catchError((Object e) => debugPrint('[DataSaver] mpv $name: $e'));
    });
  }

  // ------------------------------------------------------------------ resolution

  /// The player's view in physical pixels (null: none showing).
  Size? _viewPx;

  /// Resume keys whose quality the person chose in the player: the saver leaves them alone.
  final _manual = <String>{};

  void manualQuality(String resumeKey) {
    _manual.add(resumeKey);
    if (_manual.length > 20) _manual.remove(_manual.first);
    _pending?.cancel();
  }

  /// The player screen laid out its video box ([logical] size × [dpr]).
  void playerView(Size logical, double dpr) {
    _viewPx = logical * dpr;
    reconsiderQuality(); // also when only the video changed (cheap: a timer at most)
  }

  void _miniPlayer(bool on) {
    if (!on) return; // the player screen reports its own size when it opens again
    final view = PlatformDispatcher.instance.implicitView;
    if (view == null) return;
    _viewPx = DataSaver.miniPlayerPx(view.physicalSize / view.devicePixelRatio, view.devicePixelRatio);
    reconsiderQuality();
  }

  int get _preferred => _storage.read<int>(AppConstants.kStreamQuality) ?? YoutubeStream.defaultQuality;

  /// The start quality for a new YouTube video (YoutubeStream.pick): the view it will open in. Upright, the
  /// watch page's 16:9 box across the screen; turned, the whole screen.
  int? _capAtStart(List<int> available, int preferred) {
    var px = _viewPx;
    if (px == null || !Get.isRegistered<VideoPlaybackController>()) {
      final view = PlatformDispatcher.instance.implicitView;
      if (view == null) return null;
      final s = view.physicalSize;
      px = s.height > s.width ? Size(s.width, s.width * 9 / 16) : s;
    }
    return DataSaver.visibleCap(viewPx: px, videoAspect: 16 / 9, available: available, preferred: preferred);
  }

  /// The quality [item] would play without the saver's size cap.
  StreamQuality? uncappedOf(VideoItem item) {
    if (item.qualities.isEmpty) return null;
    final pref = _preferred;
    return item.qualities.firstWhere((q) => q.quality <= pref, orElse: () => item.qualities.last);
  }

  /// What [item] should play at now: the view's size while the saver is on, else the usual quality. Null:
  /// leave it (the person chose, no qualities, a fallback stream, nothing on screen).
  @visibleForTesting
  StreamQuality? targetFor(VideoItem item, {required bool saverOn, required Size? viewPx}) {
    final now = item.currentQuality;
    final uncapped = uncappedOf(item);
    if (now == null || uncapped == null || item.youtubeId == null || _manual.contains(item.resumeKey)) return null;
    if (!saverOn) return now.quality < uncapped.quality ? uncapped : null; // back to the usual quality
    if (viewPx == null) return null;
    final aspect = now.width > 0 && now.height > 0 ? now.width / now.height : 16 / 9;
    final cap = DataSaver.visibleCap(
      viewPx: viewPx,
      videoAspect: aspect,
      available: [for (final q in item.qualities) q.quality],
      preferred: uncapped.quality,
    );
    if (cap == null || cap == now.quality) return null;
    return item.qualities.firstWhere((q) => q.quality == cap);
  }

  Timer? _pending;
  StreamQuality? _pendingTarget;

  @visibleForTesting
  static Duration stepUpAfter = const Duration(milliseconds: 1500);
  @visibleForTesting
  static Duration stepDownAfter = const Duration(seconds: 6);
  @visibleForTesting
  static Duration settleAfter = const Duration(seconds: 20);

  @visibleForTesting
  bool Function()? debugBusy;

  /// Records the switches instead of making them (tests).
  @visibleForTesting
  void Function(VideoItem item)? debugSwitch;

  /// Switches quality when the target differs from what plays, after the size has held for a moment (a
  /// rotation or a PiP resize in progress doesn't switch twice).
  void reconsiderQuality() {
    final session = _session;
    final item = session?.current;
    if (session == null || item == null || (session.inBackground.value && !session.minimized.value)) {
      _pending?.cancel();
      _pendingTarget = null;
      return;
    }
    final target = targetFor(item, saverOn: active.value, viewPx: _viewPx);
    if (target == null) {
      _pending?.cancel();
      _pendingTarget = null;
      return;
    }
    if (identical(target, _pendingTarget) && (_pending?.isActive ?? false)) return;
    _pending?.cancel();
    _pendingTarget = target;
    final up = target.quality > (item.currentQuality?.quality ?? 0);
    // Back to the usual quality because Wi-Fi came: only once it has stayed a while (at the edge of its reach it
    // comes and goes, and each switch reopens the stream).
    final settling = up && !active.value && _offWithWifi;
    void fire() {
      final now = _session?.current;
      if (now == null || now.resumeKey != item.resumeKey) {
        _pendingTarget = null;
        return;
      }
      // Loading (no position yet: the switch would start it over) or a seek in progress: a little later.
      if (_busy()) {
        _pending = Timer(stepUpAfter, fire);
        return;
      }
      _pendingTarget = null;
      final still = targetFor(now, saverOn: active.value, viewPx: _viewPx);
      if (still == null || still.quality != target.quality) return;
      debugPrint('[DataSaver] ${now.currentQuality?.label} → ${still.label} '
          '(${active.value ? 'what the view shows' : 'saver off'})');
      unawaited(_switchTo(now.withQuality(still)));
    }

    _pending = Timer(settling ? settleAfter : (up ? stepUpAfter : stepDownAfter), fire);
  }

  /// The player is loading, buffering or being dragged to another point: not the moment to switch streams.
  bool _busy() {
    final debug = debugBusy;
    if (debug != null) return debug();
    final session = _session;
    if (session == null || !session.hasPlayer) return false;
    final state = session.player.state;
    if (state.buffering || state.duration == Duration.zero) return true;
    return Get.isRegistered<VideoPlaybackController>() && Get.find<VideoPlaybackController>().seekPreview.value != null;
  }

  Future<void> _switchTo(VideoItem item) async {
    final debug = debugSwitch;
    if (debug != null) return debug(item);
    final session = _session;
    if (session == null || session.current == null) return;
    if (!session.minimized.value && Get.isRegistered<VideoPlaybackController>()) {
      await Get.find<VideoPlaybackController>().switchTo(item);
      return;
    }
    // The mini player: no player screen to do it.
    final p = session.player;
    final at = p.state.position;
    final playing = p.state.playing || p.state.buffering;
    session.items[session.index.value] = item;
    await session.openItem(item, play: playing, start: at);
  }

  // ------------------------------------------------------------------ picture off in PiP

  /// The picture is off because of the saver (picture-in-picture with the screen off).
  bool videoOffBySaver = false;

  /// The app went out of sight while playing in picture-in-picture (screen off): like background play's
  /// audio only, but only with the saver on — background play itself already turns the picture off.
  static void hiddenInPip() {
    if (!isActive) return;
    final s = to._session;
    if (s == null) return;
    s.setVideoEnabled(false);
    to.videoOffBySaver = true;
  }

  /// Visible again: the picture the saver turned off comes back. Also when the screen comes back on with the
  /// PiP window showing, which Flutter's lifecycle doesn't report (the player hears it from Android).
  static void shown() {
    if (!Get.isRegistered<DataSaverService>() || !to.videoOffBySaver) return;
    to.videoOffBySaver = false;
    to._session?.setVideoEnabled(true);
  }

  // ------------------------------------------------------------------ meter

  /// From StreamProxy: [fromYouTube] bytes fetched for a player of [videoId].
  void countStreamed(String? videoId, int fromYouTube, int served) {
    if (fromYouTube > 0) _streamed[videoId] = (_streamed[videoId] ?? 0) + fromYouTube;
  }

  void _flushStreamed({bool notify = true}) {
    if (_streamed.isEmpty) return;
    final at = clock();
    _streamed.forEach((id, bytes) {
      _meter.addUsed(at: at, kind: network.value, bytes: bytes, videoId: id, title: _titleOf(id));
    });
    _streamed.clear();
    _dirty = true;
    if (notify) meterVersion.value++;
  }

  String? _titleOf(String? videoId) {
    if (videoId == null) return null;
    for (final item in _session?.items ?? const <VideoItem>[]) {
      if (item.youtubeId == videoId) return item.title;
    }
    return null;
  }

  void _changed() {
    _dirty = true;
    meterVersion.value++;
  }

  void saveMeter() {
    _flushStreamed();
    if (!_dirty) return;
    _dirty = false;
    _savedAt = clock();
    _meterStorage.write(AppConstants.kDataMeter, _meter.toJson());
  }

  String? _lastKey;
  Duration _lastPos = Duration.zero;

  /// One accounting step: [position] of [item] now. Media time played since the last step (seeks and pauses
  /// don't count) saved what DataSaver.saved says, from the bitrates of the streams involved.
  @visibleForTesting
  void account(VideoItem item, {required Duration position, required bool playing, required bool videoShown}) {
    final key = item.resumeKey;
    final delta = position - _lastPos;
    final same = key == _lastKey;
    _lastKey = key;
    _lastPos = position;
    if (!same || !playing || delta <= Duration.zero || delta > const Duration(seconds: 30)) return;
    final now = item.currentQuality;
    if (now == null || item.youtubeId == null) return;
    final uncapped = _manual.contains(key) ? null : uncappedOf(item);
    final offBySaver = videoOffBySaver && !videoShown;
    if (!videoShown && !offBySaver) return; // audio only by choice or background play: not the saver's doing
    // Without the saver: the usual stream at the uncapped quality (only when the saver lowered it).
    final lowered = uncapped != null && uncapped.quality > now.quality;
    final saved = DataSaver.saved(
      mediaSeconds: delta.inMilliseconds / 1000,
      actualBps: now.bitrate,
      plainBps: now.usual.bitrate,
      uncappedBps: lowered ? uncapped.usual.bitrate : (offBySaver ? now.usual.bitrate : null),
      videoOffBySaver: offBySaver,
    );
    if (saved.codec + saved.resolution + saved.audioOnly <= 0) return;
    _meter.addSaved(at: clock(), saved: saved, videoId: item.youtubeId, title: item.title);
    _changed();
  }

  String? _checkedDecoderFor;

  @visibleForTesting
  Future<String> Function()? debugHwdecCurrent;

  void _onTick() {
    _flushStreamed();
    final session = _session;
    final item = session?.current;
    if (session != null && item != null && session.hasPlayer && item.isStream) {
      final state = session.player.state;
      account(item, position: state.position, playing: state.playing, videoShown: session.videoShown);
      if (state.playing && state.position > const Duration(seconds: 3)) unawaited(checkDecoder(item));
    }
    if (_dirty && clock().difference(_savedAt) > const Duration(minutes: 1)) saveMeter();
  }

  /// A codec the saver traded into (AV1, VP9) because the phone lists a hardware decoder for it, but mpv decodes
  /// it on the CPU (its decoder build may lack it on MediaCodec, or the chip can't take this size): never that
  /// codec again on this system build, and this video goes back to the usual one, before it heats the phone.
  /// Judged only from mpv's answer for a picture being decoded with hardware decoding on: an empty answer (the
  /// decoder is still starting) or a picture turned off says nothing.
  @visibleForTesting
  Future<void> checkDecoder(VideoItem item) async {
    final now = item.currentQuality;
    final plain = now?.plain;
    if (now == null || plain == null || now.codec == plain.codec || _checkedDecoderFor == item.resumeKey) return;
    final codec = switch (now.codec) { 'AV1' => VideoCodec.av1, 'VP9' => VideoCodec.vp9, _ => null };
    if (codec == null || HostOs.isWindows || !_settings.hardwareDecoding) return;
    if (!(_session?.videoShown ?? false)) return;
    String hw;
    try {
      final debug = debugHwdecCurrent;
      if (debug != null) {
        hw = await debug();
      } else {
        final mpv = _session?.player.platform;
        if (mpv is! NativePlayer) return;
        hw = await mpv.getProperty('hwdec-current');
      }
    } catch (_) {
      return;
    }
    if (hw.isEmpty || !(_session?.videoShown ?? false)) return; // not known yet: asked again on the next tick
    _checkedDecoderFor = item.resumeKey;
    if (hw != 'no') return;
    debugPrint('[DataSaver] ${now.codec} decodes on the CPU here: back to ${plain.codec}, no ${now.codec} on this '
        'system build');
    hardware = hardware.without(codec);
    final build = DeviceProfile.systemBuild;
    if (build.isNotEmpty) _storage.write(AppConstants.kHardwareDecoders, {'build': build, ...hardware.toJson()});
    _update();
    final list = [for (final q in item.qualities) q.codec == now.codec ? q.usual : q];
    final i = item.qualities.indexOf(now);
    final rebuilt = VideoItem(
      uri: '',
      title: item.title,
      duration: item.duration,
      remoteKey: item.remoteKey,
      thumbnailUrl: item.thumbnailUrl,
      fallback: item.fallback,
      qualities: list,
      provisional: item.provisional,
      partial: item.partial,
    ).withQuality(list[i]);
    await _switchTo(rebuilt);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) saveMeter();
  }

  @override
  void onClose() {
    saveMeter();
    _tick?.cancel();
    _pending?.cancel();
    _networkSub?.cancel();
    for (final w in _workers) {
      w.dispose();
    }
    WidgetsBinding.instance.removeObserver(this);
    YoutubeStream.saverCodecs = null;
    YoutubeStream.saverCap = null;
    if (Get.isRegistered<StreamProxy>() && StreamProxy.to.meter == countStreamed) StreamProxy.to.meter = null;
    super.onClose();
  }
}
