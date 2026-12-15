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

/// What a room is for: watching a video together, or Jora Speaker (phones playing one song as one sound system).
/// The finder lists each kind on its own screen, and a guest of one kind is turned away by a room of the other.
/// Rooms from before kinds existed say nothing and are [watch] rooms.
enum RoomKind {
  watch,
  speaker;

  static RoomKind parse(Object? name) => values.firstWhere((k) => k.name == name, orElse: () => watch);
}

/// The clock rooms keep time with (ms since epoch): the wall clock read once, then moved on by a monotonic
/// stopwatch, so a phone setting its clock (network time) mid-room doesn't make everyone jump.
abstract class RoomClock {
  static final int _base = DateTime.now().millisecondsSinceEpoch;
  static final Stopwatch _watch = Stopwatch()..start();

  static int now() => _base + _watch.elapsedMilliseconds;
}

/// The host's clock minus this phone's, from pings. Each ping's answer is taken to have left the host halfway
/// through its round trip, so the quickest recent round trip (least time waiting on the Wi-Fi) is the truest;
/// only the last [window] pings count, so the two clocks drifting apart over an hour is followed.
class ClockSync {
  ClockSync({this.window = 20});

  final int window;
  final _samples = <({int roundTrip, int offset})>[];

  void add({required int sent, required int hostTime, required int received}) {
    if (received < sent) return;
    _samples.add((roundTrip: received - sent, offset: SyncRules.clockOffset(sent: sent, hostTime: hostTime, received: received)));
    if (_samples.length > window) _samples.removeAt(0);
  }

  ({int roundTrip, int offset})? get _best {
    ({int roundTrip, int offset})? best;
    for (final s in _samples) {
      if (best == null || s.roundTrip <= best.roundTrip) best = s;
    }
    return best;
  }

  /// Host clock minus this phone's clock (0 until a ping came back).
  int get offset => _best?.offset ?? 0;

  /// The quickest recent round trip, in ms (null before any).
  int? get roundTrip => _best?.roundTrip;

  int get count => _samples.length;
}

/// A guest in a room, as the host knows it: [id] is the host's own number for its link.
@immutable
class RoomMember {
  const RoomMember(this.id, this.name);

  final int id;
  final String name;

  @override
  bool operator ==(Object other) => other is RoomMember && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);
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
  RoomHost(this.name, {this.kind = RoomKind.watch});

  /// The host phone's name, shown to guests.
  final String name;
  final RoomKind kind;

  HttpServer? _server;
  // Every link, named once its hello arrives: closing the server doesn't close WebSockets it handed over.
  final _sockets = <WebSocket>{};
  final _guests = <WebSocket, RoomMember>{};
  var _nextId = 1;
  // A guest's own random token -> its number, so a friend back from a Wi-Fi blip is the same member.
  final _ids = <String, int>{};
  final _commands = StreamController<({bool? playing, Duration? position})>.broadcast();
  final _messages = StreamController<({int from, Map message})>.broadcast();
  final guestNames = ValueNotifier<List<String>>(const []);

  /// Who is in the room, in the order they joined.
  final members = ValueNotifier<List<RoomMember>>(const []);
  WatchMedia? _media;
  String? _file;
  PlayState? _state;

  int? get port => _server?.port;

  /// A guest asked to play, pause or seek: the host's player does it (and [sendState] tells everyone).
  Stream<({bool? playing, Duration? position})> get commands => _commands.stream;

  /// Messages of the room's own kind from a guest (a type this class doesn't handle itself), with who sent it.
  Stream<({int from, Map message})> get messages => _messages.stream;

  static int _now() => RoomClock.now();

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

  /// A message of the room's own kind to every guest, or only to the guest numbered [to].
  void send(Map<String, Object?> message, {int? to}) {
    if (to == null) return _broadcast(message);
    final text = jsonEncode(message);
    for (final e in _guests.entries.toList()) {
      if (e.value.id == to) _send(e.key, text);
    }
  }

  Future<void> stop() async {
    // Every link, also one whose hello is still on its way: a friend told nothing would try to get back in.
    final end = jsonEncode({'t': 'end'});
    for (final g in _sockets.toList()) {
      _send(g, end);
    }
    for (final g in _sockets.toList()) {
      await g.close().catchError((_) {});
    }
    _sockets.clear();
    _guests.clear();
    guestNames.value = const [];
    members.value = const [];
    await _server?.close(force: true);
    _server = null;
    await _commands.close();
    await _messages.close();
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
        req.response.write(jsonEncode(
            {'app': 'toomu', 'kind': kind.name, 'name': name, 'title': _media?.title, 'guests': _guests.length}));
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
            // A guest looking for the other kind of room (older apps don't say: they watch).
            if (RoomKind.parse(m['kind']) != kind) {
              _send(ws, jsonEncode({'t': 'end'}));
              unawaited(ws.close().catchError((_) {}));
              return;
            }
            final guest = (m['name'] as String?)?.trim().isNotEmpty == true ? m['name'] as String : 'A friend';
            final token = m['id'] is String ? m['id'] as String : null;
            final id = _guests[ws]?.id ?? (token == null ? _nextId++ : _ids.putIfAbsent(token, () => _nextId++));
            // Back from a blip before the host noticed the old link was dead: the old link goes.
            for (final old in _guests.entries.where((e) => e.key != ws && e.value.id == id).toList()) {
              _guests.remove(old.key);
              unawaited(old.key.close().catchError((_) {}));
            }
            _guests[ws] = RoomMember(id, guest);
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
          default:
            final from = _guests[ws];
            if (from != null && !_messages.isClosed) _messages.add((from: from.id, message: m));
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
    members.value = List.unmodifiable(_guests.values);
    guestNames.value = List.unmodifiable(_guests.values.map((g) => g.name));
    _broadcast({'t': 'guests', 'names': guestNames.value});
  }

  /// Cuts every friend's link without ending the room, as a Wi-Fi blip would.
  @visibleForTesting
  Future<void> dropLinks() async {
    for (final g in _sockets.toList()) {
      await g.close().catchError((_) {});
    }
  }

  /// The host phone gone without a word (the app killed, the phone off the Wi-Fi): no `end` is sent.
  @visibleForTesting
  Future<void> vanish() async {
    await _server?.close(force: true);
    _server = null;
    await dropLinks();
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
      'mp3' => ContentType('audio', 'mpeg'),
      'm4a' || 'aac' => ContentType('audio', 'mp4'),
      'flac' => ContentType('audio', 'flac'),
      'ogg' || 'oga' || 'opus' => ContentType('audio', 'ogg'),
      'wav' => ContentType('audio', 'wav'),
      _ => ContentType.binary,
    };
  }
}

