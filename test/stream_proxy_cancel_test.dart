import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/services/stream_proxy.dart';

/// A YouTube stand-in that trickles each piece out slowly (a mobile line) and counts what it sent, so a test
/// sees whether the proxy keeps downloading after the player hung up.
class SlowYoutube {
  SlowYoutube(this.length);

  final int length;
  late HttpServer server;
  int sent = 0;
  int open = 0;
  int requests = 0;

  /// Holds the response headers back (a slow server) while set.
  Completer<void>? holdHeaders;

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      requests++;
      final m = RegExp(r'^(\d+)-(\d+)$').firstMatch(req.uri.queryParameters['range'] ?? '')!;
      final from = int.parse(m[1]!), to = int.parse(m[2]!);
      open++;
      try {
        final hold = holdHeaders;
        if (hold != null) await hold.future;
        req.response.contentLength = to - from + 1;
        final socket = await req.response.detachSocket();
        // Like a real server, sees the proxy close the connection even while its own writes wait.
        var closed = false;
        socket.listen((_) {}, onDone: () => closed = true, onError: (Object _) => closed = true);
        var pos = from;
        while (pos <= to && !closed) {
          final n = (to - pos + 1).clamp(0, 16 << 10);
          socket.add(List.filled(n, 7));
          await Future.any([socket.flush(), Future<void>.delayed(const Duration(milliseconds: 50))]);
          if (closed) break;
          sent += n;
          pos += n;
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        closed ? socket.destroy() : await socket.close();
      } catch (_) {
        // The proxy hung up.
      } finally {
        open--;
      }
    });
  }

  String get url => 'http://127.0.0.1:${server.port}/videoplayback?itag=137&clen=$length';
}

