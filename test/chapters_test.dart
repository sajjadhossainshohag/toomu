import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/core/utils/chapters.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/modules/video_player/controllers/video_playback_controller.dart';
import 'package:toomu/app/modules/video_player/views/video_player_view.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';

import 'support/temp_storage.dart';

class _FakePlayback extends VideoPlaybackController {
  final seeks = <Duration>[];

  @override
  void seekTo(Duration d) => seeks.add(d);

  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  // ignore: must_call_super
  void onClose() {}
}

void main() {
  group('chapters from a YouTube description', () {
    test('timestamps at the start or end of lines, with any separator, become chapters', () {
      const d = 'My trip!\n\nChapters:\n0:00 Intro\n1:15 - Packing\n(4:30) The flight\nLanding — 12:05\n'
          '1:02:03 Back home\n\nThanks for watching';
      expect(Chapters.fromDescription(d), [
        (start: Duration.zero, title: 'Intro'),
        (start: const Duration(minutes: 1, seconds: 15), title: 'Packing'),
        (start: const Duration(minutes: 4, seconds: 30), title: 'The flight'),
        (start: const Duration(minutes: 12, seconds: 5), title: 'Landing'),
        (start: const Duration(hours: 1, minutes: 2, seconds: 3), title: 'Back home'),
      ]);
    });

    test("YouTube's rules: from 0:00, at least three, each 10 s or longer", () {
      expect(Chapters.fromDescription('0:30 a\n1:00 b\n2:00 c'), isEmpty, reason: 'no 0:00');
      expect(Chapters.fromDescription('0:00 a\n1:00 b'), isEmpty, reason: 'only two');
      expect(Chapters.fromDescription('0:00 a\n0:05 b\n1:00 c'), isEmpty, reason: 'a 5 s chapter');
    });

    test('a timestamp mentioned before the list, or a second list after it, is left out', () {
      const d = 'Best part at 3:10!\n0:00 Start\n2:00 Middle\n3:10 End\n\nBloopers\n0:00 one\n0:20 two';
      expect(Chapters.fromDescription(d).map((c) => c.title), ['Start', 'Middle', 'End']);
    });

    test('a chapter past the end of the video is dropped', () {
      expect(
        Chapters.fromDescription('0:00 a\n1:00 b\n2:00 c\n9:00 d', duration: const Duration(minutes: 5)).length,
        3,
      );
    });
  });

  test('the playing chapter is the last one started', () {
    final list = Chapters.fromDescription('0:00 a\n1:00 b\n2:00 c');
    expect(Chapters.indexAt(list, const Duration(seconds: 59)), 0);
    expect(Chapters.indexAt(list, const Duration(minutes: 1)), 1);
    expect(Chapters.indexAt(list, const Duration(hours: 1)), 2);
    expect(Chapters.indexAt(const [], Duration.zero), -1);
  });

  testWidgets('the player shows the playing chapter, and picking one from the list jumps there', (tester) async {
    final dir = await tester.runAsync(useTempStorageDir);
    addTearDown(() => deleteTempStorageDir(dir!));
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('chapters_main', dir!)));
      Get.put(SettingsService().init());
      Get.put(VideoSessionService())
          .items
          .add(const VideoItem(uri: 'https://v/a.mp4', title: 'A video', remoteKey: 'yt:abcdefghijk'));
    });
    addTearDown(Get.reset);
    final c = Get.put<VideoPlaybackController>(_FakePlayback()) as _FakePlayback;
    c
      ..exiting.value = true
      ..controlsVisible.value = true
      ..duration.value = const Duration(minutes: 5)
      ..position.value = const Duration(minutes: 1, seconds: 30);
    c.offerChapters('abcdefghijk', Chapters.fromDescription('0:00 Intro\n1:00 Recipe\n3:00 Tasting'));
    c.offerChapters('someoneelse', Chapters.fromDescription('0:00 x\n1:00 y\n2:00 z'));
    await tester.pumpWidget(const GetMaterialApp(home: VideoPlayerView()));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Recipe'), findsOneWidget);

    await tester.tap(find.text('Recipe'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tasting'));
    await tester.pumpAndSettle();
    expect(c.seeks, [const Duration(minutes: 3)]);
  });
}
