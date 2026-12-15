import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/utils/chapters.dart';
import '../../core/utils/lan_http.dart';
import 'tv_page.dart';

/// TV Link: the video open in Toomu plays on a smart TV or laptop on the same Wi-Fi, in its own web browser,
/// with no Chromecast. This phone serves a page for the TV's browser (`http://<phone>:<port>/`, [TvPage]), the
/// video and its subtitles; the page keeps a link back (WebSocket, or asking every second when the browser
/// has none) and the phone becomes the remote ([TvRemote] in tv_remote.dart).
///
/// Only the video open now is served, under a random link that changes with each video, and only a page this
/// server handed out (it carries [pageToken]) may report to it or take commands.
class TvLinkServer {
  TvLinkServer({String? pageToken}) : pageToken = pageToken ?? LanHttp.token();

  static const ports = [47810, 47811, 47812];
  static const socketPath = '/toomu/tv';
  static const pollPath = '/toomu/tv/poll';
  static const mediaPath = '/toomu/media/';

  /// A TV asking every second ([pollPath]) that stops asking this long is gone (tests make it short).
  @visibleForTesting
  static Duration pollTimeout = const Duration(seconds: 8);

  /// The secret of the page this server hands out: a page from an earlier TV Link (or from anywhere else)
  /// doesn't have it.
  final String pageToken;

  HttpServer? _server;
  HttpClient? _relayClient;
  Timer? _sweep;
  final _sockets = <WebSocket>{};
  final _screens = <_Screen>{};
  final _polls = <String, _PollScreen>{};

  TvMedia? _media;
  String? _mediaToken;

  // What the TV should do: play or not, from where (as of when it was asked).
  bool _playing = true;
  Duration _from = Duration.zero;
  DateTime _fromAt = DateTime.now();
  bool _subtitlesOn = true;

  /// TVs (browser pages) connected now.
  final screens = ValueNotifier<int>(0);

  /// What the TV last said about its video (position, playing, volume…); null before it said anything.
  final status = ValueNotifier<TvStatus?>(null);

  /// Where the phone's own player is: the first TV starts there (the phone plays on until a TV comes).
  Duration Function()? phonePosition;

  int? get port => _server?.port;
  TvMedia? get media => _media;

  /// Where the TV fetches the current video (`/toomu/media/<random>/video.mp4`).
  String? get mediaUrlPath => _mediaToken == null ? null : '$mediaPath$_mediaToken/video.${_media!.extension}';

  /// Starts on the first free port of [ports] (or [port], for tests).
  Future<int> start({int? port}) async {
    final server = _server = await LanHttp.bind(ports, _handle, port: port, tag: 'TV');
    _sweep = Timer.periodic(pollTimeout ~/ 4, (_) => _dropQuietPolls());
    return server.port;
  }

  /// Plays [m] on the TV from [at] (playing, unless [play] is false), its subtitles shown when [subtitles].
  /// The earlier video's links stop working.
  void load(TvMedia m, {Duration at = Duration.zero, bool play = true, bool subtitles = true}) {
    _media = m;
    _subtitlesOn = subtitles;
    _mediaToken = LanHttp.token();
    _playing = play;
    _from = at;
    _fromAt = DateTime.now();
    status.value = null;
    _broadcast(_loadMessage());
  }

  // Each command shows on the remote at once (as if the TV had said so); the TV's next report corrects it.
  void play() {
    _wanted(playing: true);
    _expect((s) => s.copyWith(playing: true, ended: false));
    _broadcast({'t': 'play'});
  }

  void pause() {
    _wanted(playing: false);
    _expect((s) => s.copyWith(playing: false));
    _broadcast({'t': 'pause'});
  }

  void seek(Duration to) {
    _wanted(position: to);
    _expect((s) => s.copyWith(position: to, ended: false));
    _broadcast({'t': 'seek', 'pos': to.inMilliseconds});
  }

  void setSubtitles(bool on) {
    _subtitlesOn = on;
    _expect((s) => s.copyWith(subtitles: on));
    _broadcast({'t': 'subs', 'on': on});
  }

