import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/modules/video_player/controllers/video_playback_controller.dart';
import 'package:toomu/app/modules/video_player/views/player_tap_area.dart';
import 'package:toomu/app/modules/video_player/views/video_player_view.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';
import 'package:toomu/app/services/watch_together_service.dart';

import 'support/temp_storage.dart';

/// Press and hold the video: 2x until the finger lets go, as in YouTube.
class _Player extends VideoPlaybackController {
  final speeds = <double>[];
  final seeks = <Duration>[];

  @override
  void setSpeed(double v) {
    speeds.add(v);
    rate.value = v;
  }

  @override
  void previewSeek(Duration d) {
    seeks.add(d);
    seekPreview.value = d;
  }

  @override
  void seekTo(Duration d) => seekPreview.value = null;

  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  // ignore: must_call_super
  void onClose() {}
}

void main() {
  late Directory dir;
  var n = 0;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  Future<_Player> open(WidgetTester tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(800, 400);
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('hold_${n++}', dir)));
      Get.put(SettingsService().init());
      Get.put(VideoSessionService()).items.add(const VideoItem(uri: 'file:///v/a.mp4', title: 'A video'));
    });
    addTearDown(Get.reset);
    final c = _Player();
    Get.put<VideoPlaybackController>(c);
    c
      ..exiting.value = true // no video surface in a test
      ..playing.value = true
      ..duration.value = const Duration(minutes: 10)
      ..position.value = const Duration(minutes: 5)
      ..controlsVisible.value = false;
    await tester.pumpWidget(const GetMaterialApp(home: VideoPlayerView()));
    await tester.pump();
    return c;
  }

  const spot = Offset(200, 130);
  const long = Duration(milliseconds: 600);
  final chip = find.text('2x');

  Future<void> settle(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 4)); // the controls' and feedback timers
    await tester.pump();
  }

  testWidgets('holding the video plays it at 2x and says so; letting go goes back to normal', (tester) async {
    final c = await open(tester);
    final g = await tester.startGesture(spot);
    await tester.pump(const Duration(milliseconds: 200));
    expect(c.speeds, isEmpty, reason: 'a tap is not a hold');
    await tester.pump(long);
    expect(c.speeds, [2.0]);
    expect(chip, findsOneWidget);
    expect(tester.getCenter(chip).dy, lessThan(100), reason: 'at the top, clear of the picture');
    await tester.pump(const Duration(seconds: 5));
    expect(chip, findsOneWidget, reason: 'for as long as the finger stays');
    await g.up();
    await tester.pump();
    expect(c.speeds, [2.0, 1.0]);
    expect(chip, findsNothing);
    expect(c.controlsVisible.value, isFalse, reason: 'the end of a hold is not a tap');
    await settle(tester);
  });

  testWidgets('a video playing at 1.5x goes back to 1.5x, not to normal', (tester) async {
    final c = await open(tester)
      ..rate.value = 1.5;
    final g = await tester.startGesture(spot);
    await tester.pump(long);
    await g.up();
    expect(c.speeds, [2.0, 1.5]);
    await settle(tester);
  });

  testWidgets('already at 2x or faster, a hold does not slow it down', (tester) async {
    final c = await open(tester)
      ..rate.value = 3;
    final g = await tester.startGesture(spot);
    await tester.pump(long);
    await g.up();
    expect(c.speeds, isEmpty);
    await settle(tester);
  });

  testWidgets('controls showing: a hold hides them so the picture is clear', (tester) async {
    final c = await open(tester)
      ..controlsVisible.value = true;
    await tester.pump(const Duration(milliseconds: 200));
    final g = await tester.startGesture(spot);
    await tester.pump(long);
    expect(c.controlsVisible.value, isFalse);
    expect(c.speeds, [2.0]);
    await g.up();
    await settle(tester);
  });

  testWidgets('moving the finger during a hold neither seeks nor changes brightness', (tester) async {
    final c = await open(tester);
    final g = await tester.startGesture(spot);
    await tester.pump(long);
    await g.moveBy(const Offset(200, 0));
    await tester.pump();
    await g.moveBy(const Offset(0, 100));
    await tester.pump();
    expect(c.seeks, isEmpty);
    expect(c.feedback.value, isNull);
    expect(c.speeds, [2.0], reason: 'still held');
    await g.up();
    expect(c.speeds, [2.0, 1.0]);
    await settle(tester);
  });

  testWidgets('a swipe still seeks and never speeds up, even when it goes on for long', (tester) async {
    final c = await open(tester);
    final g = await tester.startGesture(spot);
    for (var i = 0; i < 12; i++) {
      await g.moveBy(const Offset(25, 0));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await g.up();
    expect(c.seeks, isNotEmpty);
    expect(c.speeds, isEmpty);
    await settle(tester);
  });

  testWidgets('two fingers resting before a pinch do not speed up', (tester) async {
    final c = await open(tester);
    final a = await tester.startGesture(spot, pointer: 11);
    await tester.pump(const Duration(milliseconds: 50));
    final b = await tester.startGesture(const Offset(500, 130), pointer: 12);
    await tester.pump(long);
    expect(c.speeds, isEmpty);
    await a.moveBy(const Offset(-60, 0));
    await b.moveBy(const Offset(120, 0));
    await tester.pump();
    await b.moveBy(const Offset(60, 0));
    await tester.pump();
    expect(c.zoom.value, greaterThan(1), reason: 'the pinch still zooms');
    await a.up();
    await b.up();
    await settle(tester);
  });

  testWidgets('a second finger during a hold does not seek or leave the video stuck at 2x', (tester) async {
    final c = await open(tester);
    final a = await tester.startGesture(spot, pointer: 21);
    await tester.pump(long);
    final b = await tester.startGesture(const Offset(500, 130), pointer: 22);
    await b.moveBy(const Offset(100, 0));
    await tester.pump();
    await b.moveBy(const Offset(100, 0));
    await tester.pump();
    expect(c.seeks, isEmpty);
    await a.up();
    await tester.pump();
    expect(c.speeds, [2.0, 1.0]);
    await b.moveBy(const Offset(-150, 0));
    await tester.pump();
    expect(c.seeks, isEmpty, reason: 'the leftover finger does not jump the video either');
    await b.up();
    await settle(tester);
  });

  testWidgets('paused: a hold does nothing, and a finger that rests first can still swipe to seek', (tester) async {
    final c = await open(tester)
      ..playing.value = false;
    final g = await tester.startGesture(spot);
    await tester.pump(long);
    expect(c.speeds, isEmpty);
    for (var i = 0; i < 4; i++) {
      await g.moveBy(const Offset(30, 0));
      await tester.pump();
    }
    expect(c.seeks, isNotEmpty);
    await g.up();
    await settle(tester);
  });

  testWidgets('locked: a hold does not speed up; a slow press still shows the unlock button', (tester) async {
    final c = await open(tester)
      ..locked.value = true;
    final g = await tester.startGesture(spot);
    await tester.pump(long);
    await g.up();
    expect(c.speeds, isEmpty);
    expect(c.controlsVisible.value, isTrue);
    await settle(tester);
  });

  testWidgets('in a Watch together room a hold does not speed the video up for everyone', (tester) async {
    final c = await open(tester);
    WatchTogetherService.to.role.value = TogetherRole.host;
    final g = await tester.startGesture(spot);
    await tester.pump(long);
    await g.up();
    expect(c.speeds, isEmpty);
    WatchTogetherService.to.role.value = TogetherRole.none;
    await settle(tester);
  });

  testWidgets('a call or Home during a hold: the video is not left at 2x', (tester) async {
    final c = await open(tester);
    final g = await tester.startGesture(spot);
    await tester.pump(long);
    c.didChangeAppLifecycleState(AppLifecycleState.inactive);
    expect(c.speeds, [2.0, 1.0]);
    await g.cancel();
    await tester.pump();
    expect(c.speeds, [2.0, 1.0], reason: 'once');
    expect(chip, findsNothing);
    await settle(tester);
  });

  testWidgets('the system taking the touch away (a notification pulled down) ends the hold', (tester) async {
    final c = await open(tester);
    final g = await tester.startGesture(spot);
    await tester.pump(long);
    await g.cancel();
    await tester.pump();
    expect(c.speeds, [2.0, 1.0]);
    await settle(tester);
  });

  testWidgets('the player area going away mid-hold: ending it from the player is enough', (tester) async {
    final c = await open(tester);
    final g = await tester.startGesture(spot);
    await tester.pump(long);
    c.inPip.value = true;
    c.endHold();
    await tester.pump();
    expect(find.byType(PlayerTapArea), findsNothing);
    expect(c.speeds, [2.0, 1.0]);
    await g.up();
    await tester.pump();
    expect(tester.takeException(), isNull);
    await settle(tester);
  });
}
