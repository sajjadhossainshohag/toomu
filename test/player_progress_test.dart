import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/core/utils/chapters.dart';
import 'package:toomu/app/data/models/track.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/modules/player/controllers/player_controller.dart';
import 'package:toomu/app/modules/player/views/player_view.dart';
import 'package:toomu/app/modules/video_player/controllers/video_playback_controller.dart';
import 'package:toomu/app/modules/video_player/views/video_player_view.dart';
import 'package:toomu/app/services/audio_player_service.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';

import 'support/temp_storage.dart';

class _FakePlayback extends VideoPlaybackController {
  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  // ignore: must_call_super
  void onClose() {}
}

/// The widgets built again while [run] runs (Flutter's own rebuild hook, as DevTools uses).
Future<List<Element>> rebuiltDuring(Future<void> Function() run) async {
  final rebuilt = <Element>[];
  debugOnRebuildDirtyWidget = (e, _) => rebuilt.add(e);
  try {
    await run();
  } finally {
    debugOnRebuildDirtyWidget = null;
  }
  return rebuilt;
}

/// [e] is [key]'s widget or inside it.
bool inside(Element e, Key key) {
  if (e.widget.key == key) return true;
  var found = false;
  e.visitAncestorElements((a) {
    found = a.widget.key == key;
    return !found;
  });
  return found;
}