  /// The TV page's own volume (0–1); the TV's volume buttons still work as always.
  void setVolume(double volume) {
    final v = volume.clamp(0.0, 1.0);
    _expect((s) => s.copyWith(volume: v, muted: v == 0 ? s.muted : false));
    _broadcast({'t': 'volume', 'v': v});
  }

  void setMuted(bool muted) {
    _expect((s) => s.copyWith(muted: muted));
    _broadcast({'t': 'mute', 'on': muted});
  }

  void _expect(TvStatus Function(TvStatus s) change) {
    final s = status.value;
    if (s != null) status.value = change(s.copyWith(position: s.positionNow(), at: DateTime.now()));
  }

  /// The TV plays (or was last asked to).
  bool get playing => status.value?.playing ?? _playing;

  /// Subtitles show on the TV (or were last asked to).
  bool get subtitlesOn => _subtitlesOn;

  /// Where the TV is now: its last report moved on by the time since, else where it was asked to be.
  Duration get position {
    final s = status.value;
    if (s != null) return s.positionNow();
    return _playing ? _from + DateTime.now().difference(_fromAt) : _from;
  }

  void _wanted({bool? playing, Duration? position}) {
    final from = position ?? this.position;
    _playing = playing ?? _playing;
    _from = from;
    _fromAt = DateTime.now();
  }

  Map<String, Object?> _loadMessage() {
    final m = _media!;
    final base = '$mediaPath$_mediaToken';
    return {
      't': 'load',
      'media': {
        'src': '$base/video.${m.extension}',
        'title': m.title,
        'note': m.note,
        'dur': m.duration?.inMilliseconds,
        'subs': [
          for (final (i, s) in m.subtitles.indexed) {'src': '$base/sub$i.vtt', 'label': s.label, 'lang': s.lang},
        ],
        'chapters': [
          for (final c in m.chapters) {'s': c.start.inMilliseconds, 'title': c.title},
        ],
      },
      'at': position.inMilliseconds,
      'play': _playing,
      'subsOn': _subtitlesOn,
      'n': _command,
    };
  }

  /// Tells the TVs TV Link ended and closes everything.
  Future<void> stop() async {
    _broadcast({'t': 'end'});
    _sweep?.cancel();
    // A TV asking every second hears "end" on its next ask: give it that second.
    if (_polls.isNotEmpty) await Future<void>.delayed(const Duration(milliseconds: 1200));
    for (final ws in _sockets.toList()) {
      await ws.close().catchError((_) {});
    }
    _sockets.clear();
    _screens.clear();
    _polls.clear();
    screens.value = 0;
    await _server?.close(force: true);
    _server = null;
    _relayClient?.close(force: true);
    _relayClient = null;
    _media = null;
    _mediaToken = null;
  }

  // Commands are numbered; a TV's report says the last one it had. A report written before the TV had the
  // newest command (one on its way when the phone sent it) would undo it on the remote for a moment.
  int _command = 0;
  DateTime _commandAt = DateTime(0);

  void _broadcast(Map<String, Object?> message) {
    if (message['t'] != 'welcome' && message['t'] != 'end') {
      message['n'] = ++_command;
      _commandAt = DateTime.now();
    }
    for (final s in _screens.toList()) {
      s.send(message);
    }
  }

  void _count() => screens.value = _screens.length;

