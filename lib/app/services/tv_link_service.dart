import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
// The player's own (counted) screen lock: WakelockPlus alone would be switched off by the paused player.
// ignore: implementation_imports
import 'package:media_kit_video/src/utils/wakelock.dart';

import '../core/utils/host_os.dart';
import '../core/utils/lan_http.dart';
import '../core/utils/subtitles.dart';
import '../data/models/video_item.dart';
import '../modules/tv_link/tv_formats.dart';
import '../modules/tv_link/tv_remote.dart';
import '../modules/tv_link/tv_server.dart';
import '../modules/video_player/controllers/video_playback_controller.dart';
import '../modules/youtube/controllers/youtube_controller.dart';
import 'stream_proxy.dart';
import 'video_session_service.dart';
import 'watch_together_service.dart';
import 'ytdlp_service.dart';

enum TvLinkPhase { off, starting, waiting, connected, failed }

/// Why TV Link can't play this video, in words for the person.
class TvLinkFailure implements Exception {
  const TvLinkFailure(this.message);
  final String message;

  @override
  String toString() => message;
}

/// TV Link (see tv_server.dart): the video open in the player plays on a TV's or laptop's web browser on the
/// same Wi-Fi; the phone pauses and becomes the remote. Ending it carries on on the phone at the TV's position.
class TvLinkService extends GetxService {
  static TvLinkService get to =>
      Get.isRegistered<TvLinkService>() ? Get.find() : Get.put(TvLinkService(), permanent: true);

  final phase = TvLinkPhase.off.obs;

  /// This phone's addresses on the Wi-Fi or hotspot (the first one is shown big).
  final addresses = <String>[].obs;
  final port = 0.obs;

  /// Why it couldn't start ([TvLinkPhase.failed]).
  final error = RxnString();

  /// Why the TV may not play this file (MKV, HEVC…), if it may not.
  final note = RxnString();

  /// What the TV gets, e.g. "YouTube 360p (the one version TV browsers can play)".
  final detail = RxnString();

  /// Bumped whenever the TV reports: the remote redraws.
  final tick = 0.obs;

  TvRemote? remote;
  TvLinkServer? _server;

  /// Tests: the server's port (0 = any free one) instead of [TvLinkServer.ports].
  @visibleForTesting
  static int? debugPort;

  @visibleForTesting
  TvLinkServer? get debugServer => _server;

  /// Tests: what pausing the phone's own player does (there is no player in tests).
  @visibleForTesting
  Future<void> Function()? pausePhone;

  /// Tests: what keeping the screen on does.
  @visibleForTesting
  void Function(bool on)? keepAwake;

  /// Tests: what the video ending on the TV does (there is no player in tests).
  @visibleForTesting
  Future<void> Function()? videoEnded;

  final _wakelock = Wakelock();

  Worker? _videoChanged;
  Worker? _phonePlaying;
  String? _loadedKey;
  int _starts = 0;

  VideoSessionService get _session => VideoSessionService.to;

  bool get active => phase.value != TvLinkPhase.off;

  /// The address the TV's browser opens.
  String? get address => addresses.isEmpty ? null : 'http://${addresses.first}:${port.value}';

  @override
  void onInit() {
    super.onInit();
    _session.onSessionEnd.add(() => unawaited(stop(resume: false)));
  }

  /// Whether the video open now can go to a TV: YouTube, or a file on this device (not the private folder).
  bool get canPlay {
    final c = _session.current;
    if (c == null || _session.private) return false;
    return c.youtubeId != null || _fileOf(c) != null;
  }

  static String? _fileOf(VideoItem c) {
    if (c.isStream) return null;
    final path = c.path ?? (c.uri.startsWith('/') ? c.uri : null);
    return path != null && File(path).existsSync() ? path : null;
  }

