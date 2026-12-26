import 'dart:async';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../../core/utils/feed_preview_rules.dart';
import '../../../core/utils/host_os.dart';
import '../../../core/utils/mpv_players.dart';
import '../../../services/data_saver_service.dart';
import '../../../services/stream_proxy.dart';
import '../../../services/video_session_service.dart';
import '../../home/controllers/home_controller.dart';
import '../../home/home_tabs.dart';
import 'youtube_controller.dart';

/// What plays a preview: muted, one at a time.
abstract class PreviewPlayer {
  /// Opens [url] and plays it silently; completes once it is opening (not when the picture shows).
  Future<void> play(String url);
  Future<void> stop();

  /// True once the opened video shows a picture (the preview then fades in over the thumbnail).
  Stream<bool> get showing;

  /// The picture, for the card.
  Widget view();
}

/// The YouTube feed's preview, like YouTube's: when scrolling stops, the top video fully in view plays muted over
/// its thumbnail, on Wi-Fi only (FeedPreviewRules); scrolling, leaving the tab, opening a video or the app going
/// to the background stops it.
class FeedPreviewController extends GetxController with WidgetsBindingObserver {
  FeedPreviewController({PreviewPlayer? player, Future<String?> Function(String videoId)? link, bool Function()? allowed})
    : _playerOverride = player,
      _linkOverride = link,
      _allowedOverride = allowed;

  static FeedPreviewController? get maybe =>
      Get.isRegistered<FeedPreviewController>() ? Get.find<FeedPreviewController>() : null;

  final PreviewPlayer? _playerOverride;
  final Future<String?> Function(String videoId)? _linkOverride;
  final bool Function()? _allowedOverride;

  late final PreviewPlayer player = _playerOverride ?? MpvPreviewPlayer();

  /// The video whose preview is on screen (its picture is up), else null.
  final showing = RxnString();

  /// The video being opened or playing.
  String? playingId;

  /// Off while the feed isn't what the person looks at (another tab, the search, a video open).
  final _visible = true.obs;

  final _cards = <String, BuildContext>{};
  Timer? _settle;
  StreamSubscription<bool>? _showingSub;
  int _generation = 0;
  bool _resumed = true;

  final _workers = <Worker>[];
  Rect? _lastViewport;

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void onReady() {
    super.onReady();
    // Only while the feed is what the person looks at: the YouTube tab, no search over it, no video open.
    void check() => visible = _feedInFront;
    if (Get.isRegistered<YoutubeController>()) {
      final yt = Get.find<YoutubeController>();
      _workers.addAll([ever(yt.searchOpen, (_) => check()), ever(yt.searching, (_) => check())]);
    }
    if (Get.isRegistered<HomeController>()) _workers.add(ever(Get.find<HomeController>().tabIndex, (_) => check()));
    if (Get.isRegistered<VideoSessionService>()) _workers.add(ever(VideoSessionService.to.sessionOpen, (_) => check()));
    check();
  }

  bool get _feedInFront {
    if (Get.isRegistered<YoutubeController>()) {
      final yt = Get.find<YoutubeController>();
      if (yt.searchOpen.value || yt.searching.value) return false;
    }
    if (Get.isRegistered<HomeController>()) {
      final i = Get.find<HomeController>().tabIndex.value;
      if (i < 0 || i >= HomeTabs.all.length || HomeTabs.all[i].id != HomeTabs.youtube) return false;
    }
    if (Get.isRegistered<VideoSessionService>() && VideoSessionService.to.sessionOpen.value) return false;
    return true;
  }

  @override
  void onClose() {
    for (final w in _workers) {
      w.dispose();
    }
    WidgetsBinding.instance.removeObserver(this);
    _settle?.cancel();
    unawaited(_showingSub?.cancel());
    unawaited(stop());
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    if (!_resumed) {
      unawaited(stop());
    } else if (_lastViewport case final Rect v) {
      scrollStopped(v);
    }
  }

  /// A card's picture is on screen ([context] spans the picture) or left it.
  void attach(String videoId, BuildContext context) => _cards[videoId] = context;
  void detach(String videoId, BuildContext context) {
    if (_cards[videoId] == context) _cards.remove(videoId);
  }

  /// The feed is (not) what the person looks at.
  set visible(bool v) {
    if (_visible.value == v) return;
    _visible.value = v;
    if (!v) {
      _settle?.cancel();
      unawaited(stop());
    } else if (_lastViewport case final Rect last) {
      scrollStopped(last); // back on the feed: the card in view plays again
    }
  }

  bool get visible => _visible.value;

  void scrollStarted() {
    _settle?.cancel();
    unawaited(stop());
  }

