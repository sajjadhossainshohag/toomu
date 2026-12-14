import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

/// Watch together, nearby: one phone hosts a room on the Wi-Fi (or its own hotspot), friends' phones join it and
/// play the same video in step. No server: the host runs a small HTTP server ([RoomHost]); guests find it on the
/// network ([RoomFinder]) and keep a WebSocket to it ([RoomGuest]).
///
/// The host's player is the truth. It sends what plays ([WatchMedia]) and where ([PlayState]); a guest's own
/// play, pause and seek go to the host as requests, which the host plays and sends back to everyone.
abstract class WatchTogether {
  static const ports = [47800, 47801];
  static const roomPath = '/toomu/room';
  static const syncPath = '/toomu/sync';
  static const mediaPath = '/toomu/media/';
}

/// What the room watches: a YouTube video (each phone streams it from YouTube) or a file on the host, which
/// guests stream from it.
@immutable
class WatchMedia {
  const WatchMedia.youtube(String this.id, this.title) : kind = 'youtube', path = null;
  const WatchMedia.file(String this.path, this.title) : kind = 'file', id = null;

  const WatchMedia._(this.kind, this.id, this.path, this.title);

  final String kind;
  final String? id;

  /// Files: where on the host guests stream it from (`/toomu/media/<token>`).
  final String? path;
  final String title;

  bool get isYoutube => kind == 'youtube';

  Map<String, Object?> toJson() => {'kind': kind, 'id': id, 'path': path, 'title': title};

  static WatchMedia? fromJson(Object? j) {
    if (j is! Map) return null;
    final kind = j['kind'], title = j['title'] as String? ?? '';
    if (kind == 'youtube' && j['id'] is String) return WatchMedia._(kind as String, j['id'] as String, null, title);
    if (kind == 'file' && j['path'] is String) return WatchMedia._(kind as String, null, j['path'] as String, title);
    return null;
  }

  @override
  bool operator ==(Object other) => other is WatchMedia && other.kind == kind && other.id == id && other.path == path;

  @override
  int get hashCode => Object.hash(kind, id, path);
}

/// Where the host's video is: [position] at host time [at] (ms since epoch), moving on at [rate] when playing.
@immutable
class PlayState {
  const PlayState({required this.playing, required this.position, required this.at, this.rate = 1});

  final bool playing;
  final Duration position;
  final int at;
  final double rate;

  /// Where the video is at host time [hostNow].
  Duration positionAt(int hostNow) =>
      playing ? position + Duration(milliseconds: ((hostNow - at) * rate).round()) : position;

  Map<String, Object?> toJson() => {'playing': playing, 'pos': position.inMilliseconds, 'at': at, 'rate': rate};

  static PlayState? fromJson(Map j) {
    final pos = j['pos'], at = j['at'];
    if (pos is! num || at is! num) return null;
    return PlayState(
      playing: j['playing'] == true,
      position: Duration(milliseconds: pos.toInt()),
      at: at.toInt(),
      rate: (j['rate'] as num?)?.toDouble() ?? 1,
    );
  }
}

/// The small rules that keep phones together without fighting each other.
abstract class SyncRules {
  /// A guest this far from the host jumps to it. Closer than that, a seek (and YouTube's rebuffering after it)
  /// would be worse than the difference.
  static const maxDrift = Duration(milliseconds: 1500);

  /// Where a guest at [local] should jump to be with the host at [expected]; null when close enough.
  static Duration? correction(Duration local, Duration expected) =>
      (local - expected).abs() > maxDrift ? expected : null;

  /// Whether a position report is a jump (someone sought) rather than playing on: more than 2 s away from
  /// where the video would be after [elapsed] at [rate].
  static bool isJump({
    required Duration before,
    required Duration after,
    required Duration elapsed,
    required bool playing,
    double rate = 1,
  }) {
    final predicted = playing ? before + elapsed * rate : before;
    return (after - predicted).abs() > const Duration(seconds: 2);
  }

  /// The host's clock minus this phone's, from one ping: sent at [sent], answered with the host's [hostTime],
  /// back at [received] (all ms since epoch). The answer is taken to have left halfway through the round trip.
  static int clockOffset({required int sent, required int hostTime, required int received}) =>
      hostTime - (sent + received) ~/ 2;
}

/// The host's side: the room's server. Serves `GET /toomu/room` (who and what, for [RoomFinder]), the sync
/// WebSocket, and the host's file for guests to stream (with ranges, so they can seek).
class RoomHost {
  RoomHost(this.name);