  Future<void> start() async {
    if (active) return;
    final run = ++_starts;
    error.value = null;
    note.value = null;
    detail.value = null;
    phase.value = TvLinkPhase.starting;
    if (Get.isRegistered<WatchTogetherService>() && WatchTogetherService.to.role.value != TogetherRole.none) {
      // The room's video follows its host; a TV can't, and this phone paused for the TV would hold everyone.
      return _fail('Leave Watch together first: a TV plays this phone\'s video, not the room\'s.');
    }
    final server = TvLinkServer();
    try {
      await server.start(port: debugPort);
    } catch (e) {
      return _fail("Couldn't start TV Link: $e");
    }
    if (run != _starts) return server.stop();
    _server = server;
    port.value = server.port!;
    final own = await LanHttp.ownAddresses();
    if (run != _starts) return; // stopped meanwhile, the server with it
    addresses.assignAll(own);
    server.phonePosition = () => _session.hasPlayer ? _session.player.state.position : Duration.zero;
    server.screens.addListener(_screensChanged);
    server.status.addListener(() {
      tick.value++;
      _statusChanged();
    });
    remote = TvRemote(server);
    try {
      await _load();
    } on TvLinkFailure catch (e) {
      if (run == _starts) await _fail(e.message);
      return;
    } catch (e) {
      // Anything else (a link that isn't one, a file that can't be read) ends it too, with words for the person,
      // instead of "Getting ready…" for ever with the server left open.
      if (run == _starts) await _fail("Couldn't get this video ready for the TV: $e");
      return;
    }
    if (run != _starts) return;
    phase.value = TvLinkPhase.waiting;
    _videoChanged = everAll([_session.items, _session.index], (_) => unawaited(_reload()));
    _phonePlaying = ever<bool>(_session.playing, _phonePlayingChanged);
    // A TV may have opened the page while the video was made ready, and the person may have picked another video.
    _screensChanged();
    if (_session.current?.resumeKey != _loadedKey) unawaited(_reload());
    debugPrint('[TV] serving on ${addresses.join(', ')}:${port.value}');
  }

  Future<void> _fail(String why) async {
    debugPrint('[TV] $why');
    error.value = why;
    phase.value = TvLinkPhase.failed;
    await _close();
  }

  /// Another video opened in the player: the TV plays that one.
  Future<void> _reload() async {
    final c = _session.current;
    if (!active || phase.value == TvLinkPhase.failed || c == null || c.resumeKey == _loadedKey) return;
    // The player opens it and plays: the TV plays it, so the phone stays quiet (once; the person may press play).
    // (Not a private video: that one stays on the phone.)
    if (phase.value == TvLinkPhase.connected && !_session.private) {
      _quietPhoneUntil = DateTime.now().add(const Duration(seconds: 20));
    }
    try {
      await _load(at: Duration.zero);
    } on TvLinkFailure catch (e) {
      _quietPhoneUntil = null; // the TV keeps the last video; this one plays on the phone
      error.value = e.message;
    } catch (e) {
      _quietPhoneUntil = null;
      debugPrint('[TV] loading ${c.title}: $e');
      error.value = "Couldn't get this video ready for the TV: $e";
    }
  }

  DateTime? _quietPhoneUntil;

  void _phonePlayingChanged(bool playing) {
    final until = _quietPhoneUntil;
    if (!playing || until == null || phase.value != TvLinkPhase.connected) return;
    _quietPhoneUntil = null;
    if (DateTime.now().isBefore(until)) _pausePhone();
  }

  // Each load is numbered: one that took longer than a later one (a YouTube lookup, then a file) is dropped.
  int _loads = 0;

  Future<void> _load({Duration? at}) async {
    final run = ++_loads;
    final item = _session.current;
    final server = _server;
    if (item == null || server == null) throw const TvLinkFailure('Nothing is playing.');
    if (_session.private) throw const TvLinkFailure("Videos in the private folder don't play on a TV.");
    final chapters = Get.isRegistered<VideoPlaybackController>()
        ? Get.find<VideoPlaybackController>().chapters.toList()
        : const <({Duration start, String title, String? thumb})>[];
    final player = _session.hasPlayer ? _session.player : null;
    final subtitlesShown = player != null && player.state.track.subtitle.id != 'no';
    final TvMedia media;
    final id = item.youtubeId;
    if (id != null) {
      media = await _youtube(item, id, chapters);
    } else {
      final path = _fileOf(item);
      if (path == null) {
        throw const TvLinkFailure('Only downloaded videos and YouTube videos can play on a TV.');
      }
      bool real(String id) => id != 'auto' && id != 'no';
      final video = player?.state.tracks.video.where((t) => real(t.id)).firstOrNull;
      final audio = player?.state.tracks.audio.where((t) => real(t.id)).firstOrNull;
      media = TvMedia.file(
        path,
        title: item.title,
        chapters: chapters,
        duration: player?.state.duration,
        note: TvFormats.note(extension: path.split('.').last, videoCodec: video?.codec, audioCodec: audio?.codec),
        subtitles: await _sidecars(path),
      );
      detail.value = null;
    }
    // Stopped, or another video was picked meanwhile: that one is (or will be) loaded instead.
    if (_server != server || run != _loads || _session.current?.resumeKey != item.resumeKey) return;
    note.value = media.note;
    error.value = null;
    _loadedKey = item.resumeKey;
    server.load(media, at: at ?? player?.state.position ?? Duration.zero, subtitles: subtitlesShown);
  }

