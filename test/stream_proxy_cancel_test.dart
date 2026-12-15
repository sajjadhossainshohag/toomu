import 'dart:async';
import 'dart:io';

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
    final routed = proxy.routeInfoJson(json);
    final local = RegExp(r'http://127\.0\.0\.1:\d+/yt/[^"]+').firstMatch(routed)![0]!;
    expect(await read(local), 100000);
    expect(counted, {'abc': 100000}, reason: 'a download is not playback');
  }, timeout: const Timeout(Duration(seconds: 20)));
}