  /// The feed stopped moving (or was shown): after [FeedPreviewRules.settle] still, the top card in [viewport]
  /// plays.
  void scrollStopped(Rect viewport) {
    _lastViewport = viewport;
    _settle?.cancel();
    _settle = Timer(FeedPreviewRules.settle, () => unawaited(_startIn(viewport)));
  }

  bool get _allowed {
    final override = _allowedOverride;
    if (override != null) return override();
    if (!_resumed || !_visible.value) return false;
    // A video open or minimized: its decoder is busy, and two pictures would move at once.
    if (Get.isRegistered<VideoSessionService>() && VideoSessionService.to.sessionOpen.value) return false;
    if (!Get.isRegistered<DataSaverService>()) return HostOs.isWindows;
    final d = DataSaverService.to;
    return FeedPreviewRules.allowed(network: d.network.value, metered: d.metered.value, windows: HostOs.isWindows);
  }

  Future<void> _startIn(Rect viewport) async {
    if (!_allowed) return;
    final id = FeedPreviewRules.pick([
      for (final e in _cards.entries)
        if (_rectOf(e.value) case final Rect r) (e.key, r),
    ], viewport);
    if (id == null || id == playingId) return;
    await _play(id);
  }

  Rect? _rectOf(BuildContext c) {
    if (!c.mounted) return null;
    final box = c.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  Future<void> _play(String id) async {
    await stop();
    final gen = ++_generation;
    playingId = id;
    final url = await (_linkOverride ?? _link)(id);
    if (gen != _generation || url == null || !_allowed) {
      if (gen == _generation) playingId = null;
      if (url == null) debugPrint('[Preview] $id: no small stream (quick lookup found none)');
      return;
    }
    debugPrint('[Preview] $id playing');
    _showingSub ??= player.showing.listen((on) => showing.value = on ? playingId : null);
    await player.play(url);
  }

  /// Stops the preview (the thumbnail shows again).
  Future<void> stop() async {
    _generation++;
    showing.value = null;
    if (playingId == null) return;
    playingId = null;
    await player.stop();
  }

  /// The quick lookup's small picture, through the stream proxy (YouTube's links want its slicing).
  Future<String?> _link(String id) async {
    try {
      final provider = Get.isRegistered<YoutubeController>() ? Get.find<YoutubeController>().provider : null;
      if (provider == null) return null;
      final links = await provider.fastLinks(id, skipWhileFailing: true);
      final f = links == null ? null : FeedPreviewRules.format(links.info.formats);
      if (f == null) return null;
      return Get.isRegistered<StreamProxy>()
          ? StreamProxy.to.wrap(f.url!, headers: f.httpHeaders, videoId: id, partial: !links!.full)
          : f.url;
    } catch (e) {
      debugPrint('[Preview] $id: $e');
      return null;
    }
  }
}

/// The preview on its own mpv: no sound, no audio track, small cache. Never disposed (media_kit destroys mpv on
/// the UI thread, which froze the app), only stopped.
class MpvPreviewPlayer implements PreviewPlayer {
  Player? _player;
  VideoController? _video;
  final _showing = StreamController<bool>.broadcast();

  Player _ensure() {
    final existing = _player;
    if (existing != null) return existing;
    MediaKit.ensureInitialized();
    final p = Player(
      configuration: const PlayerConfiguration(title: 'Toomu preview', logLevel: MPVLogLevel.error, bufferSize: 4 << 20),
    );
    unawaited(MpvPlayers.instance?.track(p));
    _video = VideoController(
      p,
      configuration: Platform.isAndroid
          ? VideoControllerConfiguration(hwdec: VideoSessionService.androidHwdecNow)
          : const VideoControllerConfiguration(),
    );
    final mpv = p.platform;
    if (mpv is NativePlayer) {
      unawaited(mpv.setProperty('aid', 'no')); // muted for good: no audio output opened, no audio focus taken
      unawaited(mpv.setProperty('cache-secs', '20'));
    }
    unawaited(p.setVolume(0));
    unawaited(p.setPlaylistMode(PlaylistMode.single)); // loops like YouTube's
    p.stream.width.listen((w) => _showing.add((w ?? 0) > 0));
    return _player = p;
  }

  @override
  Stream<bool> get showing => _showing.stream;

  @override
  Future<void> play(String url) async {
    final p = _ensure();
    await p.open(Media(url));
  }

  @override
  Future<void> stop() async {
    _showing.add(false);
    await _player?.stop();
  }

  @override
  Widget view() {
    final v = _video;
    if (v == null) return const SizedBox.shrink();
    return Video(controller: v, controls: NoVideoControls, fit: BoxFit.cover, fill: Colors.transparent);
  }
}
