import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/lan_http.dart';
import 'package:toomu/app/core/utils/subtitles.dart';
import 'package:toomu/app/data/models/yt_info.dart';
import 'package:toomu/app/modules/tv_link/tv_formats.dart';
import 'package:toomu/app/modules/tv_link/tv_page.dart';
import 'package:toomu/app/modules/tv_link/tv_remote.dart';
import 'package:toomu/app/modules/tv_link/tv_server.dart';

/// TV Link: the phone's server for a TV's web browser, over real sockets on this machine. A "TV" here is a
/// WebSocket or HTTP client doing what the TV page's script does.
void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('toomu_tv_'));
  tearDown(() => dir.delete(recursive: true));

  final client = HttpClient();
  tearDownAll(() => client.close(force: true));

  Future<TvLinkServer> server() async {
    final s = TvLinkServer();
    await s.start(port: 0);
    addTearDown(s.stop);
    return s;
  }

  File movie([String name = 'Movie.mp4', int size = 1000]) =>
      File('${dir.path}/$name')..writeAsBytesSync(List.generate(size, (i) => i % 256));

  Future<(HttpClientResponse, List<int>)> get(int port, String path,
      {String? range, String? host, String method = 'GET'}) async {
    final req = await client.openUrl(method, Uri.parse('http://127.0.0.1:$port$path'));
    if (range != null) req.headers.set(HttpHeaders.rangeHeader, range);
    if (host != null) req.headers.host = host;
    final res = await req.close();
    final bytes = (await res.toList()).expand((b) => b).toList();
    return (res, bytes);
  }

  Future<Map> poll(int port, Map<String, Object?> body) async {
    final req = await client.postUrl(Uri.parse('http://127.0.0.1:$port${TvLinkServer.pollPath}'));
    req.write(jsonEncode(body));
    final res = await req.close();
    return {'status': res.statusCode, ...jsonDecode(await res.transform(utf8.decoder).join()) as Map};
  }

  group('the TV page', () {
    test("opens from the phone's short address and carries this TV Link's key", () async {
      final s = await server();
      final (res, body) = await get(s.port!, '/');
      final page = utf8.decode(body);
      expect(res.statusCode, HttpStatus.ok);
      expect(res.headers.contentType?.mimeType, 'text/html');
      expect(page, contains(s.pageToken));
      expect(page, contains('<video'));
    });

    test("its script runs on old smart-TV browsers: ES5 only, nothing from the internet", () async {
      final s = await server();
      final page = utf8.decode((await get(s.port!, '/')).$2);
      final scripts = RegExp(r'<script>([\s\S]*?)</script>').allMatches(page).map((m) => m[1]!).toList();
      expect(scripts, hasLength(1));
      final js = scripts.single;
      expect(js, isNot(contains('=>')), reason: 'arrow functions');
      expect(RegExp(r'\blet\s').hasMatch(js), isFalse, reason: 'let');
      expect(RegExp(r'\bconst\s').hasMatch(js), isFalse, reason: 'const');
      expect(RegExp(r'\bclass\s+[A-Za-z]').hasMatch(js), isFalse, reason: 'classes');
      expect(js, isNot(contains('`')), reason: 'template strings');
      expect(js, isNot(contains('?.')), reason: 'optional chaining');
      expect(js, isNot(contains('...')), reason: 'spread');
      expect(js, isNot(contains('async ')), reason: 'async functions');
      expect(js, contains('XMLHttpRequest'), reason: 'polling when WebSockets fail');
      // One self-contained file: no CDN, no outside script, style or font.
      expect(page, isNot(contains('<script src')));
      expect(page, isNot(contains('<link')));
      expect(page, isNot(contains('https://')));
      expect(RegExp(r'''(src|href)=["']?http''').hasMatch(page), isFalse);
    });

    test('works with a TV remote: arrows, OK, Back and media keys of webOS, Tizen and Android TV', () async {
      final s = await server();
      final js = utf8.decode((await get(s.port!, '/')).$2);
      for (final code in ['461', '10009', '415', '19', '417', '412', '179', '10252']) {
        expect(js, contains(code), reason: 'key code $code');
      }
      expect(js, contains('keydown'));
      expect(js, contains('setActionHandler'), reason: "a laptop keyboard's media keys");
    });

    // Checked in a real browser too (Chromium through Playwright): Ctrl+F, Ctrl+C, Ctrl+plus and U, Y, Z went to
    // the page (fullscreen, subtitles, volume, play/pause) instead of the browser.
    test("a laptop's Ctrl shortcuts and the letters U, Y and Z aren't taken as the TV remote's keys", () async {
      final js = TvPage.html('k');
      final onKey = js.substring(js.indexOf('function onKey(e)'), js.indexOf('var handled = true;'));
      expect(onKey, contains('if (e.ctrlKey || e.altKey || e.metaKey) return;'));
      expect(onKey, contains('if ((k === 85 || k === 89 || k === 90) && key.length === 1) return;'));
    });

    test('after the Play button of a message, OK on the remote works the controls again', () async {
      // The hidden message button kept the focus: the next OK clicked it and did nothing.
      final js = TvPage.html('k');
      final hide = js.substring(js.indexOf('function hideMsg()'), js.indexOf('function msgShown()'));
      expect(hide, contains("if (focused === \$('msgBtn')) focus(\$('bPlay'));"));
    });

    test("is refused to a web site that points its own name at the phone's address", () async {
      final s = await server();
      final (res, _) = await get(s.port!, '/', host: 'evil.example.com');
      expect(res.statusCode, HttpStatus.forbidden);
    });
  });

  group('the video', () {
    test("a downloaded movie streams to the TV with seeking (HTTP ranges)", () async {
      final s = await server();
      s.load(TvMedia.file(movie().path, title: 'Movie'));
      final path = s.mediaUrlPath!;
      expect(path, endsWith('/video.mp4'), reason: 'some TV browsers go by the extension');

      final (res, bytes) = await get(s.port!, path, range: 'bytes=100-199');
      expect(res.statusCode, HttpStatus.partialContent);
      expect(res.headers.value(HttpHeaders.contentRangeHeader), 'bytes 100-199/1000');
      expect(res.headers.contentType?.mimeType, 'video/mp4');
      expect(bytes, List.generate(100, (i) => (100 + i) % 256));

      final (whole, all) = await get(s.port!, path);
      expect(whole.statusCode, HttpStatus.ok);
      expect(all, hasLength(1000));
    });

    test('a range past what a number can hold is refused, not an empty video', () async {
      final s = await server();
      s.load(TvMedia.file(movie().path, title: 'Movie'));
      final (res, _) = await get(s.port!, s.mediaUrlPath!, range: 'bytes=99999999999999999999999-');
      expect(res.statusCode, HttpStatus.requestedRangeNotSatisfiable);
      final (tail, bytes) = await get(s.port!, s.mediaUrlPath!, range: 'bytes=10-99999999999999999999999');
      expect(tail.statusCode, HttpStatus.partialContent);
      expect(bytes, hasLength(990), reason: 'to the end of the file');
      expect(LanHttp.parseRange('bytes=-99999999999999999999999', 1000), (0, 999, true));
    });

    test('only the video open now is served, under a link nobody can guess', () async {
      final s = await server();
      s.load(TvMedia.file(movie().path, title: 'Movie'));
      final first = s.mediaUrlPath!;
      expect((await get(s.port!, '${TvLinkServer.mediaPath}guess/video.mp4')).$1.statusCode, HttpStatus.notFound);
      expect((await get(s.port!, '/etc/passwd')).$1.statusCode, HttpStatus.notFound);
      expect((await get(s.port!, '$first/../../etc/passwd')).$1.statusCode, isNot(HttpStatus.ok));

      s.load(TvMedia.file(movie('Next.mp4').path, title: 'Next'));
      expect(s.mediaUrlPath, isNot(first));
      expect((await get(s.port!, first)).$1.statusCode, HttpStatus.notFound, reason: 'the last video is gone');
      expect((await get(s.port!, s.mediaUrlPath!)).$1.statusCode, HttpStatus.ok);
    });

    test("YouTube plays on the TV through the phone: its range goes on, with the phone's headers", () async {
      // Stands in for the stream proxy on 127.0.0.1 (which asks YouTube in ≤10 MB pieces).
      final upstreamFile = movie('itag18.mp4', 5000);
      final seen = <HttpHeaders>[];
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      upstream.listen((req) {
        seen.add(req.headers);
        LanHttp.serveFile(req, upstreamFile);
      });

      final s = await server();
      s.load(TvMedia.relay(Uri.parse('http://127.0.0.1:${upstream.port}/yt/abc-18-5000'),
          title: 'A song', headers: const {'User-Agent': 'com.google.ios.youtube'}));
      final (res, bytes) = await get(s.port!, s.mediaUrlPath!, range: 'bytes=4000-');
      expect(res.statusCode, HttpStatus.partialContent);
      expect(res.headers.value(HttpHeaders.contentRangeHeader), 'bytes 4000-4999/5000');
      expect(bytes, List.generate(1000, (i) => (4000 + i) % 256));
      expect(seen.single.value(HttpHeaders.rangeHeader), 'bytes=4000-');
      expect(seen.single.value(HttpHeaders.userAgentHeader), 'com.google.ios.youtube');
    });

    test('a TV that seeks or turns off stops the phone fetching the rest of the YouTube video', () async {
      // The stream proxy stands in: a 512 MB video, sent as fast as it is read.
      const total = 512 << 20;
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      final finished = Completer<String>();
      upstream.listen((req) async {
        final res = req.response
          ..statusCode = HttpStatus.partialContent
          ..contentLength = total;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-${total - 1}/$total');
        final piece = List.filled(256 << 10, 7);
        var sent = 0;
        Stream<List<int>> video() async* {
          for (; sent < total; sent += piece.length) {
            yield piece;
          }
        }

        try {
          await res.addStream(video());
          await res.close();
        } catch (_) {}
        if (!finished.isCompleted) finished.complete(sent >= total ? 'sent the whole video' : 'stopped');
      });

      final s = await server();
      s.load(TvMedia.relay(Uri.parse('http://127.0.0.1:${upstream.port}/yt/abc-18-$total'), title: 'A movie'));
      final tv = await Socket.connect('127.0.0.1', s.port!);
      tv.write('GET ${s.mediaUrlPath} HTTP/1.1\r\nHost: 127.0.0.1:${s.port}\r\nRange: bytes=0-\r\n\r\n');
      var got = 0;
      final reading = tv.listen((d) => got += d.length);
      await until(() => got > 1 << 20);
      await reading.cancel();
      tv.destroy(); // the TV seeks: its browser hangs up and asks again from elsewhere

      expect(await finished.future.timeout(const Duration(seconds: 20)), 'stopped');
    });

    test("a YouTube video the phone can't fetch is an error for the TV, not an empty video", () async {
      final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = closed.port;
      await closed.close(); // nothing answers there: the stream proxy is gone
      final s = await server();
      s.load(TvMedia.relay(Uri.parse('http://127.0.0.1:$port/yt/abc-18-5000'), title: 'A song'));
      final (res, bytes) = await get(s.port!, s.mediaUrlPath!, range: 'bytes=0-');
      expect(res.statusCode, HttpStatus.badGateway);
      expect(bytes, isEmpty);
    });

    test("the video's subtitles reach the TV as WebVTT tracks", () async {
      final s = await server();
      final vtt = Subtitles.toWebVtt('1\n00:00:01,000 --> 00:00:02,500\nHello\n');
      s.load(TvMedia.file(movie().path,
          title: 'Movie', subtitles: [TvSubtitle(label: 'English', lang: 'en', vtt: vtt)]));
      final tv = await FakeTv.connect(s.port!, key: s.pageToken);
      final load = await tv.next('load');
      final subs = (load['media'] as Map)['subs'] as List;
      expect(subs.single['lang'], 'en');
      final (res, body) = await get(s.port!, subs.single['src'] as String);
      expect(res.statusCode, HttpStatus.ok);
      expect(res.headers.contentType?.mimeType, 'text/vtt');
      expect(utf8.decode(body), startsWith('WEBVTT'));
      expect(utf8.decode(body), contains('00:00:01.000 --> 00:00:02.500\nHello'));
      expect((await get(s.port!, (subs.single['src'] as String).replaceFirst('sub0', 'sub1'))).$1.statusCode,
          HttpStatus.notFound);
    });
  });

  group('the remote', () {
    test("a TV that opens the page gets the video, follows the phone's play, pause and seek, and reports back",
        () async {
      final s = await server();
      s.load(TvMedia.file(movie().path, title: 'Movie', duration: const Duration(minutes: 20)),
          at: const Duration(minutes: 3));
      final tv = await FakeTv.connect(s.port!, key: s.pageToken);
      await tv.next('welcome');
      final load = await tv.next('load');
      expect((load['media'] as Map)['title'], 'Movie');
      expect(load['play'], isTrue);
      expect(load['at'], greaterThanOrEqualTo(180000), reason: 'carries on where the phone was');
      await until(() => s.screens.value == 1);

      final remote = TvRemote(s);
      remote.togglePlay();
      expect(await tv.next('pause'), isNotNull);
      remote.seek(const Duration(seconds: 90));
      expect((await tv.next('seek'))['pos'], 90000);
      remote.toggleSubtitles();
      expect((await tv.next('subs'))['on'], isFalse);

      tv.send({'t': 'status', 'pos': 91000, 'dur': 1200000, 'playing': true, 'vol': 0.5, 'subs': false});
      await until(() => s.status.value != null);
      expect(remote.playing, isTrue);
      expect(remote.duration, const Duration(minutes: 20));
      expect(remote.position.inSeconds, inInclusiveRange(91, 93));
      expect(remote.volume, 0.5);

      remote.volumeUp();
      expect((await tv.next('volume'))['v'], closeTo(0.6, 0.001));
    });

    test('play, pause and seek show on the remote at once, before the TV answers', () async {
      final s = await server();
      s.load(TvMedia.file(movie().path, title: 'Movie'));
      final tv = await FakeTv.connect(s.port!, key: s.pageToken);
      tv.send({'t': 'status', 'pos': 10000, 'dur': 60000, 'playing': true});
      await until(() => s.status.value != null);
      final remote = TvRemote(s);
      remote.togglePlay();
      expect(remote.playing, isFalse);
      remote.seek(const Duration(seconds: 30));
      expect(remote.position, const Duration(seconds: 30));
      remote.skip(const Duration(seconds: 10));
      expect(remote.position, const Duration(seconds: 40));
      remote.skip(const Duration(minutes: 5));
      expect(remote.position, const Duration(seconds: 59), reason: 'not past the end');
    });

    test("a report the TV wrote before the phone's pause reached it doesn't undo the pause on the remote", () async {
      final s = await server();
      s.load(TvMedia.file(movie().path, title: 'Movie'));
      final tv = await FakeTv.connect(s.port!, key: s.pageToken);
      final n = (await tv.next('load'))['n'] as int;
      tv.send({'t': 'status', 'pos': 10000, 'playing': true, 'n': n});
      await until(() => s.status.value != null);
      final remote = TvRemote(s)..togglePlay();
      final pause = await tv.next('pause');
      tv.send({'t': 'status', 'pos': 10500, 'playing': true, 'n': n}); // written before the pause came
      tv.send({'t': 'status', 'pos': 10600, 'playing': false, 'n': pause['n']});
      await until(() => s.status.value!.position == const Duration(milliseconds: 10600));
      expect(remote.playing, isFalse);
    });

    test("the remote's chapter buttons jump like YouTube's", () async {
      final s = await server();
      s.load(TvMedia.file(movie().path, title: 'Talk', chapters: const [
        (start: Duration.zero, title: 'Intro', thumb: null),
        (start: Duration(minutes: 1), title: 'Part one', thumb: null),
        (start: Duration(minutes: 5), title: 'Part two', thumb: null),
      ]), at: const Duration(minutes: 2), play: false);
      final remote = TvRemote(s);
      expect(remote.hasChapters, isTrue);
      expect(remote.chapter?.title, 'Part one');
      remote.nextChapter();
      expect(remote.position, const Duration(minutes: 5));
      remote.previousChapter(); // right at its start: the one before
      expect(remote.position, const Duration(minutes: 1));
      remote.seek(const Duration(minutes: 1, seconds: 30));
      remote.previousChapter(); // inside it: back to its start
      expect(remote.position, const Duration(minutes: 1));
    });

    test("a TV that can't play the video says so, and the phone shows why", () async {
      final s = await server();
      s.load(TvMedia.file(movie('Film.mkv').path, title: 'Film'));
      final tv = await FakeTv.connect(s.port!, key: s.pageToken);
      await tv.next('load');
      tv.send({'t': 'error', 'code': 4, 'msg': "This browser can't play this video"});
      await until(() => s.status.value?.error != null);
      expect(s.status.value!.error, contains("can't play"));
    });

    test("a TV's odd report (a position past any number, an error that isn't words) is passed over", () async {
      final s = await server();
      s.load(TvMedia.file(movie().path, title: 'Movie'));
      final tv = await FakeTv.connect(s.port!, key: s.pageToken);
      await tv.next('load');
      tv.ws.add('{"t":"status","pos":1e400,"playing":true}'); // JSON's way to say infinity
      tv.send({'t': 'status', 'pos': 5000, 'dur': 60000, 'playing': true});
      await until(() => s.status.value?.position == const Duration(seconds: 5));
      tv.send({'t': 'error', 'code': 4, 'msg': 4});
      await until(() => s.status.value?.error != null);
      expect(s.status.value!.error, "The TV's browser can't play this video.");
    });

    test("the first TV starts where the phone's own player is when it connects", () async {
      final s = await server();
      s.load(TvMedia.file(movie().path, title: 'Movie'));
      var phone = const Duration(seconds: 7);
      s.phonePosition = () => phone;
      phone = const Duration(minutes: 12); // the phone played on while the TV's browser opened the page
      final tv = await FakeTv.connect(s.port!, key: s.pageToken);
      // Playing: the position moves on by the millisecond or so between asking the phone and writing the message.
      expect((await tv.next('load'))['at'], closeTo(720000, 100));
    });

    test('a TV joining later starts where the video is now', () async {
      final s = await server();
      s.load(TvMedia.file(movie().path, title: 'Movie'));
      final first = await FakeTv.connect(s.port!, key: s.pageToken);
      first.send({'t': 'status', 'pos': 300000, 'dur': 600000, 'playing': false});
      await until(() => s.status.value != null);
      final second = await FakeTv.connect(s.port!, key: s.pageToken);
      final load = await second.next('load');
      expect(load['at'], 300000);
      expect(load['play'], isFalse);
      await until(() => s.screens.value == 2);
    });

    test('ending TV Link tells the TV', () async {
      final s = TvLinkServer();
      await s.start(port: 0);
      final tv = await FakeTv.connect(s.port!, key: s.pageToken);
      await tv.next('welcome');
      await s.stop();
      expect(await tv.next('end'), isNotNull);
      await tv.closed.future.timeout(const Duration(seconds: 5));
    });
  });

  group('only this TV Link page controls the TV', () {
    test("a page from an earlier TV Link (another key) is refused and told to reload", () async {
      final s = await server();
      s.load(TvMedia.file(movie().path, title: 'Movie'));
      final old = await FakeTv.connect(s.port!, key: 'an-old-key');
      expect(await old.next('denied'), isNotNull);
      await old.closed.future.timeout(const Duration(seconds: 5));
      expect(old.got.where((m) => m['t'] == 'load'), isEmpty, reason: 'it never learns the video link');
      expect(s.screens.value, 0);
    });

    test('a link that reports without saying hello first is cut off', () async {
      final s = await server();
      final tv = await FakeTv.connect(s.port!);
      tv.send({'t': 'status', 'pos': 5000, 'playing': true});
      expect(await tv.next('denied'), isNotNull);
      await tv.closed.future.timeout(const Duration(seconds: 5));
      expect(s.status.value, isNull);
    });

    test('a WebSocket opened by another web site is refused', () async {
      final s = await server();
      await expectLater(
        WebSocket.connect('ws://127.0.0.1:${s.port}${TvLinkServer.socketPath}',
            headers: {'Origin': 'http://evil.example.com'}),
        throwsA(isA<WebSocketException>()),
      );
    });
  });

  group('TV browsers without WebSockets', () {
    test('follow the phone by asking every second', () async {
      final s = await server();
      s.load(TvMedia.file(movie().path, title: 'Movie'));
      final hello = await poll(s.port!, {
        'k': s.pageToken,
        'id': 'tv1',
        'msgs': [
          {'t': 'hello'},
        ],
      });
      expect(hello['status'], HttpStatus.ok);
      expect([for (final m in hello['msgs'] as List) m['t']], containsAllInOrder(['welcome', 'load']));
      expect(s.screens.value, 1);

      s.pause();
      final next = await poll(s.port!, {
        'k': s.pageToken,
        'id': 'tv1',
        'msgs': [
          {'t': 'status', 'pos': 42000, 'dur': 60000, 'playing': false},
        ],
      });
      expect([for (final m in next['msgs'] as List) m['t']], ['pause']);
      expect(next['joined'], isTrue);
      expect(s.status.value?.position, const Duration(seconds: 42));
    });

    test('a TV that says hello again before the phone has sent a video is still answered', () async {
      // Its first answer got lost on the Wi-Fi: the page asks again with the same hello.
      final s = await server();
      final body = {
        'k': s.pageToken,
        'id': 'tv1',
        'msgs': [
          {'t': 'hello'},
        ],
      };
      expect((await poll(s.port!, body))['status'], HttpStatus.ok);
      final again = await poll(s.port!, body);
      expect(again['status'], HttpStatus.ok);
      expect(again['joined'], isTrue);
      expect(s.screens.value, 1);
    });

    test('a poll without the key is refused', () async {
      final s = await server();
      final r = await poll(s.port!, {
        'k': 'guess',
        'id': 'tv1',
        'msgs': [
          {'t': 'hello'},
        ],
      });
      expect(r['status'], HttpStatus.forbidden);
      expect((r['msgs'] as List).single['t'], 'denied');
      expect(s.screens.value, 0);
    });

    test('a TV that stops asking is counted as gone', () async {
      final before = TvLinkServer.pollTimeout;
      TvLinkServer.pollTimeout = const Duration(milliseconds: 300);
      addTearDown(() => TvLinkServer.pollTimeout = before);
      final s = await server();
      await poll(s.port!, {
        'k': s.pageToken,
        'id': 'tv1',
        'msgs': [
          {'t': 'hello'},
        ],
      });
      expect(s.screens.value, 1);
      await until(() => s.screens.value == 0);
    });
  });

  group('what a TV browser can play', () {
    YtFormat f(String id, {String ext = 'mp4', String v = 'none', String a = 'none', int? h}) =>
        YtFormat(formatId: id, ext: ext, vcodec: v, acodec: a, height: h, url: 'https://rr1.googlevideo.com/videoplayback?itag=$id');

    test("a YouTube video plays on the TV in YouTube's single-file MP4, not its separate HD streams", () {
      final info = YtInfo(id: 'x', title: 'x', uploader: '', formats: [
        f('137', v: 'avc1.640028', h: 1080),
        f('140', ext: 'm4a', a: 'mp4a.40.2'),
        f('43', ext: 'webm', v: 'vp8.0', a: 'vorbis', h: 360),
        f('18', v: 'avc1.42001E', a: 'mp4a.40.2', h: 360),
      ]);
      expect(TvFormats.youtube(info)?.formatId, '18');
    });

    test("a YouTube video with no single-file version has nothing a TV browser can play", () {
      final info = YtInfo(id: 'x', title: 'x', uploader: '', formats: [
        f('137', v: 'avc1.640028', h: 1080),
        f('140', ext: 'm4a', a: 'mp4a.40.2'),
      ]);
      expect(TvFormats.youtube(info), isNull);
    });

    test('an MKV, HEVC or AC-3 file warns that the TV may not play it; MP4 with H.264 and AAC does not', () {
      expect(TvFormats.note(extension: 'mp4', videoCodec: 'h264', audioCodec: 'aac'), isNull);
      expect(TvFormats.note(extension: 'mkv', videoCodec: 'h264', audioCodec: 'aac'), contains('MKV'));
      expect(TvFormats.note(extension: 'mp4', videoCodec: 'hevc', audioCodec: 'aac'), contains('HEVC'));
      expect(TvFormats.note(extension: 'mkv', videoCodec: 'h264', audioCodec: 'ac3'), contains('AC3'));
      expect(TvFormats.note(extension: 'mp4', videoCodec: 'hevc'), endsWith('MP4 (H.264) plays almost everywhere.'));
    });
  });

  group('subtitles for a browser', () {
    test('an SRT file becomes WebVTT a TV browser shows', () {
      const srt = '﻿1\r\n00:00:01,000 --> 00:00:02,500\r\n{\\an8}Hello <i>there</i>\r\n\r\n'
          '2\r\n00:01:02,5 --> 00:01:04,000 X1:10 X2:20\r\n<font color="#ff0">Two</font>\r\nlines\r\n\r\n'
          '3\r\n00:01:05,000 --> 00:01:06,000\r\n\r\n';
      expect(
        Subtitles.toWebVtt(srt),
        'WEBVTT\n\n'
        '00:00:01.000 --> 00:00:02.500\nHello <i>there</i>\n\n'
        '00:01:02.500 --> 00:01:04.000\nTwo\nlines\n\n',
      );
    });

    test('a WebVTT file stays as it is', () {
      const vtt = 'WEBVTT\n\n00:01.000 --> 00:02.000\nHi\n';
      expect(Subtitles.toWebVtt(vtt), vtt);
    });
  });

  test("the phone shows its Wi-Fi or hotspot address before mobile data's", () {
    expect(LanHttp.interfaceRank('wlan0'), 0);
    expect(LanHttp.interfaceRank('ap0'), 0);
    expect(LanHttp.interfaceRank('Wi-Fi'), 0);
    expect(LanHttp.interfaceRank('eth0'), 1);
    expect(LanHttp.interfaceRank('rmnet_data0'), 2);
  });

  test("a PC shows its Ethernet or Wi-Fi address before a virtual machine's (no TV is there)", () {
    for (final name in ['vEthernet (WSL)', 'vEthernet (Default Switch)', 'VirtualBox Host-Only Network',
        'VMware Network Adapter VMnet8', 'docker0', 'br-3f2a9c', 'virbr0', 'veth12ab']) {
      expect(LanHttp.interfaceRank(name), 2, reason: name);
    }
    expect(LanHttp.interfaceRank('Ethernet'), 1);
    expect(LanHttp.interfaceRank('Ethernet 2'), 1);
  });
}

