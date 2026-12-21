import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/data/models/download_task.dart';
import 'package:toomu/app/services/download_service.dart';
import 'package:toomu/app/services/settings_service.dart';

import 'support/download_harness.dart';

/// More of what people do with the download list, beyond download_queue_test: things that change while a
/// download waits paused (its partial file cleaned away, the file on the site replaced, the link expired),
/// deleting and downloading the same link again, changing how many run at once mid-download, and a restart.

/// A site whose file can change between requests: [version] changes every byte, [length] its size.
class _Site {
  int length = 3 * 1024 * 1024 + 77;
  int version = 1;
  int? status;
  int? bytesPerSecond = 150 * 1024;
  late HttpServer _server;

  int byte(int i) => (i * 31 + (i >> 11) + version * 7) & 0xff;

  Uri get url => Uri.parse('http://127.0.0.1:${_server.port}/song.mp4');

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_serve);
  }

  Future<void> stop() => _server.close(force: true);

  Future<void> _serve(HttpRequest req) async {
    final res = req.response;
    try {
      if (status != null) {
        res.statusCode = status!;
        await res.close();
        return;
      }
      final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(req.headers.value('range') ?? '');
      final from = m == null ? 0 : int.parse(m[1]!);
      if (from >= length) {
        res
          ..statusCode = 416
          ..headers.set('content-range', 'bytes */$length');
        await res.close();
        return;
      }
      final asked = m == null || m[2]!.isEmpty ? length - 1 : int.parse(m[2]!);
      final to = asked < length ? asked : length - 1;
      res
        ..statusCode = m == null ? 200 : 206
        ..contentLength = to - from + 1
        ..headers.set('accept-ranges', 'bytes')
        ..headers.set('etag', '"v$version"')
        ..headers.set('last-modified', HttpDate.format(DateTime.utc(2026, 1, version)));
      if (m != null) res.headers.set('content-range', 'bytes $from-$to/$length');
      if (req.method == 'HEAD') {
        await res.close();
        return;
      }
      const step = 64 * 1024;
      for (var at = from; at <= to; at += step) {
        final end = at + step - 1 < to ? at + step - 1 : to;
        res.add(Uint8List.fromList([for (var i = at; i <= end; i++) byte(i)]));
        final rate = bytesPerSecond;
        if (rate != null) {
          await res.flush();
          await Future<void>.delayed(Duration(microseconds: (end - at + 1) * 1000000 ~/ rate));
        }
      }
      await res.close();
    } catch (_) {
      // The app hung up.
    }
  }
}