  // ------------------------------------------------------------- serving

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    try {
      // Only this network, and only by address: a web page on the internet can't reach in.
      if (!LanHttp.fromLan(req) || !LanHttp.hostIsAddress(req)) return await LanHttp.notFound(req, HttpStatus.forbidden);
      if ((path == '/' || path == '/index.html') && req.method != 'POST') {
        req.response.headers
          ..contentType = ContentType.html
          ..set(HttpHeaders.cacheControlHeader, 'no-store');
        req.response.write(TvPage.html(pageToken));
        await req.response.close();
      } else if (path == '/favicon.ico') {
        req.response.statusCode = HttpStatus.noContent;
        await req.response.close();
      } else if (path == socketPath && WebSocketTransformer.isUpgradeRequest(req)) {
        if (!_sameOrigin(req)) return await LanHttp.notFound(req, HttpStatus.forbidden);
        _connect(await WebSocketTransformer.upgrade(req));
      } else if (path == pollPath && req.method == 'POST') {
        await _poll(req);
      } else if (path.startsWith(mediaPath)) {
        await _serveMedia(req, path.substring(mediaPath.length).split('/'));
      } else {
        await LanHttp.notFound(req);
      }
    } catch (e) {
      // A TV seeking hangs up mid-file all the time: no error.
      if (e is! SocketException && e is! HttpException) debugPrint('[TV] $path: $e');
      try {
        // Before anything was sent (the stream proxy didn't answer): an error, not an empty "200 OK" video.
        req.response.statusCode = HttpStatus.badGateway;
      } catch (_) {}
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  /// A browser's WebSocket says which page opened it: it must be this server's own page.
  static bool _sameOrigin(HttpRequest req) {
    final origin = req.headers.value('origin');
    if (origin == null || origin == 'null') return origin == null; // not a browser (or a sandboxed page)
    return Uri.tryParse(origin)?.authority == req.headers.value(HttpHeaders.hostHeader);
  }

  Future<void> _serveMedia(HttpRequest req, List<String> parts) async {
    final m = _media;
    if (m == null || parts.length != 2 || parts[0] != _mediaToken) return LanHttp.notFound(req);
    final name = parts[1];
    if (name == 'video.${m.extension}') {
      if (m.file != null) return LanHttp.serveFile(req, File(m.file!));
      final client = _relayClient ??= HttpClient()
        ..connectionTimeout = const Duration(seconds: 10)
        ..autoUncompress = false;
      return LanHttp.relay(req, m.upstream!, headers: m.headers, client: client);
    }
    final sub = RegExp(r'^sub(\d+)\.vtt$').firstMatch(name);
    final i = sub == null ? null : int.parse(sub[1]!);
    if (i == null || i >= m.subtitles.length) return LanHttp.notFound(req);
    req.response.headers
      ..contentType = LanHttp.contentType('x.vtt')
      ..set(HttpHeaders.cacheControlHeader, 'no-store');
    req.response.write(m.subtitles[i].vtt);
    await req.response.close();
  }

  void _connect(WebSocket ws) {
    _sockets.add(ws);
    ws.pingInterval = const Duration(seconds: 5);
    _SocketScreen? screen;
    ws.listen(
      (data) {
        final m = LanHttp.decode(data);
        if (m == null) return;
        if (screen == null) {
          // The first word must be the page's hello with this server's secret; anything else ends the link.
          if (m['t'] != 'hello' || m['k'] != pageToken) {
            LanHttp.send(ws, jsonEncode({'t': 'denied'}));
            unawaited(ws.close(4001, 'denied').catchError((_) {}));
            return;
          }
          screen = _SocketScreen(ws);
          _joined(screen!);
          return;
        }
        try {
          _fromScreen(m);
        } catch (e) {
          debugPrint('[TV] report: $e'); // a page's odd message is no error of the app's
        }
      },
      onDone: () {
        _sockets.remove(ws);
        if (screen != null && _screens.remove(screen)) _count();
      },
      onError: (Object _) {},
      cancelOnError: true,
    );
  }

  void _joined(_Screen screen) {
    final phone = phonePosition;
    if (_screens.isEmpty && status.value == null && phone != null) {
      _from = phone();
      _fromAt = DateTime.now();
    }
    _screens.add(screen);
    _count();
    screen.send({'t': 'welcome'});
    if (_media != null) screen.send(_loadMessage());
  }

  /// A TV's browser that can't keep a WebSocket asks every second: it brings what it has to say and takes
  /// what the phone queued for it.
  Future<void> _poll(HttpRequest req) async {
    final bytes = <int>[];
    await for (final chunk in req.timeout(const Duration(seconds: 5))) {
      bytes.addAll(chunk);
      if (bytes.length > 64 << 10) break; // no page says that much
    }
    final m = bytes.length > 64 << 10 ? null : LanHttp.decode(utf8.decode(bytes, allowMalformed: true));
    final id = m?['id'];
    req.response.headers
      ..contentType = ContentType.json
      ..set(HttpHeaders.cacheControlHeader, 'no-store');
    if (m == null || m['k'] != pageToken || id is! String || id.isEmpty || id.length > 64) {
      req.response.statusCode = HttpStatus.forbidden;
      req.response.write(jsonEncode({
        'msgs': [
          {'t': 'denied'},
        ],
      }));
      return req.response.close();
    }
    var screen = _polls[id];
    for (final msg in (m['msgs'] as List? ?? const []).whereType<Map>()) {
      if (msg['t'] == 'hello') {
        if (screen == null) {
          screen = _polls[id] = _PollScreen();
          _joined(screen);
        } else if (_media != null) {
          screen.send(_loadMessage()); // its first answer got lost: the video again
        }
      } else if (screen != null) {
        _fromScreen(msg);
      }
    }
    screen?.lastAsk = DateTime.now();
    req.response.write(jsonEncode({'msgs': screen?.take() ?? const [], 'joined': screen != null}));
    await req.response.close();
  }

  void _dropQuietPolls() {
    final now = DateTime.now();
    final gone = [
      for (final e in _polls.entries)
        if (now.difference(e.value.lastAsk) > pollTimeout) e.key,
    ];
    if (gone.isEmpty) return;
    for (final id in gone) {
      _screens.remove(_polls.remove(id));
    }
    _count();
  }

  /// What a TV says: where its video is (also after its own remote paused or sought), or that it can't play it.
  void _fromScreen(Map m) {
    switch (m['t']) {
      case 'status':
        final s = TvStatus.fromJson(m);
        if (s == null) return;
        final seen = m['n'];
        if (seen is num && seen < _command && DateTime.now().difference(_commandAt) < const Duration(seconds: 3)) return;
        status.value = s;
        if (_media?.subtitles.isNotEmpty ?? false) _subtitlesOn = s.subtitles;
        if (!s.ended) {
          _playing = s.playing;
          _from = s.position;
          _fromAt = s.at;
        }
      case 'error':
        final before = status.value, msg = m['msg'];
        status.value = (before ?? TvStatus(position: position, at: DateTime.now())).withError(
          msg is String && msg.trim().isNotEmpty ? msg : "The TV's browser can't play this video.",
        );
    }
  }
}

/// What the TV plays: a file on this phone, or a stream the phone fetches for it ([upstream], e.g. YouTube
/// through the stream proxy), with its subtitles and chapters.
@immutable
class TvMedia {
  const TvMedia.file(
    String this.file, {
    required this.title,
    this.subtitles = const [],
    this.chapters = const [],
    this.note,
    this.duration,
  })  : upstream = null,
        headers = const {},
        _extension = null;

