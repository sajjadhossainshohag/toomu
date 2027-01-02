import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:toomu/app/data/models/track.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/services/audio_player_service.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';
import 'package:toomu/app/widgets/mini_player.dart';

import 'support/fake_just_audio.dart';
import 'support/temp_storage.dart';

/// The now-playing bar above the tabs: a song from the music player, or a video playing in the background.
void main() {
  late Directory dir;
  var n = 0;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  Future<(AudioPlayerService, VideoSessionService)> app(WidgetTester tester) async {
    late AudioPlayerService audio;
    await tester.runAsync(() async {
      JustAudioPlatform.instance = FakeJustAudio();
      Get.testMode = true;
      Get.put(StorageService(await tempBox('mp_${n++}', dir)));
      Get.put(StorageService(await tempBox('mp_${n++}', dir)), tag: StorageService.positionsBox);
      Get.put(StorageService(await tempBox('mp_${n++}', dir)), tag: StorageService.queueBox);
      Get.put(SettingsService().init());
      audio = Get.put(AudioPlayerService());
    });
    final video = Get.put(VideoSessionService());
    addTearDown(() async {
      await tester.runAsync(() async {
        if (audio.hasPlayer) await audio.player.dispose();
      });
      Get.reset();
    });
    await tester.pumpWidget(const GetMaterialApp(home: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: MiniPlayer()))));
    return (audio, video);
  }

  testWidgets('nothing playing: no bar', (tester) async {
    await app(tester);
    expect(find.byType(GestureDetector), findsNothing);
  });

  testWidgets('a video playing in the background shows the next video when its playlist moves on', (tester) async {
    final (_, video) = await app(tester);
    video.items.assignAll([VideoItem.file('/m/Episode 1.mp4'), VideoItem.file('/m/Episode 2.mp4')]);
    video.inBackground.value = true;
    await tester.pump();
    expect(find.text('Episode 1'), findsOneWidget);
    video.index.value = 1; // the first one ended
    await tester.pump();
    expect(find.text('Episode 2'), findsOneWidget);
    expect(find.text('Episode 1'), findsNothing);
  });

  testWidgets('the progress line draws a frame only when it moves a pixel, not 10 times a second', (tester) async {
    final (audio, _) = await app(tester);
    audio.queue.add(const Track(id: 't', title: 'A podcast', uri: 'file:///m/a.mp3'));
    audio.currentIndex.value = 0;
    audio.duration.value = const Duration(hours: 1);
    await tester.pumpAndSettle();

    var frames = 0;
    // 10 s on a 2400 px line: it moves 6 or 7 px.
    for (var ms = 100; ms <= 10000; ms += 100) {
      audio.position.value = Duration(milliseconds: ms);
      await tester.idle();
      if (tester.binding.hasScheduledFrame) frames++;
      await tester.pump();
    }
    expect(frames, inInclusiveRange(4, 10), reason: 'each frame blurs the bottom bar again');

    audio.position.value = const Duration(minutes: 30);
    await tester.pump();
    final line = tester.widget<FractionallySizedBox>(find.byType(FractionallySizedBox));
    expect(line.widthFactor, closeTo(0.5, 0.001));
  });

  testWidgets('a song shows its title, and the next song’s once it changes', (tester) async {
    final (audio, _) = await app(tester);
    final dir2 = Directory('${dir.path}/songs')..createSync(recursive: true);
    Track song(String title) {
      final f = File('${dir2.path}/$title.mp3')..writeAsStringSync('x');
      return Track(id: title, title: title, uri: Uri.file(f.path).toString(), path: f.path);
    }

    await tester.runAsync(() async {
      await audio.playTracks([song('First'), song('Second')], index: 0);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(find.text('First'), findsOneWidget);
    await tester.runAsync(() async {
      await audio.next();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(find.text('Second'), findsOneWidget);
  });
}
