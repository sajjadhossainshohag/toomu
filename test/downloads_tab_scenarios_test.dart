import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:toomu/app/data/models/download_task.dart';
import 'package:toomu/app/modules/downloads/controllers/downloads_controller.dart';
import 'package:toomu/app/services/audio_player_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';

import 'support/download_harness.dart';
import 'support/fake_just_audio.dart';
import 'support/temp_storage.dart';

/// The Downloads tab as people use it: tapping a row (pause, resume, play), deleting with or without the
/// file, clearing the finished ones. The download service is real ([DownloadHarness]); the players are not.

/// The video player: records which files were stopped because they went away.
class _Videos extends VideoSessionService {
  final stopped = <String>[];

  @override
  Future<void> stopIfPlaying(Iterable<String> paths) async => stopped.addAll(paths);
}

void main() {
  late DownloadHarness h;
  late FakeJustAudio phone;
  late _Videos videos;
  var n = 0;

  Future<DownloadsController> tab() async {
    h = DownloadHarness();
    await h.setUp();
    JustAudioPlatform.instance = phone = FakeJustAudio();
    Get.put(StorageService(await tempBox('dt_queue_${n++}', h.dir)), tag: StorageService.queueBox);
    final audio = Get.put(AudioPlayerService());
    videos = Get.put<VideoSessionService>(_Videos()) as _Videos;
    addTearDown(() async {
      if (audio.hasPlayer) await audio.player.dispose();
      await h.tearDown();
    });
    return Get.put(DownloadsController());
  }

  /// A finished download whose file is on the phone (or not, with [onPhone] false).
  DownloadTask finished(String title, {DownloadKind kind = DownloadKind.audio, bool onPhone = true}) {
    final ext = kind == DownloadKind.audio ? 'mp3' : 'mp4';
    final file = File('${h.root}/$title.$ext');
    if (onPhone) {
      file
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.filled(4096, 1));
    }
    final t = DownloadTask(
      id: 'done-$title',
      title: title,
      kind: kind,
      extension: ext,
      filePath: file.path,
      createdAt: DateTime(2026),
      status: DownloadStatus.completed,
    );
    h.service.tasks.add(t);
    return t;
  }

  /// Lets the disk work before a dialog (file sizes) finish, then draws it.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
    }
  }

  /// The "deleted" message closes on a real clock in these tests: swiped away here, or on a slow machine it closes
  /// just as the test ends ("An animation is still running even after the widget tree was disposed"). Swiped, as
  /// GetX loses track of a message shown right after closeAllSnackbars and can't close it.
  Future<void> closeMessage(WidgetTester tester) async {
    await tester.pumpAndSettle();
    final message = find.byKey(const Key('dismissible'));
    if (message.evaluate().isEmpty) return; // already gone
    await tester.drag(message, const Offset(0, -300));
    await tester.pumpAndSettle();
    await Future<void>.delayed(const Duration(milliseconds: 250)); // GetX takes it out 200 ms after the swipe
    await tester.pumpAndSettle();
    expect(message, findsNothing);
  }

  // Widget tests first: a plain test's controller leaves its after-the-first-frame work waiting for a frame.
  testWidgets('clearing the finished downloads with their files stops the video that was playing one of them', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final c = await tab();
      final movie = finished('Movie', kind: DownloadKind.video);
      finished('Song');
      await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
      final clearing = c.clearCompleted();
      await settle(tester);
      await tester.tap(find.textContaining('Also delete files')); // off by default
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear').last);
      await settle(tester);
      await clearing;
      expect(File(movie.filePath).existsSync(), isFalse);
      expect(h.service.tasks, isEmpty);
      expect(videos.stopped, contains(movie.filePath));
      await closeMessage(tester);
    });
  });

  testWidgets('deleting a finished download but keeping its file takes only the row away', (tester) async {
    await tester.runAsync(() async {
      final c = await tab();
      final song = finished('Keep the file');
      await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
      final deleting = c.delete([song]);
      await settle(tester);
      await tester.tap(find.textContaining('Also delete file')); // on by default: off keeps the file
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last);
      await settle(tester);
      expect(await deleting, isTrue);
      expect(h.service.tasks, isEmpty);
      expect(File(song.filePath).existsSync(), isTrue);
      expect(videos.stopped, isEmpty);
      await closeMessage(tester);
    });
  });

  testWidgets('a song whose file is gone says so instead of playing', (tester) async {
    await tester.runAsync(() async {
      final c = await tab();
      final gone = finished('Gone song', onPhone: false);
      await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
      await c.open(gone);
      await settle(tester);
      expect(find.text('File missing'), findsOneWidget);
      expect(AudioPlayerService.to.queue, isEmpty);
      await closeMessage(tester);
    });
  });

  test('playing a downloaded song queues only the downloaded songs still on the phone', () async {
    final c = await tab();
    finished('Gone song', onPhone: false);
    final second = finished('Second');
    finished('Third');
    await c.open(second);
    final audio = AudioPlayerService.to;
    expect(audio.queue.map((t) => t.title), ['Second', 'Third']);
    expect(audio.queue[audio.player.currentIndex!].title, 'Second');
    expect(phone.player!.uris.every((u) => File(Uri.parse(u).toFilePath()).existsSync()), isTrue);
  });

  test('tapping a downloading row pauses it, tapping again finishes it', () async {
    final c = await tab();
    final site = FileServer(6 * 1024 * 1024, bytesPerSecond: 2 * 1024 * 1024);
    await site.start();
    addTearDown(site.stop);
    final t = await h.service.enqueueDirect(url: site.url.toString(), fileName: 'Movie.mp4');
    await DownloadHarness.until(() => t.receivedBytes.value > 0, what: 'bytes to arrive');
    c.toggle(t);
    await DownloadHarness.status(t, DownloadStatus.paused);
    final kept = t.receivedBytes.value;
    c.toggle(t);
    await DownloadHarness.status(t, DownloadStatus.completed, limit: const Duration(seconds: 20));
    expect(kept, greaterThan(0));
    expect(File(t.filePath).lengthSync(), 6 * 1024 * 1024);
    expect(c.completed, [t]);
    expect(c.active, isEmpty);
  });
}