  /// YouTube on a TV: its one file with picture and sound together (TV browsers can't join YouTube's separate
  /// HD video and audio files), fetched by this phone through the stream proxy and passed on to the TV.
  Future<TvMedia> _youtube(VideoItem item, String id, List<({Duration start, String title, String? thumb})> chapters) async {
    String? url;
    var headers = const <String, String>{};
    var partial = false;
    int? height;
    final muxed = item.audioUri == null && item.uri.isNotEmpty ? item : item.fallback;
    if (muxed != null && muxed.audioUri == null && muxed.uri.isNotEmpty) {
      url = muxed.uri;
      headers = muxed.httpHeaders;
      partial = muxed.partial;
      height = muxed.height > 0 ? muxed.height : null;
    } else if (HostOs.hasYtDlp && Get.isRegistered<YtDlpService>()) {
      detail.value = 'Looking up a version your TV can play…';
      try {
        final info = await YtDlpService.to.info('https://www.youtube.com/watch?v=$id');
        final f = TvFormats.youtube(info);
        if (f != null) {
          url = f.url;
          headers = f.httpHeaders;
          height = f.height;
        }
      } catch (e) {
        debugPrint('[TV] yt-dlp lookup for $id: $e');
      }
    }
    if (url == null) {
      throw const TvLinkFailure("This YouTube video has no version a TV's browser can play: YouTube only gives "
          'it as separate picture and sound. Download it (MP4), then play the download on the TV.');
    }
    final local = Get.isRegistered<StreamProxy>()
        ? StreamProxy.to.wrap(url, headers: headers, videoId: id, partial: partial)
        : url;
    detail.value = 'YouTube${height == null ? '' : ' ${height}p'}: the one version TV browsers can play. '
        'Download it for HD on the TV.';
    return TvMedia.relay(
      Uri.parse(local),
      title: item.title,
      // The proxy adds YouTube's headers itself; a link it can't take is fetched directly, with them.
      headers: local == url ? headers : const {},
      chapters: chapters,
      duration: item.duration,
      subtitles: await _youtubeCaptions(id),
    );
  }

  /// The video's own SRT/VTT files beside it, as WebVTT, the phone's language first.
  Future<List<TvSubtitle>> _sidecars(String path) async {
    final out = <TvSubtitle>[];
    for (final s in Subtitles.sidecarsOf(path)) {
      final ext = s.split('.').last.toLowerCase();
      if (ext != 'srt' && ext != 'vtt') continue;
      try {
        final parts = s.split(RegExp(r'[/\\]')).last.split('.');
        final lang = parts.length >= 3 ? parts[parts.length - 2] : 'und';
        out.add(TvSubtitle(label: _label(lang), lang: lang, vtt: Subtitles.toWebVtt(await File(s).readAsString())));
      } catch (e) {
        debugPrint('[TV] subtitles ${s.split('/').last}: $e');
      }
    }
    return _phoneLanguageFirst(out);
  }