void main() {
  late Directory dir;
  var n = 0;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  Future<_FakePlayback> openVideo(WidgetTester tester) async {
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('progress_${n++}', dir)));
      Get.put(SettingsService().init());
      Get.put(VideoSessionService()).items.add(const VideoItem(uri: 'file:///v/a.mp4', title: 'A video'));
    });
    addTearDown(Get.reset);
    // No video surface in a test: the "closing" state draws none.
    final c = Get.put<VideoPlaybackController>(_FakePlayback())
      ..exiting.value = true
      ..controlsVisible.value = true
      ..duration.value = const Duration(minutes: 20)
      ..position.value = const Duration(seconds: 30);
    c.chapters.assignAll(<Chapter>[
      (start: Duration.zero, title: 'Intro', thumb: null),
      (start: const Duration(minutes: 5), title: 'Middle', thumb: null),
      (start: const Duration(minutes: 15), title: 'End', thumb: null),
    ]);
    await tester.pumpWidget(const MaterialApp(home: VideoPlayerView()));
    await tester.pump();
    return c as _FakePlayback;
  }

  testWidgets('a position update builds only the seek bar again, not the controls or the video around it',
      (tester) async {
    final c = await openVideo(tester);
    expect(find.byKey(VideoPlayerView.progressKey), findsOneWidget);

    final rebuilt = await rebuiltDuring(() async {
      for (var ms = 30100; ms < 31000; ms += 100) {
        c.position.value = Duration(milliseconds: ms);
        await tester.pump();
      }
    });
    expect(rebuilt, isNotEmpty, reason: 'the bar follows the position');
    final outside = rebuilt.where((e) => !inside(e, VideoPlayerView.progressKey)).map((e) => e.widget);
    expect(outside, isEmpty, reason: 'same second, same chapter: only the bar is built again');
    expect(find.text('00:30'), findsOneWidget);
  });

  testWidgets('the time is built again when its second changes, the chapter title when the chapter does',
      (tester) async {
    final c = await openVideo(tester);
    var rebuilt = await rebuiltDuring(() async {
      c.position.value = const Duration(seconds: 31);
      await tester.pump();
    });
    expect(find.text('00:31'), findsOneWidget);
    expect(
      rebuilt.where((e) => !inside(e, VideoPlayerView.progressKey) && !inside(e, VideoPlayerView.timeKey)),
      isEmpty,
    );

    expect(find.text('Intro'), findsOneWidget);
    rebuilt = await rebuiltDuring(() async {
      c.position.value = const Duration(minutes: 5, seconds: 1);
      await tester.pump();
    });
    expect(find.text('Middle'), findsOneWidget);
    expect(rebuilt.map((e) => e.widget).whereType<VideoPlayerView>(), isEmpty);
  });

  /// A 15 s clip at 0:05, paused, the controls up: short enough that the bar glides between reports.
  Future<_FakePlayback> openClip(WidgetTester tester) async {
    final c = await openVideo(tester);
    c.chapters.clear();
    c
      ..duration.value = const Duration(seconds: 15)
      ..position.value = const Duration(seconds: 5);
    await tester.pump();
    return c;
  }

  double barMs(WidgetTester tester) => tester.widget<Slider>(find.byType(Slider)).value;

  testWidgets('a short clip played again after a pause does not jump a second ahead', (tester) async {
    final c = await openClip(tester);
    await tester.pump(const Duration(seconds: 5)); // paused a while: no report, no frame
    c.playing.value = true;
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump(const Duration(milliseconds: 20));
    expect(barMs(tester), lessThan(5100), reason: 'about 40 ms of play, not the second the pause lasted past');
    c.playing.value = false;
    await tester.pump();
  });

  testWidgets('a short clip paused between reports shows where it stopped, not where the glide was', (tester) async {
    final c = await openClip(tester);
    c.playing.value = true;
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(barMs(tester), greaterThan(5000), reason: 'it glides while playing');
    c.playing.value = false; // the player stopped at its last report
    await tester.pump();
    expect(barMs(tester), 5000);
  });

  test('a long video is not redrawn between position reports; a short clip glides a pixel at a time', () {
    // 20 minutes on a 1000 px track: a report (0.1 s) moves the bar 0.08 px.
    expect(SeekGlide.every(total: const Duration(minutes: 20), trackPixels: 1000, rate: 1), isNull);
    // 15 s on 1000 px: one pixel every 15 ms.
    expect(
      SeekGlide.every(total: const Duration(seconds: 15), trackPixels: 1000, rate: 1),
      const Duration(milliseconds: 15),
    );
    // Never faster than a 120 Hz screen draws.
    expect(
      SeekGlide.every(total: const Duration(seconds: 3), trackPixels: 1000, rate: 2),
      const Duration(microseconds: 8333),
    );
    expect(SeekGlide.every(total: Duration.zero, trackPixels: 1000, rate: 1), isNull);
  });

  testWidgets('music player: a position update builds the bar again, the time only when its second changes',
      (tester) async {
    tester.view
      ..devicePixelRatio = 3
      ..physicalSize = const Size(1080, 2400); // a phone, upright
    addTearDown(tester.view.reset);
    late AudioPlayerService audio;
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('music_${n++}', dir)));
      Get.put(StorageService(await tempBox('music_queue_${n++}', dir)), tag: StorageService.queueBox);
      Get.put(StorageService(await tempBox('music_place_${n++}', dir)), tag: StorageService.queuePlaceBox);
      audio = Get.put(AudioPlayerService().init());
    });
    addTearDown(Get.reset);
    audio.queue.add(const Track(id: 't1', title: 'A song', uri: 'file:///m/a.mp3'));
    audio.currentIndex.value = 0;
    audio.duration.value = const Duration(minutes: 3);
    Get.put(PlayerController());
    await tester.pumpWidget(const MaterialApp(home: PlayerView()));
    await tester.pump();

    final time = find.byKey(PlayerView.timeKey);
    expect(time, findsOneWidget);
    audio.duration.value = const Duration(hours: 2); // a long mix: a report moves the bar 0.015 px
    await tester.pump();
    final still = await rebuiltDuring(() async {
      for (var ms = 100; ms < 900; ms += 100) {
        audio.position.value = Duration(milliseconds: ms);
        await tester.pump();
      }
    });
    expect(still, isEmpty, reason: 'nothing on the screen moved');
    audio.position.value = const Duration(hours: 1);
    await tester.pump();
    expect(barMs(tester), closeTo(3600000, 7200));
    audio
      ..position.value = Duration.zero
      ..duration.value = const Duration(minutes: 3);
    await tester.pump();

    var rebuilt = await rebuiltDuring(() async {
      for (var ms = 100; ms < 1000; ms += 100) {
        audio.position.value = Duration(milliseconds: ms);
        await tester.pump();
      }
    });
    expect(rebuilt, isNotEmpty);
    expect(rebuilt.where((e) => inside(e, PlayerView.timeKey)), isEmpty);
    expect(rebuilt.map((e) => e.widget).whereType<PlayerView>(), isEmpty);

    rebuilt = await rebuiltDuring(() async {
      audio.position.value = const Duration(seconds: 1);
      await tester.pump();
    });
    expect(rebuilt.where((e) => inside(e, PlayerView.timeKey)), isNotEmpty);
    expect(find.text('00:01'), findsOneWidget);
  });
}