  const TvMedia.relay(
    Uri this.upstream, {
    required this.title,
    this.headers = const {},
    String extension = 'mp4',
    this.subtitles = const [],
    this.chapters = const [],
    this.note,
    this.duration,
  })  : file = null,
        _extension = extension;

  final String title;
  final String? file;
  final Uri? upstream;
  final Map<String, String> headers;
  final String? _extension;
  final List<TvSubtitle> subtitles;
  final List<Chapter> chapters;

  /// Why the TV may not play it (shown on the phone and the TV), if it may not.
  final String? note;
  final Duration? duration;

  /// The file's extension, kept in the link: some TV browsers go by it.
  String get extension {
    if (_extension != null) return _extension;
    final name = file!.split(RegExp(r'[/\\]')).last;
    final dot = name.lastIndexOf('.');
    final ext = dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
    return RegExp(r'^[a-z0-9]{1,5}$').hasMatch(ext) ? ext : 'bin';
  }

  TvMedia withSubtitles(List<TvSubtitle> subs) => file != null
      ? TvMedia.file(file!, title: title, subtitles: subs, chapters: chapters, note: note, duration: duration)
      : TvMedia.relay(upstream!,
          title: title, headers: headers, extension: extension, subtitles: subs, chapters: chapters, note: note, duration: duration);
}

/// One subtitle track for the TV, already WebVTT.
@immutable
class TvSubtitle {
  const TvSubtitle({required this.label, required this.lang, required this.vtt});