  /// YouTube's captions in the phone's language (and English), when the player can get them quickly.
  Future<List<TvSubtitle>> _youtubeCaptions(String id) async {
    if (!Get.isRegistered<YoutubeController>()) return const [];
    final yt = Get.find<YoutubeController>();
    final out = <TvSubtitle>[];
    try {
      final tracks = await yt.captionTracks(id).timeout(const Duration(seconds: 6));
      for (final t in tracks.take(2)) {
        final path = await yt.captionFile(id, t).timeout(const Duration(seconds: 6));
        if (path == null) continue;
        out.add(TvSubtitle(
          label: Subtitles.titleOf(t),
          lang: t.language.code,
          vtt: Subtitles.toWebVtt(await File(path).readAsString()),
        ));
      }
    } catch (e) {
      debugPrint('[TV] YouTube captions for $id: $e');
    }
    return _phoneLanguageFirst(out);
  }

  static List<TvSubtitle> _phoneLanguageFirst(List<TvSubtitle> subs) {
    final lang = PlatformDispatcher.instance.locale.languageCode.toLowerCase();
    return [
      ...subs.where((s) => s.lang.toLowerCase().startsWith(lang)),
      ...subs.where((s) => !s.lang.toLowerCase().startsWith(lang)),
    ];
  }

  static String _label(String lang) => lang == 'und' ? 'Subtitles' : lang.toUpperCase();

  bool _phoneWasPaused = false;

  /// The first TV came: it plays, the phone pauses. All TVs gone: back to waiting (the phone stays paused).
  void _screensChanged() {
    final n = _server?.screens.value ?? 0;
    if (n > 0 && phase.value == TvLinkPhase.waiting) {
      phase.value = TvLinkPhase.connected;
      if (!_phoneWasPaused) _phoneWasPaused = _pausePhone();
    } else if (n == 0 && phase.value == TvLinkPhase.connected) {
      phase.value = TvLinkPhase.waiting;
    }
    _awake(phase.value == TvLinkPhase.connected);
  }

  /// While a TV plays from this phone its screen stays on: the phone's own player is paused (it lets the
  /// screen go off), and a locked phone stops serving the video (Android freezes an app nobody sees).
  void _awake(bool on) {
    final keep = keepAwake;
    if (keep != null) return keep(on);
    try {
      on ? _wakelock.enable() : _wakelock.disable();
    } catch (e) {
      debugPrint('[TV] screen lock: $e');
    }
  }

  String? _endedKey;

  /// The video ended on the TV: the next one, as when it ends on the phone (the TV then gets that one).
  void _statusChanged() {
    final s = _server?.status.value;
    final key = _loadedKey;
    if (s == null || !s.ended || key == null || _endedKey == key || phase.value != TvLinkPhase.connected) return;
    _endedKey = key;
    final next = videoEnded ??
        (Get.isRegistered<VideoPlaybackController>() ? Get.find<VideoPlaybackController>().endedOnTv : null);
    if (next != null) unawaited(next().catchError((Object e) => debugPrint('[TV] next video: $e')));
  }

  /// Pauses the phone's own player; false when there is none.
  bool _pausePhone() {
    final pause = pausePhone ?? (_session.hasPlayer ? _session.player.pause : null);
    if (pause == null) return false;
    unawaited(pause());
    return true;
  }

  /// Ends TV Link. With [resume], the phone carries on where the TV was (when a TV played it).
  Future<void> stop({bool resume = true}) async {
    if (!active) return;
    _starts++;
    final server = _server;
    final played = _phoneWasPaused;
    final at = server?.status.value == null ? null : server!.position;
    final key = _loadedKey;
    await _close();
    phase.value = TvLinkPhase.off;
    if (!resume || !played || !_session.hasPlayer || _session.current?.resumeKey != key) return;
    if (at != null) await _session.player.seek(at);
    await _session.player.play();
  }

  Future<void> _close() async {
    final server = _server;
    _server = null;
    remote = null;
    _videoChanged?.dispose();
    _videoChanged = null;
    _phonePlaying?.dispose();
    _phonePlaying = null;
    _quietPhoneUntil = null;
    _loadedKey = null;
    _endedKey = null;
    _phoneWasPaused = false;
    _awake(false);
    if (phase.value != TvLinkPhase.failed) phase.value = TvLinkPhase.off;
    await server?.stop();
  }

  /// Closes a failed attempt's message.
  void dismiss() {
    if (phase.value == TvLinkPhase.failed) phase.value = TvLinkPhase.off;
  }
}