Future<void> until(bool Function() ok) async {
  final end = DateTime.now().add(const Duration(seconds: 5));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('condition never met');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// What the TV page's script does over its WebSocket.
class FakeTv {
  FakeTv._(this.ws) {
    ws.listen(
      (d) {
        got.add(jsonDecode(d as String) as Map);
        _arrived.add(null);
      },
      onDone: () {
        if (!closed.isCompleted) closed.complete();
      },
    );
  }

  final WebSocket ws;
  final got = <Map>[];
  final _taken = <Map>{};
  final _arrived = StreamController<void>.broadcast();
  final closed = Completer<void>();

  static Future<FakeTv> connect(int port, {String? key}) async {
    final tv = FakeTv._(await WebSocket.connect('ws://127.0.0.1:$port${TvLinkServer.socketPath}'));
    addTearDown(() => tv.ws.close());
    if (key != null) tv.send({'t': 'hello', 'k': key});
    return tv;
  }

  void send(Map<String, Object?> m) => ws.add(jsonEncode(m));

  /// The next message of type [t] not taken yet.
  Future<Map> next(String t) async {
    final end = DateTime.now().add(const Duration(seconds: 5));
    while (true) {
      for (final m in got) {
        if (m['t'] == t && _taken.add(m)) return m;
      }
      final left = end.difference(DateTime.now());
      if (left <= Duration.zero) throw TimeoutException('no "$t" message');
      await _arrived.stream.first.timeout(left, onTimeout: () {});
    }
  }
}