void main() {
  late DownloadHarness h;
  late _Site site;

  setUp(() async {
    h = DownloadHarness();
    await h.setUp();
    site = _Site();
    await site.start();
  });
  tearDown(() async {
    await h.tearDown();
    await site.stop();
  });

  DownloadService s() => DownloadService.to;

  /// The file on disk is the site's file as it is now, every byte.
  void expectSitesFile(DownloadTask t) {
    final bytes = File(t.filePath).readAsBytesSync();
    expect(bytes.length, site.length, reason: 'size');
    for (var i = 0; i < bytes.length; i += 1021) {
      if (bytes[i] != site.byte(i)) fail('byte $i is from another version of the file (or wrong)');
    }
  }

  Future<DownloadTask> start({String name = 'song.mp4'}) =>
      s().enqueueDirect(url: '${site.url}?n=$name', fileName: name);

  Future<void> pausedWithSomeBytes(DownloadTask t) async {
    await DownloadHarness.until(() => t.receivedBytes.value > 256 * 1024, what: 'some bytes');
    s().pause(t);
    await DownloadHarness.status(t, DownloadStatus.paused);
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }

  group('while a download waits paused', () {
    test('deleting it removes its row and its partial data', () async {
      final t = await start();
      await pausedWithSomeBytes(t);
      await s().remove(t);
      expect(s().tasks, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(File(t.partPath).existsSync(), isFalse);
      expect(Directory(DownloadTask.chunksDirOf(t.partPath)).existsSync(), isFalse);
    });

    test('its partial file cleaned away (a phone cleaner): resuming still gives the whole file', () async {
      final t = await start();
      await pausedWithSomeBytes(t);
      File(t.partPath).deleteSync();
      final chunks = Directory(DownloadTask.chunksDirOf(t.partPath));
      if (chunks.existsSync()) chunks.deleteSync(recursive: true);
      site.bytesPerSecond = null;
      s().resume(t);
      await DownloadHarness.status(t, DownloadStatus.completed);
      expectSitesFile(t);
    });

    test('the file on the site replaced by a new one: the download is the new file, not half of each', () async {
      final t = await start();
      await pausedWithSomeBytes(t);
      site
        ..version = 2
        ..length = 2 * 1024 * 1024 + 5
        ..bytesPerSecond = null;
      s().resume(t);
      await DownloadHarness.until(
        () => t.status.value == DownloadStatus.completed || t.status.value == DownloadStatus.failed,
        what: 'the download to end',
      );
      if (t.status.value == DownloadStatus.completed) {
        expectSitesFile(t);
      } else {
        expect(File(t.filePath).existsSync(), isFalse, reason: 'no broken file left as if finished');
      }
    });

    test('the file on the site replaced by one of the same size: still not half of each', () async {
      final t = await start();
      await pausedWithSomeBytes(t);
      site
        ..version = 2
        ..bytesPerSecond = null;
      s().resume(t);
      await DownloadHarness.until(
        () => t.status.value == DownloadStatus.completed || t.status.value == DownloadStatus.failed,
        what: 'the download to end',
      );
      if (t.status.value == DownloadStatus.completed) {
        expectSitesFile(t);
      } else {
        expect(File(t.filePath).existsSync(), isFalse, reason: 'no broken file left as if finished');
      }
    });

    test('its link expired: resuming ends as failed saying so, not stuck running', () async {
      final t = await start();
      await pausedWithSomeBytes(t);
      site.status = 403;
      s().resume(t);
      await DownloadHarness.status(t, DownloadStatus.failed);
      expect(t.error.value, isNotNull);
      expect(t.error.value!.toLowerCase(), contains('link'));
      expect(File(t.partPath).existsSync(), isTrue, reason: 'the bytes so far are kept for a fresh link');
    });

    test('the app restarts: resuming finishes the same file from where it stopped', () async {
      final t = await start();
      await pausedWithSomeBytes(t);
      final kept = File(t.partPath).lengthSync();
      expect(kept, greaterThan(0));
      final again = await h.start();
      final back = again.tasks.single;
      expect(back.status.value, DownloadStatus.paused);
      site.bytesPerSecond = null;
      again.resume(back);
      await DownloadHarness.status(back, DownloadStatus.completed);
      expectSitesFile(back);
    });
  });

  group('the same link again', () {
    test('after deleting a download, the same link downloads again under the same name, from the start', () async {
      final first = await start();
      await pausedWithSomeBytes(first);
      await s().remove(first);
      site.bytesPerSecond = null;
      final second = await start();
      await DownloadHarness.status(second, DownloadStatus.completed);
      expect(second.filePath, first.filePath, reason: 'no "(1)" for a file that no longer exists');
      expectSitesFile(second);
    });

    test('downloading a finished file again while keeping the first gives a second file, both whole', () async {
      site.bytesPerSecond = null;
      final first = await start();
      await DownloadHarness.status(first, DownloadStatus.completed);
      final second = await start();
      await DownloadHarness.status(second, DownloadStatus.completed);
      expect(second.filePath, isNot(first.filePath));
      expectSitesFile(first);
      expectSitesFile(second);
    });
  });

  group('how many at once', () {
    test('lowering it to one while two run: none is lost, no third starts early, all finish', () async {
      final a = await start(name: 'a.mp4');
      final b = await start(name: 'b.mp4');
      final c = await start(name: 'c.mp4');
      await DownloadHarness.until(() => a.receivedBytes.value > 0 && b.receivedBytes.value > 0, what: 'two running');
      Get.find<SettingsService>().maxConcurrentDownloads.value = 1;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(c.status.value, DownloadStatus.queued);
      site.bytesPerSecond = null;
      for (final t in [a, b, c]) {
        await DownloadHarness.status(t, DownloadStatus.completed);
        expectSitesFile(t);
      }
    });

    test('resume all with one at a time: one runs, the rest wait their turn, all finish', () async {
      final a = await start(name: 'a.mp4');
      final b = await start(name: 'b.mp4');
      await DownloadHarness.until(() => a.receivedBytes.value > 0 && b.receivedBytes.value > 0, what: 'two running');
      s().pauseAll();
      await DownloadHarness.status(a, DownloadStatus.paused);
      await DownloadHarness.status(b, DownloadStatus.paused);
      Get.find<SettingsService>().maxConcurrentDownloads.value = 1;
      s().resumeAll();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect([a, b].where((t) => t.status.value == DownloadStatus.running).length, 1);
      site.bytesPerSecond = null;
      await DownloadHarness.status(a, DownloadStatus.completed);
      await DownloadHarness.status(b, DownloadStatus.completed);
    });
  });
}