  /// The host phone's name, shown to guests.
  final String name;

  HttpServer? _server;
  // Every link, named once its hello arrives: closing the server doesn't close WebSockets it handed over.
  final _sockets = <WebSocket>{};
  final _guests = <WebSocket, String>{};
  final _commands = StreamController<({bool? playing, Duration? position})>.broadcast();
  final guestNames = ValueNotifier<List<String>>(const []);
  WatchMedia? _media;
  String? _file;
  PlayState? _state;

  int? get port => _server?.port;

  /// A guest asked to play, pause or seek: the host's player does it (and [sendState] tells everyone).
  Stream<({bool? playing, Duration? position})> get commands => _commands.stream;

  static int _now() => DateTime.now().millisecondsSinceEpoch;

  /// Starts on the first free port of [WatchTogether.ports] (or [port], for tests).
  Future<int> start({int? port}) async {
    Object? last;
    for (final p in port == null ? WatchTogether.ports : [port]) {
      try {
        final server = _server = await HttpServer.bind(InternetAddress.anyIPv4, p);
        server.listen(_handle, onError: (Object e) => debugPrint('[Together] server: $e'));
        return server.port;
      } on SocketException catch (e) {
        last = e;
      }
    }
    throw last ?? StateError('no port');
  }

  /// What the room watches now. For files, [filePath] is the host's file; guests get a random link to it.
  void load(WatchMedia media, {String? filePath}) {
    if (filePath != null) {
      _file = filePath;
      final token = List.generate(16, (_) => Random.secure().nextInt(16).toRadixString(16)).join();
      media = WatchMedia.file('${WatchTogether.mediaPath}$token', media.title);
    } else {
      _file = null;
    }
    _media = media;
    _state = null;
    _broadcast({'t': 'load', 'media': media.toJson()});
  }

  void sendState(PlayState state) {
    _state = state;
    _broadcast({'t': 'state', ...state.toJson()});
  }

  Future<void> stop() async {
    _broadcast({'t': 'end'});
    for (final g in _sockets.toList()) {
      await g.close().catchError((_) {});
    }
    _sockets.clear();
    _guests.clear();
    guestNames.value = const [];
    await _server?.close(force: true);
    _server = null;
    await _commands.close();
  }

  void _broadcast(Map<String, Object?> message) {
    final text = jsonEncode(message);
    for (final g in _guests.keys.toList()) {
      _send(g, text);
    }
  }

  /// A link may be closing (a friend leaving, the room ending): that is no error.
  static void _send(WebSocket ws, String text) {
    try {
      if (ws.closeCode == null) ws.add(text);
    } catch (_) {}
  }

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    try {
      if (path == WatchTogether.roomPath) {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'app': 'toomu', 'name': name, 'title': _media?.title, 'guests': _guests.length}));
        await req.response.close();
      } else if (path == WatchTogether.syncPath && WebSocketTransformer.isUpgradeRequest(req)) {
        _join(await WebSocketTransformer.upgrade(req));
      } else if (path.startsWith(WatchTogether.mediaPath) && _media?.path == path && _file != null) {
        await serveFile(req, File(_file!));
      } else {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      }
    } catch (e) {
      debugPrint('[Together] $path: $e');
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  void _join(WebSocket ws) {
    _sockets.add(ws);
    ws.pingInterval = const Duration(seconds: 5);
    ws.listen(
      (data) {
        final m = _decode(data);
        if (m == null) return;
        switch (m['t']) {
          case 'hello':
            _guests[ws] = (m['name'] as String?)?.trim().isNotEmpty == true ? m['name'] as String : 'A friend';
            _names();
            _send(ws, jsonEncode({'t': 'welcome', 'host': name}));
            if (_media != null) _send(ws, jsonEncode({'t': 'load', 'media': _media!.toJson()}));
            if (_state != null) _send(ws, jsonEncode({'t': 'state', ..._state!.toJson()}));
          case 'ping':
            _send(ws, jsonEncode({'t': 'pong', 'c': m['c'], 'h': _now()}));
          case 'cmd':
            final pos = m['pos'];
            if (!_commands.isClosed) {
              _commands.add((
                playing: m['playing'] is bool ? m['playing'] as bool : null,
                position: pos is num ? Duration(milliseconds: pos.toInt()) : null,
              ));
            }
        }
      },
      onDone: () {
        _sockets.remove(ws);
        _guests.remove(ws);
        _names();
      },
      onError: (Object _) {},
      cancelOnError: true,
    );
  }

  void _names() {
    guestNames.value = List.unmodifiable(_guests.values);
    _broadcast({'t': 'guests', 'names': guestNames.value});
  }

  /// [file] with HTTP ranges: guests' players read it piece by piece and seek in it.
  @visibleForTesting
  static Future<void> serveFile(HttpRequest req, File file) async {
    final res = req.response;
    final length = await file.length();
    res.headers
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..contentType = _contentType(file.path);
    var start = 0, end = length - 1;
    final range = RegExp(r'bytes=(\d*)-(\d*)').firstMatch(req.headers.value(HttpHeaders.rangeHeader) ?? '');
    if (range != null) {
      final a = int.tryParse(range[1]!), b = int.tryParse(range[2]!);
      if (a == null && b != null) {
        start = max(0, length - b);
      } else {
        start = a ?? 0;
        if (b != null) end = min(b, length - 1);
      }
      if (start >= length || start > end) {
        res
          ..statusCode = HttpStatus.requestedRangeNotSatisfiable
          ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$length');
        await res.close();
        return;
      }
      res
        ..statusCode = HttpStatus.partialContent
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$length');
    }
    res.contentLength = end - start + 1;
    if (req.method == 'HEAD') {
      await res.close();
      return;
    }
    await res.addStream(file.openRead(start, end + 1));
    await res.close();
  }

  static ContentType _contentType(String path) {
    final ext = path.split('.').last.toLowerCase();
    return switch (ext) {
      'mp4' || 'm4v' => ContentType('video', 'mp4'),
      'mkv' => ContentType('video', 'x-matroska'),
      'webm' => ContentType('video', 'webm'),
      'mov' => ContentType('video', 'quicktime'),
      'avi' => ContentType('video', 'x-msvideo'),
      _ => ContentType.binary,
    };
  }
}

