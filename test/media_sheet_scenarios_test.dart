import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/data/models/captured_media.dart';
import 'package:toomu/app/modules/browser/media_capture.dart';

/// What people see in the browser's media sheet while a page plays: the page
/// script reports what it finds (often the same video more than once), and
/// MediaCapture probes each link on a local stand-in for the site.
void main() {
  late HttpServer site;
  late String base;
  // Answers wait for this while set, as a slow site does.
  Completer<void>? hold;

  setUp(() async {
    hold = null;
    site = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${site.port}';
    site.listen((req) async {
      await hold?.future;
      final path = req.uri.path;
      final res = req.response;
      if (path.endsWith('.m3u8')) {
        res.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        if (path.contains('master')) {
          res.write('#EXTM3U\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720\n720.m3u8\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\n360.m3u8\n');
        } else {
          res.write('#EXTM3U\n#EXT-X-TARGETDURATION:10\n'
              '${List.generate(12, (i) => '#EXTINF:10,\nseg$i.ts\n').join()}#EXT-X-ENDLIST\n');
        }
      } else if (path.contains('pixel')) {
        res.headers.contentType = ContentType('video', 'mp4');
        res.statusCode = 206;
        res.headers.set('content-range', 'bytes 0-0/20000');
        res.add([0]);
      } else {
        res.headers.contentType = ContentType('video', 'mp4');
        res.statusCode = 206;
        res.headers.set('content-range', 'bytes 0-0/52428800');
        res.add([0]);
      }
      await res.close();
    });
  });

  tearDown(() => site.close(force: true));

  Future<void> settle(MediaCapture c) async {
    for (var i = 0; i < 50; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Map<String, dynamic> report(String url, {String source = 'element', double duration = 0, int height = 0}) => {
    'url': url,
    'source': source,
    'page': '$base/watch',
    'title': 'Holiday clip',
    'duration': duration,
    'height': height,
    'width': height == 0 ? 0 : height * 16 ~/ 9,
  };

  test('a video the page reports again with its length while it is being checked shows its length and quality', () async {
    final c = MediaCapture();
    hold = Completer<void>();
    // The first scan finds the <video> before its metadata, the second after.
    c.onReport(report('$base/movie.mp4'));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    c.onReport(report('$base/movie.mp4', duration: 95, height: 720));
    hold!.complete();
    await settle(c);
    expect(c.items, hasLength(1));
    expect(c.items.single.duration, const Duration(seconds: 95));
    expect(c.items.single.height, 720);
    c.dispose();
  });

  test('the same video reported by the page and its request is listed once, with its size', () async {
    final c = MediaCapture();
    c.onReport(report('$base/movie.mp4', source: 'request'));
    c.onReport(report('$base/movie.mp4', duration: 95, height: 720));
    await settle(c);
    expect(c.items, hasLength(1));
    expect(c.items.single.size, 52428800);
    expect(c.items.single.height, 720);
    c.dispose();
  });

  test('a tiny ad clip is not offered', () async {
    final c = MediaCapture();
    c.onReport(report('$base/pixel.mp4'));
    c.onReport(report('$base/movie.mp4'));
    await settle(c);
    expect(c.items.map((i) => i.url), ['$base/movie.mp4']);
    c.dispose();
  });

  test('a stream shows once with its qualities, whichever of its playlists the page loads first', () async {
    final c = MediaCapture();
    c.onReport(report('$base/720.m3u8', source: 'request'));
    await settle(c);
    c.onReport(report('$base/master.m3u8', source: 'request'));
    c.onReport(report('$base/360.m3u8', source: 'request'));
    await settle(c);
    expect(c.items, hasLength(1));
    final stream = c.items.single;
    expect(stream.type, CapturedType.hls);
    expect(stream.url, '$base/master.m3u8');
    expect(stream.variants.map((v) => v.height), [720, 360]);
    expect(stream.duration, const Duration(seconds: 120));
    c.dispose();
  });

  test('the pieces of a stream the page fetches one by one are not listed', () async {
    final c = MediaCapture();
    for (var i = 1; i <= 6; i++) {
      c.onReport(report('$base/chunks/seg-$i.mp4', source: 'request'));
    }
    await settle(c);
    expect(c.items, isEmpty);
    c.dispose();
  });

  test('going to another page while a video is checked does not list the old page’s video', () async {
    final c = MediaCapture();
    hold = Completer<void>();
    c.onReport(report('$base/old.mp4'));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    c.reset();
    c.onReport(report('$base/new.mp4'));
    hold!.complete();
    await settle(c);
    expect(c.items.map((i) => i.url), ['$base/new.mp4']);
    c.dispose();
  });
}