void main() {
  late SlowYoutube yt;
  late StreamProxy proxy;

  setUp(() async {
    StreamProxy.stallLimit = const Duration(seconds: 2);
    StreamProxy.retryStep = const Duration(milliseconds: 20);
    yt = SlowYoutube(64 << 20);
    await yt.start();
    proxy = StreamProxy(isMediaFile: (u) => u.path == '/videoplayback', fullLookup: (_) => throw UnimplementedError());
    await proxy.init();
  });

  tearDown(() async {
    proxy.onClose();
    await yt.server.close(force: true);
    StreamProxy.firstPiece = 1 << 20;
    StreamProxy.maxPiece = 8 << 20;
    StreamProxy.flushEvery = 256 << 10;
  });

  // What may still be on its way when the player hangs up: a chunk or two in the sockets, never a flush's worth.
  const waste = 96 << 10;

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 600));

  test('a player that seeks away stops the YouTube download it no longer needs', () async {
    final local = proxy.wrap(yt.url, videoId: 'abc');
    final client = HttpClient();
    final res = await (await client.getUrl(Uri.parse(local))).close();
    var got = 0;
    final enough = Completer<void>();
    final sub = res.listen((d) {
      got += d.length;
      if (got > 200 << 10 && !enough.isCompleted) enough.complete();
    }, onError: (_) {});
    await enough.future;
    // The player drops the connection (a seek, the next video, closing the player).
    final atHangUp = yt.sent;
    await sub.cancel();
    client.close(force: true);
    await settle();
    final after = yt.sent;
    await settle();
    expect(yt.sent - after, 0, reason: 'no unwatched bytes keep coming from YouTube');
    expect(yt.open, 0, reason: 'the request to YouTube was cancelled');
    expect(after - atHangUp, lessThan(waste), reason: 'stopped at once, not after the next flush');
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('a player that hangs up while its buffer is full stops the YouTube download', () async {
    final local = proxy.wrap(yt.url, videoId: 'abc');
    final client = HttpClient();
    final res = await (await client.getUrl(Uri.parse(local))).close();
    var got = 0;
    final full = Completer<void>();
    late StreamSubscription<List<int>> sub;
    sub = res.listen((d) {
      got += d.length;
      if (got > 300 << 10 && !full.isCompleted) {
        sub.pause(); // the read-ahead buffer is full
        full.complete();
      }
    }, onError: (_) {});
    await full.future;
    await settle();
    final atHangUp = yt.sent;
    await sub.cancel();
    client.close(force: true);
    await settle();
    final after = yt.sent;
    await settle();
    expect(yt.sent - after, 0);
    expect(yt.open, 0);
    expect(after - atHangUp, lessThan(waste));
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('a player that hangs up before YouTube answers cancels the request', () async {
    yt.holdHeaders = Completer<void>();
    final local = proxy.wrap(yt.url, videoId: 'abc');
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, Uri.parse(local).port);
    socket.write('GET ${Uri.parse(local).path} HTTP/1.1\r\nHost: 127.0.0.1\r\nRange: bytes=0-\r\n\r\n');
    await socket.flush();
    for (var i = 0; i < 50 && yt.requests == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(yt.requests, 1);
    socket.destroy();
    await settle();
    yt.holdHeaders!.complete(); // YouTube answers late
    await settle();
    final after = yt.sent;
    await settle();
    expect(yt.sent - after, 0, reason: 'the late answer is not read');
    expect(after, lessThan(waste), reason: 'the late answer is dropped, not read into a dead connection');
    expect(yt.open, 0);
    expect(yt.requests, 1, reason: 'no further pieces are asked for');
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('the data meter counts what players stream, not what downloads fetch', () async {
    final counted = <String?, int>{};
    proxy.meter = (id, fromYouTube, served) => counted[id] = (counted[id] ?? 0) + fromYouTube;
    Future<int> read(String local) async {
      final client = HttpClient();
      final req = await client.getUrl(Uri.parse(local));
      req.headers.set('range', 'bytes=0-99999');
      final res = await req.close();
      final n = await res.fold<int>(0, (a, d) => a + d.length);
      client.close(force: true);
      return n;
    }

    final played = proxy.wrap(yt.url, videoId: 'abc');
    expect(await read(played), 100000);
    expect(counted, {'abc': 100000});

    final json = '{"id": "dl", "formats": [{"protocol": "https", "url": "${yt.url}&x=1"}]}';
    final routed = await proxy.routeInfoJson(json);
    final local = RegExp(r'http://127\.0\.0\.1:\d+/yt/[^"]+').firstMatch(routed)![0]!;
    expect(await read(local), 100000);
    expect(counted, {'abc': 100000}, reason: 'a download is not playback');
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('downloading a video that was just streamed is not counted as streaming', () async {
    final counted = <String?, int>{};
    proxy.meter = (id, fromYouTube, served) => counted[id] = (counted[id] ?? 0) + fromYouTube;
    Future<int> read(String local) async {
      final client = HttpClient();
      final req = await client.getUrl(Uri.parse(local));
      req.headers.set('range', 'bytes=0-99999');
      final n = await (await req.close()).fold<int>(0, (a, d) => a + d.length);
      client.close(force: true);
      return n;
    }

    expect(await read(proxy.wrap(yt.url, videoId: 'abc')), 100000);
    // The same file, now downloaded (yt-dlp's info JSON for it routed through the proxy).
    final routed = await proxy.routeInfoJson('{"id": "abc", "formats": [{"protocol": "https", "url": "${yt.url}"}]}');
    final local = RegExp(r'http://127\.0\.0\.1:\d+/yt/[^"]+').firstMatch(routed)![0]!;
    expect(await read(local), 100000);
    expect(counted, {'abc': 100000}, reason: 'only what the player streamed');
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('a player hanging up does not cut off another stream sharing its connection to YouTube', () async {
    // Every flush ends a piece: a player whose buffer is full keeps the proxy waiting with the piece fully read
    // and its keep-alive connection back in the pool, free for the next request.
    StreamProxy.firstPiece = StreamProxy.maxPiece = StreamProxy.flushEvery = 64 << 10;
    final pieces = <String, int>{};
    var cutOff = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      final kind = req.uri.queryParameters['itag']!;
      pieces[kind] = (pieces[kind] ?? 0) + 1;
      final m = RegExp(r'^(\d+)-(\d+)$').firstMatch(req.uri.queryParameters['range']!)!;
      final from = int.parse(m[1]!), to = int.parse(m[2]!);
      final res = req.response..contentLength = to - from + 1;
      try {
        if (kind == '140') {
          // The other stream's piece comes slowly: the hang-up happens while it is on its way.
          for (var pos = from; pos <= to; pos += 8 << 10) {
            res.add(List.filled(math.min(8 << 10, to - pos + 1), 1));
            await res.flush();
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
        } else {
          res.add(List.filled(to - from + 1, 2));
        }
        await res.close();
      } catch (_) {
        cutOff++;
      }
    });
    String url(String itag, int length) =>
        'http://127.0.0.1:${server.port}/videoplayback?itag=$itag&clen=$length';

    // Player A asks for a long file and stops reading: its buffer is full.
    final a = await Socket.connect(InternetAddress.loopbackIPv4, Uri.parse(proxy.wrap(url('137', 256 << 20))).port);
    a.write('GET ${Uri.parse(proxy.wrap(url('137', 256 << 20))).path} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n');
    await a.flush();
    final aSub = a.listen((_) {})..pause();
    var seen = -1;
    while (seen != pieces['137']) {
      seen = pieces['137'] ?? 0;
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }

    // Player B's stream starts on the connection A's last piece left in the pool; A hangs up meanwhile.
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final bReq = await client.getUrl(Uri.parse(proxy.wrap(url('140', 128 << 10))));
    final bRes = await bReq.close();
    final bBody = bRes.fold<int>(0, (n, d) => n + d.length);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await aSub.cancel();
    a.destroy();

    expect(await bBody.timeout(const Duration(seconds: 10)), 128 << 10);
    expect(cutOff, 0, reason: "the other stream's piece was not cut off");
    expect(pieces['140'], 2, reason: 'each of its two pieces asked for once');
  }, timeout: const Timeout(Duration(seconds: 30)));
}