/// A guest's side: the link to the host's room.
class RoomGuest {
  RoomGuest._(this.address, this.port, this._ws);

  final String address;
  final int port;
  final WebSocket _ws;

  final hostName = ValueNotifier<String?>(null);
  final guestNames = ValueNotifier<List<String>>(const []);
  final _media = StreamController<WatchMedia>.broadcast();
  final _states = StreamController<PlayState>.broadcast();
  final _ended = Completer<void>();
  int _offset = 0, _bestRoundTrip = 1 << 30;
  Timer? _pings;
  WatchMedia? media;
  PlayState? state;

  /// What the room watches: the current one first (if known), then each new one.
  Stream<WatchMedia> get loads => _withCurrent(media, _media.stream);

  /// Where the host is: the latest first (if any), then each update.
  Stream<PlayState> get states => _withCurrent(state, _states.stream);

  static Stream<T> _withCurrent<T>(T? current, Stream<T> later) async* {
    if (current != null) yield current;
    yield* later;
  }

  /// Completes when the host ends the room or the link is lost.
  Future<void> get ended => _ended.future;

  /// The host's clock now (this phone's clock corrected by the best ping's offset).
  int hostNow() => DateTime.now().millisecondsSinceEpoch + _offset;

  /// Where the host's video is now.
  Duration? get hostPosition => state?.positionAt(hostNow());

  /// The link a guest's player opens for [m] (files stream from the host).
  String fileUrl(WatchMedia m) => 'http://$address:$port${m.path}';

  static Future<RoomGuest> join(String address, int port, {required String name}) async {
    final ws = await WebSocket.connect('ws://$address:$port${WatchTogether.syncPath}')
        .timeout(const Duration(seconds: 5));
    final guest = RoomGuest._(address, port, ws);
    guest._listen();
    guest._sendHost({'t': 'hello', 'name': name});
    guest._ping();
    guest._pings = Timer.periodic(const Duration(seconds: 3), (_) => guest._ping());
    return guest;
  }

  void _ping() => _sendHost({'t': 'ping', 'c': DateTime.now().millisecondsSinceEpoch});

  void _sendHost(Map<String, Object?> m) {
    try {
      if (_ws.closeCode == null) _ws.add(jsonEncode(m));
    } catch (_) {}
  }