/// Why a guest's room ended.
enum RoomEnd {
  /// The host ended it (or turned this phone away).
  host,

  /// The link to the host was lost and couldn't be made again.
  lost,

  /// This phone left.
  left,
}

/// What a friend is told when its room ended without it leaving: the host ended it, or the link was lost.
String roomEndedText(RoomEnd? why, String? hostName) => why == RoomEnd.lost
    ? "Lost the connection to ${hostName ?? 'your friend'}'s room."
    : '${hostName ?? 'Your friend'} ended the room.';

/// A guest's side: the link to the host's room. A link that drops (a Wi-Fi blip, the phone switching access
/// points) is made again for a short while ([reconnectDelays]); the room ends only when that fails.
class RoomGuest {
  RoomGuest._(this.address, this.port, this._ws, this._name, this._kind);

  final String address;
  final int port;
  WebSocket _ws;
  final String _name;
  final RoomKind _kind;

  /// This phone's own token for the room, so the host knows it again after a blip.
  final String _token = List.generate(16, (_) => Random.secure().nextInt(16).toRadixString(16)).join();
  bool _left = false;

  /// After a lost link, the waits before each try to get back in (about 15 s in all).
  @visibleForTesting
  static List<Duration> reconnectDelays = const [
    Duration(milliseconds: 500),
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 3),
    Duration(seconds: 4),
    Duration(seconds: 4),
  ];

  /// The link dropped and is being made again.
  final reconnecting = ValueNotifier<bool>(false);

  /// Why the room ended (null while in it).
  RoomEnd? endReason;

  final hostName = ValueNotifier<String?>(null);
  final guestNames = ValueNotifier<List<String>>(const []);
  final _media = StreamController<WatchMedia>.broadcast();
  final _states = StreamController<PlayState>.broadcast();
  final _messages = StreamController<Map>.broadcast();
  final _ended = Completer<void>();
  final _clockReady = Completer<void>();

  /// The host's clock, worked out from pings.
  final clock = ClockSync();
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

  /// Completes when the host ends the room, this phone leaves, or the link is lost for good ([endReason]).
  Future<void> get ended => _ended.future;

  /// Messages of the room's own kind from the host (types this class doesn't handle itself).
  Stream<Map> get messages => _messages.stream;

  /// Completes once a few pings came back, so [hostNow] can be trusted.
  Future<void> get clockReady => _clockReady.future;

  /// The host's clock now (this phone's clock corrected by the best recent ping's offset).
  int hostNow() => RoomClock.now() + clock.offset;

  /// Where the host's video is now.
  Duration? get hostPosition => state?.positionAt(hostNow());

  /// The link a guest's player opens for [m] (files stream from the host).
  String fileUrl(WatchMedia m) => 'http://$address:$port${m.path}';

  /// Joins the room at [address]:[port] as [name]. A few quick pings first find the host's clock, then one
  /// every [pingEvery] follows it.
  static Future<RoomGuest> join(
    String address,
    int port, {
    required String name,
    RoomKind kind = RoomKind.watch,
    Duration pingEvery = const Duration(seconds: 3),
  }) async {
    final ws = await _connect(address, port, const Duration(seconds: 5));
    final guest = RoomGuest._(address, port, ws, name, kind);
    guest._hello();
    guest._pings = Timer.periodic(pingEvery, (_) => guest._ping());
    return guest;
  }

  static Future<WebSocket> _connect(String address, int port, Duration timeout) =>
      WebSocket.connect('ws://$address:$port${WatchTogether.syncPath}').timeout(timeout);

  /// Says who this phone is on a new link, then a few quick pings to (re)find the host's clock.
  void _hello() {
    _listen(_ws);
    _sendHost({'t': 'hello', 'name': _name, 'id': _token, if (_kind != RoomKind.watch) 'kind': _kind.name});
    for (var i = 0; i < 6; i++) {
      Timer(Duration(milliseconds: 60 * i), _ping);
    }
  }

  /// The link dropped without the host ending the room: tries to get back in, and ends the room only when that
  /// fails. Meanwhile the player plays on with what it knows; the host's welcome brings it up to date.
  Future<void> _reconnect() async {
    if (_left || _ended.isCompleted || reconnecting.value) return;
    reconnecting.value = true;
    debugPrint('[Together] link to $address:$port lost, reconnecting');
    try {
      for (final wait in reconnectDelays) {
        await Future<void>.delayed(wait);
        if (_left || _ended.isCompleted) return;
        try {
          final ws = await _connect(address, port, const Duration(seconds: 3));
          if (_left || _ended.isCompleted) {
            unawaited(ws.close().catchError((_) {}));
            return;
          }
          _ws = ws;
          _hello();
          debugPrint('[Together] back in the room at $address:$port');
          return;
        } catch (_) {}
      }
      _end(RoomEnd.lost);
    } finally {
      reconnecting.value = false;
    }
  }

  void _ping() {
    if (!_ended.isCompleted) _sendHost({'t': 'ping', 'c': RoomClock.now()});
  }

  /// A message of the room's own kind to the host.
  void send(Map<String, Object?> message) => _sendHost(message);

  void _sendHost(Map<String, Object?> m) {
    try {
      if (_ws.closeCode == null) _ws.add(jsonEncode(m));
    } catch (_) {}
  }

  void _listen(WebSocket ws) {
    ws.pingInterval = const Duration(seconds: 5);
    void dropped() {
      if (identical(ws, _ws)) unawaited(_reconnect());
    }

    ws.listen(
      (data) {
        if (!identical(ws, _ws)) return;
        final m = _decode(data);
        if (m == null) return;
        switch (m['t']) {
          case 'welcome':
            hostName.value = m['host'] as String?;
          case 'pong':
            final sent = (m['c'] as num?)?.toInt(), host = (m['h'] as num?)?.toInt();
            if (sent == null || host == null) return;
            clock.add(sent: sent, hostTime: host, received: RoomClock.now());
            if (clock.count >= 3 && !_clockReady.isCompleted) _clockReady.complete();
          case 'load':
            final w = WatchMedia.fromJson(m['media']);
            // The same thing again (the host's welcome after a blip): nothing to reopen.
            if (w != null && w != media) {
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
            _end(RoomEnd.host);
          default:
            if (!_messages.isClosed) _messages.add(m);
        }
      },
      onDone: dropped,
      onError: (Object _) => dropped(),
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
    _left = true;
    _end(RoomEnd.left);
    await _ws.close().catchError((_) {});
  }

  void _end(RoomEnd why) {
    _pings?.cancel();
    if (_ended.isCompleted) return;
    endReason = why;
    _ended.complete();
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
  const FoundRoom({required this.address, required this.port, required this.name, this.title, this.kind = RoomKind.watch});

  final String address;
  final int port;
  final String name;
  final String? title;
  final RoomKind kind;
}

/// Finds rooms on the same network: asks every address of this phone's local networks (and the hotspot's) on
/// the room ports. No multicast, so no extra permission; a /24 network is 254 quick questions.
abstract class RoomFinder {
  /// Rooms of [kind] (every room when null).
  static Future<List<FoundRoom>> scan({List<String>? hosts, List<int> ports = WatchTogether.ports, RoomKind? kind}) async {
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
          final k = RoomKind.parse(m['kind']);
          if (kind != null && k != kind) return;
          found.add(FoundRoom(
              address: host, port: port, name: m['name'] as String? ?? host, title: m['title'] as String?, kind: k));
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