  final String label;
  final String lang;
  final String vtt;
}

/// What a TV said about its video, received at [at].
@immutable
class TvStatus {
  const TvStatus({
    required this.position,
    required this.at,
    this.duration = Duration.zero,
    this.playing = false,
    this.buffering = false,
    this.ended = false,
    this.volume = 1,
    this.muted = false,
    this.subtitles = false,
    this.needsPress = false,
    this.error,
  });

  final Duration position;
  final DateTime at;
  final Duration duration;
  final bool playing;
  final bool buffering;
  final bool ended;
  final double volume;
  final bool muted;

  /// Subtitles are showing on the TV.
  final bool subtitles;

  /// The TV's browser couldn't play the video (why, in words).
  final String? error;

  /// The TV's browser waits for a press on its page (OK on the remote, a click) before it plays sound.
  final bool needsPress;

  /// Where the TV is now: playing moves it on from [position] since [at].
  Duration positionNow([DateTime? now]) {
    if (!playing || buffering || ended) return position;
    final p = position + (now ?? DateTime.now()).difference(at);
    return duration > Duration.zero && p > duration ? duration : p;
  }

  TvStatus copyWith({
    Duration? position,
    DateTime? at,
    bool? playing,
    bool? ended,
    bool? subtitles,
    double? volume,
    bool? muted,
  }) =>
      TvStatus(
        position: position ?? this.position,
        at: at ?? this.at,
        duration: duration,
        playing: playing ?? this.playing,
        buffering: buffering,
        ended: ended ?? this.ended,
        volume: volume ?? this.volume,
        muted: muted ?? this.muted,
        subtitles: subtitles ?? this.subtitles,
        needsPress: needsPress,
        error: error,
      );

  TvStatus withError(String why) => TvStatus(
        position: position,
        at: at,
        duration: duration,
        volume: volume,
        muted: muted,
        subtitles: subtitles,
        error: why,
      );

  static TvStatus? fromJson(Map m, [DateTime? at]) {
    final pos = m['pos'];
    if (pos is! num || !pos.isFinite) return null; // JSON's 1e400 is infinity
    final dur = m['dur'], vol = m['vol'];
    return TvStatus(
      position: Duration(milliseconds: pos.toInt()),
      at: at ?? DateTime.now(),
      duration: dur is num && dur.isFinite ? Duration(milliseconds: dur.toInt()) : Duration.zero,
      playing: m['playing'] == true,
      buffering: m['buffering'] == true,
      ended: m['ended'] == true,
      volume: vol is num ? vol.toDouble().clamp(0.0, 1.0) : 1,
      muted: m['muted'] == true,
      subtitles: m['subs'] == true,
      needsPress: m['press'] == true,
    );
  }
}

abstract class _Screen {
  void send(Map<String, Object?> message);
}

class _SocketScreen implements _Screen {
  _SocketScreen(this.ws);

  final WebSocket ws;

  @override
  void send(Map<String, Object?> message) => LanHttp.send(ws, jsonEncode(message));
}

class _PollScreen implements _Screen {
  final _queue = <Map<String, Object?>>[];
  DateTime lastAsk = DateTime.now();

  @override
  void send(Map<String, Object?> message) {
    // A newer load makes older messages moot; a TV that stopped asking doesn't pile them up.
    if (message['t'] == 'load') _queue.removeWhere((m) => m['t'] != 'welcome');
    if (_queue.length < 100) _queue.add(message);
  }

  List<Map<String, Object?>> take() {
    final out = List.of(_queue);
    _queue.clear();
    return out;
  }
}