  void _listen() {
    _ws.pingInterval = const Duration(seconds: 5);
    _ws.listen(
      (data) {
        final m = _decode(data);
        if (m == null) return;
        switch (m['t']) {
          case 'welcome':
            hostName.value = m['host'] as String?;
          case 'pong':
            final sent = (m['c'] as num?)?.toInt(), host = (m['h'] as num?)?.toInt();
            if (sent == null || host == null) return;
            final now = DateTime.now().millisecondsSinceEpoch;
            // The quickest round trip gives the truest offset (least waiting on the network).
            if (now - sent <= _bestRoundTrip) {
              _bestRoundTrip = now - sent;
              _offset = SyncRules.clockOffset(sent: sent, hostTime: host, received: now);
            }
          case 'load':
            final w = WatchMedia.fromJson(m['media']);
            if (w != null) {
              media = w;
              state = null;
              _media.add(w);
            }
          case 'state':
            final s = PlayState.fromJson(m);
            if (s != null) _states.add(state = s);
          case 'guests':
            guestNames.value = List.unmodifiable((m['names'] as List? ?? const []).whereType<String>());
          case 'end':
            _end();
        }
      },
      onDone: _end,
      onError: (Object _) => _end(),
      cancelOnError: true,
    );
  }

  /// Asks the host to play or pause and/or jump to [position].
  void request({bool? playing, Duration? position}) => _sendHost({
        't': 'cmd',
        'playing': ?playing,
        'pos': ?position?.inMilliseconds,
      });

  Future<void> leave() async {
    await _ws.close().catchError((_) {});
    _end();
  }

  void _end() {
    _pings?.cancel();
    if (!_ended.isCompleted) _ended.complete();
  }
}

Map? _decode(Object? data) {
  if (data is! String) return null;
  try {
    final m = jsonDecode(data);
    return m is Map ? m : null;
  } catch (_) {
    return null;
  }
}

/// A room found on the network.
@immutable
class FoundRoom {
  const FoundRoom({required this.address, required this.port, required this.name, this.title});

  final String address;
  final int port;
  final String name;
  final String? title;
}

/// Finds rooms on the same network: asks every address of this phone's local networks (and the hotspot's) on
/// the room ports. No multicast, so no extra permission; a /24 network is 254 quick questions.
abstract class RoomFinder {
  static Future<List<FoundRoom>> scan({List<String>? hosts, List<int> ports = WatchTogether.ports}) async {
    final candidates = hosts ?? await localNeighbours();
    final client = HttpClient()..connectionTimeout = const Duration(milliseconds: 800);
    final found = <FoundRoom>[];
    Future<void> ask(String host, int port) async {
      try {
        final req = await client.getUrl(Uri.parse('http://$host:$port${WatchTogether.roomPath}'));
        final res = await req.close().timeout(const Duration(seconds: 2));
        final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 2));
        final m = jsonDecode(body);
        if (m is Map && m['app'] == 'toomu') {
          found.add(FoundRoom(address: host, port: port, name: m['name'] as String? ?? host, title: m['title'] as String?));
        }
      } catch (_) {}
    }

    final jobs = [for (final h in candidates) for (final p in ports) (h, p)];
    // A batch at a time: hundreds of sockets at once is more than some phones allow.
    for (var i = 0; i < jobs.length; i += 128) {
      await Future.wait([for (final (h, p) in jobs.skip(i).take(128)) ask(h, p)]);
    }
    client.close(force: true);
    return found;
  }

  /// This phone's own addresses on local networks (Wi-Fi, hotspot), for the host to show.
  static Future<List<String>> ownAddresses() async {
    final out = <String>[];
    try {
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        for (final a in i.addresses) {
          if (isLocal(a.address)) out.add(a.address);
        }
      }
    } catch (_) {}
    return out;
  }

  /// Every other address of the /24 networks this phone is on.
  static Future<List<String>> localNeighbours() async => [
        for (final own in await ownAddresses()) ...neighbours(own),
      ];

  @visibleForTesting
  static List<String> neighbours(String own) {
    final parts = own.split('.');
    if (parts.length != 4) return const [];
    final net = parts.take(3).join('.');
    return [for (var i = 1; i < 255; i++) if ('$net.$i' != own) '$net.$i'];
  }

  /// Private (home, office, hotspot) addresses: 10.x, 172.16-31.x, 192.168.x.
  static bool isLocal(String a) {
    final p = a.split('.').map(int.tryParse).toList();
    if (p.length != 4 || p.contains(null)) return false;
    return p[0] == 10 || (p[0] == 172 && p[1]! >= 16 && p[1]! <= 31) || (p[0] == 192 && p[1] == 168);
  }
}
