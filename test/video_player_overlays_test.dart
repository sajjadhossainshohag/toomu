import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/modules/video_player/controllers/video_playback_controller.dart';
import 'package:toomu/app/modules/video_player/views/player_menu_sheet.dart';
import 'package:toomu/app/modules/video_player/views/video_player_view.dart';
import 'package:media_kit/media_kit.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';

import 'support/temp_storage.dart';

class _FakePlayback extends VideoPlaybackController {
  final seeks = <int>[];
  final did = <String>[];

  @override
  void seekBy(int seconds) => seeks.add(seconds);

  @override
  Future<void> pickQuality() async => did.add('quality');
  @override
  Future<void> pickSpeed() async => did.add('speed');
  @override
  Future<void> pickSubtitle() async => did.add('subtitles');
  @override
  Future<void> pickAudioTrack() async => did.add('audio track');
  @override
  void toggleAudioOnly() => did.add('audio only');
  @override
  void toggleBackgroundPlay() => did.add('background play');
  @override
  Future<void> enterPip() async => did.add('pip');
  @override
  Future<void> watchTogether() async => did.add('watch together');
  @override
  Future<void> playOnTv() async => did.add('tv');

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

  Future<_FakePlayback> open(WidgetTester tester) async {
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('overlays_${n++}', dir)));
      Get.put(SettingsService().init());
      Get.put(VideoSessionService()).items.add(const VideoItem(uri: 'file:///v/a.mp4', title: 'A video'));
    });
    addTearDown(Get.reset);
    // No video surface in a test: the "closing" state draws none.
    final c = Get.put<VideoPlaybackController>(_FakePlayback())..exiting.value = true;
    await tester.pumpWidget(const MaterialApp(home: VideoPlayerView()));
    return c as _FakePlayback;
  }

  testWidgets('the top bar fits a narrow phone: no "right overflowed by 7.6 pixels" with 1080p60 and picture-in-picture',
      (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(337, 760); // the phone in the report, upright
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('overlays_${n++}', dir)));
      Get.put(SettingsService().init());
      Get.put(VideoSessionService()).items.add(const VideoItem(
            uri: 'https://v/1080.mp4',
            title: 'All of Science Explained in like 10 minutes',
            qualities: [
              StreamQuality(label: '1080p60', quality: 1080, videoUri: 'https://v/1080.mp4', width: 1920, height: 1080),
            ],
          ));
    });
    addTearDown(Get.reset);
    Get.put<VideoPlaybackController>(_FakePlayback())
      ..exiting.value = true
      ..pipSupported.value = true
      ..controlsVisible.value = true;
    await tester.pumpWidget(const MaterialApp(home: VideoPlayerView()));
    await tester.pump();
    expect(tester.takeException(), isNull);
    final more = tester.getRect(find.byTooltip('More'));
    expect(more.right, lessThanOrEqualTo(337), reason: 'the last button is on screen');
    expect(more.top, lessThan(80), reason: 'the buttons stay at the top, not in the middle of the video');
  });

  Future<void> openWide(WidgetTester tester, Size size, {double textScale = 1, bool private = false}) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('overlays_${n++}', dir)));
      Get.put(SettingsService().init());
      Get.put(VideoSessionService())
        ..items.add(
          const VideoItem(
            uri: 'https://v/1080.mp4',
            title: 'All of Science Explained in like 10 minutes',
            qualities: [
              StreamQuality(label: '1080p60', quality: 1080, videoUri: 'https://v/1080.mp4', width: 1920, height: 1080),
            ],
          ),
        )
        ..private = private;
    });
    addTearDown(Get.reset);
    Get.put<VideoPlaybackController>(_FakePlayback())
      ..exiting.value = true
      ..pipSupported.value = true
      ..controlsVisible.value = true
      ..rate.value = 1.75;
    await tester.pumpWidget(
      GetMaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: const VideoPlayerView(),
      ),
    );
    await tester.pump();
  }

  _FakePlayback playback() => Get.find<VideoPlaybackController>() as _FakePlayback;

  /// The bar's moved buttons, by their old tooltips.
  const moved = ['Background play', 'Play on TV', 'Watch together', 'Audio'];

  testWidgets('the top bar shows only the daily buttons and the rest are in the ⋮ sheet', (tester) async {
    await openWide(tester, const Size(360, 640));
    expect(tester.takeException(), isNull);
    for (final t in ['Back', 'Picture-in-picture', 'More']) {
      expect(find.byTooltip(t), findsOneWidget, reason: t);
    }
    for (final t in moved) {
      expect(find.byTooltip(t), findsNothing, reason: '$t is in the ⋮ sheet now');
    }
    expect(find.byTooltip('Subtitles'), findsNothing, reason: 'no CC button for a video without subtitles');
    // Quality stays on top, as a "1080p" button beside CC, like the old player.
    expect(find.byTooltip('Quality'), findsOneWidget, reason: 'the quality is in the top bar');
    expect(find.descendant(of: find.byTooltip('Quality'), matching: find.text('1080p')), findsOneWidget);
    expect(tester.getRect(find.byTooltip('Quality')).top, lessThan(80), reason: 'at the top');
    expect(find.text('1.75x'), findsNothing, reason: 'speed is in the sheet');
    // Rotate is still on the video, in the bottom row beside the aspect button.
    expect(tester.getRect(find.byTooltip('Rotate')).top, greaterThan(320));

    // Every top bar button is a full 48 dp tap target.
    for (final t in ['Back', 'Picture-in-picture', 'More']) {
      final r = tester.getRect(find.byTooltip(t));
      expect(r.width, greaterThanOrEqualTo(48), reason: t);
      expect(r.height, greaterThanOrEqualTo(48), reason: t);
    }

    playback().subtitleTracks.add(SubtitleTrack('1', 'English', 'en'));
    await tester.pump();
    expect(find.byTooltip('Subtitles'), findsOneWidget, reason: 'the video has subtitles: CC in the bar');

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    final rows = ['Quality', 'Playback speed', 'Subtitles', 'Audio only', 'Background play', 'Watch together', 'Play on TV'];
    for (final r in rows) {
      expect(find.text(r), findsOneWidget, reason: r);
    }
    final tops = [for (final r in rows) tester.getTopLeft(find.text(r)).dy];
    expect(tops, orderedEquals([...tops]..sort()), reason: 'most used first, in this order');
    final inSheet = find.byType(PlayerMenuSheet);
    expect(find.descendant(of: inSheet, matching: find.text('1080p')), findsOneWidget,
        reason: 'the quality row shows the current one');
    expect(find.text('1.75x'), findsOneWidget);
    expect(find.text('Off'), findsWidgets, reason: 'subtitles and audio only are off');
    expect(find.text('Picture-in-picture'), findsNothing, reason: 'it has its own button');
    expect(find.text('Audio track'), findsNothing, reason: 'one audio track: nothing to pick');
  });

  testWidgets('values and arrows in the ⋮ sheet line up at the right edge, not mid-row', (tester) async {
    await openWide(tester, const Size(360, 640));
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    final sheet = tester.getRect(find.byType(PlayerMenuSheet));
    final arrows = [for (final e in find.byIcon(Icons.chevron_right_rounded).evaluate()) tester.getRect(find.byWidget(e.widget))];
    expect(arrows, hasLength(greaterThanOrEqualTo(6)));
    for (final a in arrows) {
      expect(a.right, moreOrLessEquals(arrows.first.right, epsilon: 0.5), reason: 'every arrow in one column');
      expect(sheet.right - a.right, lessThan(40), reason: 'at the right edge');
    }
    for (final v in ['1080p', '1.75x']) {
      final r = tester.getRect(find.descendant(of: find.byType(PlayerMenuSheet), matching: find.text(v)));
      expect(arrows.first.left - r.right, lessThan(16), reason: '$v sits just before its arrow');
    }
  });

  testWidgets('Quality, Playback speed and Subtitles are the ⋮ sheet\'s top group, the rest below a divider', (
    tester,
  ) async {
    await openWide(tester, const Size(360, 640));
    final groups = {for (final e in playback().menuEntries) e.label: e.group};
    expect(groups['Quality'], 0);
    expect(groups['Playback speed'], 0);
    expect(groups['Subtitles'], 0);
    for (final r in ['Audio only', 'Background play', 'Watch together', 'Play on TV']) {
      expect(groups[r], greaterThan(0), reason: r);
    }
  });

  testWidgets('each moved action is reachable from the ⋮ sheet', (tester) async {
    await openWide(tester, const Size(360, 640));
    playback().audioTracks.addAll([AudioTrack('1', 'Hindi', 'hi'), AudioTrack('2', 'English', 'en')]);
    playback().audioTrack.value = AudioTrack('1', 'Hindi', 'hi');
    final expected = {
      'Quality': 'quality',
      'Playback speed': 'speed',
      'Subtitles': 'subtitles',
      'Audio track': 'audio track',
      'Audio only': 'audio only',
      'Background play': 'background play',
      'Watch together': 'watch together',
      'Play on TV': 'tv',
    };
    for (final MapEntry(key: row, value: action) in expected.entries) {
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      if (row == 'Audio track') expect(find.text('Hindi • HI'), findsOneWidget, reason: 'the track playing now');
      await tester.ensureVisible(find.text(row));
      await tester.tap(find.text(row));
      await tester.pumpAndSettle();
      expect(playback().did.last, action, reason: row);
      expect(find.text('Playback speed'), findsNothing, reason: 'the sheet closed');
    }
    await tester.tap(find.byTooltip('Picture-in-picture'));
    expect(playback().did.last, 'pip');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('leaving the app with a sheet open shows only the video in picture-in-picture, not the sheet', (
    tester,
  ) async {
    await openWide(tester, const Size(360, 640));
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    expect(find.text('Playback speed'), findsOneWidget);
    await playback().pipChanged(true);
    await tester.pumpAndSettle();
    expect(find.text('Playback speed'), findsNothing, reason: 'the PiP window showed the open Comments sheet');
    expect(find.byType(VideoPlayerView), findsOneWidget, reason: 'the player itself stays');
  });

  testWidgets('the controls stay up while the ⋮ sheet is open and hide again after it closes', (tester) async {
    await openWide(tester, const Size(360, 640));
    final c = playback()
      ..playing.value = true // paused, the controls stay up anyway
      ..showControls();
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 10));
    expect(c.controlsVisible.value, isTrue, reason: 'the auto-hide waits while the sheet is open');
    Get.back<void>();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    expect(c.controlsVisible.value, isFalse);
  });

  testWidgets('the private folder\'s player has no Watch together or Play on TV, in the bar or the ⋮ sheet', (
    tester,
  ) async {
    await openWide(tester, const Size(360, 640), private: true);
    expect(find.byTooltip('Watch together'), findsNothing);
    expect(find.byTooltip('Play on TV'), findsNothing);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    expect(find.text('Playback speed'), findsOneWidget);
    expect(find.text('Watch together'), findsNothing);
    expect(find.text('Play on TV'), findsNothing);
  });

  testWidgets('no picture-in-picture button where picture-in-picture isn\'t available', (tester) async {
    await openWide(tester, const Size(360, 640));
    playback().pipSupported.value = false;
    await tester.pump();
    expect(find.byTooltip('Picture-in-picture'), findsNothing);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    expect(find.text('Picture-in-picture'), findsNothing);
  });

  testWidgets('no overflow at text scale 2.0, upright and in landscape, in the bar or the ⋮ sheet', (tester) async {
    for (final size in const [Size(320, 568), Size(360, 640), Size(640, 360), Size(800, 360)]) {
      await openWide(tester, size, textScale: 2);
      playback().subtitleTracks.add(SubtitleTrack('1', 'A very long subtitle track name indeed', 'en'));
      playback().subtitleTrack.value = playback().subtitleTracks.first;
      await tester.pump();
      expect(tester.takeException(), isNull, reason: '$size bar');
      expect(tester.getRect(find.byTooltip('More')).right, lessThanOrEqualTo(size.width));
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '$size sheet');
      expect(find.text('Quality'), findsOneWidget);
      Get.back<void>();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      Get.reset();
    }
  });

  testWidgets('full screen on a wide window: the ⋮ sheet stays phone-wide, in the middle', (tester) async {
    await openWide(tester, const Size(1280, 800));
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    final rows = tester.getRect(find.text('Playback speed'));
    expect(rows.left, greaterThan((1280 - PlayerMenuSheet.maxWidth) / 2 - 1));
    expect(rows.right, lessThan((1280 + PlayerMenuSheet.maxWidth) / 2 + 1));
  });

  int paintOrder(WidgetTester tester, Finder f) => tester.allElements.toList().indexOf(f.evaluate().single);

  testWidgets('a loader shows while buffering, even with the controls up', (tester) async {
    final c = await open(tester);
    c
      ..playing.value = true
      ..buffering.value = true
      ..controlsVisible.value = true;
    await tester.pump();

    final loader = find.byType(CircularProgressIndicator);
    expect(loader, findsOneWidget);
    expect(find.byIcon(Icons.pause_rounded), findsNothing, reason: 'the play/pause button shows the loader instead');

    c.buffering.value = false;
    await tester.pump();
    expect(loader, findsNothing);
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
  });

  testWidgets('changing the view: its name shows above the play/pause button, not under it', (tester) async {
    final c = await open(tester);
    c.cycleFit();
    await tester.pump();

    expect(find.text('Crop'), findsOneWidget);
    expect(
      paintOrder(tester, find.text('Crop')),
      greaterThan(paintOrder(tester, find.byIcon(Icons.play_arrow_rounded))),
      reason: 'later in the tree is painted on top',
    );
    await tester.pump(const Duration(seconds: 4)); // let the hide timers run out
  });

  testWidgets('Rotate turns the screen the other way from how the phone is held, and keeps it there', (tester) async {
    final asked = <List<Object?>>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') asked.add(call.arguments as List<Object?>);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(400, 800); // held upright
    addTearDown(tester.view.reset);
    await open(tester);

    await tester.tap(find.byIcon(Icons.screen_rotation_rounded));
    expect(asked.last, ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight']);

    tester.view.physicalSize = const Size(800, 400); // turned
    await tester.pump();
    await tester.tap(find.byIcon(Icons.screen_rotation_rounded));
    expect(asked.last, ['DeviceOrientation.portraitUp']);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('tapping the video shows the controls on the next frame, not 300 ms later', (tester) async {
    final c = await open(tester);
    c.controlsVisible.value = false;
    await tester.pump();
    final g = await tester.startGesture(const Offset(400, 450));
    await g.up();
    await tester.pump();
    expect(c.controlsVisible.value, isTrue);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('a double tap beside the play button skips 10 s and leaves the controls hidden', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    final c = await open(tester);
    c.controlsVisible.value = false;
    await tester.pump();
    // Just right of centre, where the Next button appears once the first tap shows the controls.
    final next = tester.getCenter(find.byIcon(Icons.skip_next_rounded));
    expect(next.dx / 400, greaterThan(0.65), reason: 'the right-hand skip area');
    for (var i = 0; i < 2; i++) {
      final g = await tester.startGesture(next);
      await g.up();
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(c.seeks, [10], reason: 'the second tap skips; it does not press Next');
    expect(c.controlsVisible.value, isFalse, reason: 'the first tap showed the controls; the double tap puts them back');
    await tester.pump(const Duration(seconds: 4));
  });

  double sliderValue(WidgetTester tester) => tester.widget<Slider>(find.byType(Slider)).value;

  testWidgets('a short clip\'s seek bar glides between position reports instead of stepping', (tester) async {
    final c = await open(tester);
    c
      ..duration.value = const Duration(seconds: 15)
      ..position.value = const Duration(seconds: 5)
      ..playing.value = true
      ..controlsVisible.value = true;
    await tester.pump();
    expect(sliderValue(tester), 5000);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect(sliderValue(tester), closeTo(5100, 40), reason: 'it moves on between the position updates');

    // The next update from the player: it carries on from there.
    c.position.value = const Duration(seconds: 6);
    await tester.pump();
    expect(sliderValue(tester), closeTo(6000, 20));

    c.playing.value = false;
    await tester.pump();
    final paused = sliderValue(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(sliderValue(tester), paused, reason: 'paused: it stays put');
    expect(tester.binding.transientCallbackCount, 0, reason: 'paused: no frame each tick');

    // Hidden while playing: the bar is not drawn between reports.
    c.controlsVisible.value = false;
    c.playing.value = true;
    await tester.pump(const Duration(milliseconds: 300));
    expect(sliderValue(tester), paused, reason: 'hidden: the bar does not glide');
    c.playing.value = false;
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('a long video\'s seek bar waits for the position reports: no frames between them', (tester) async {
    final c = await open(tester);
    c
      ..duration.value = const Duration(minutes: 10)
      ..position.value = const Duration(seconds: 60)
      ..playing.value = true
      ..controlsVisible.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(sliderValue(tester), 60000, reason: 'a report moves it less than a pixel: nothing to glide');
    expect(tester.binding.hasScheduledFrame, isFalse, reason: 'no frame until the next report');
    c.position.value = const Duration(milliseconds: 60100);
    await tester.pump();
    expect(sliderValue(tester), 60100);
    c.playing.value = false;
    await tester.pump(const Duration(seconds: 4));
  });

  group('the screen turns to the video\'s shape', () {
    late List<List<Object?>> asked;

    Future<_FakePlayback> openHeld(WidgetTester tester, Size screen, {String? youtubeId}) async {
      asked = [];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') asked.add(call.arguments as List<Object?>);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = screen;
      addTearDown(tester.view.reset);
      final c = await open(tester);
      if (youtubeId != null) {
        VideoSessionService.to.items[0] = VideoItem(uri: 'https://v/a.mp4', title: 'A video', remoteKey: 'yt:$youtubeId');
        await tester.pump();
      }
      asked.clear();
      return c;
    }

    const landscape = ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight'];

    testWidgets('a landscape video opened with the phone upright plays in landscape', (tester) async {
      final c = await openHeld(tester, const Size(400, 800));
      c.onVideoShape(16 / 9);
      expect(asked.last, landscape);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('a reel (portrait video) opened with the phone sideways plays upright', (tester) async {
      final c = await openHeld(tester, const Size(800, 400));
      c.onVideoShape(9 / 16);
      expect(asked.last, ['DeviceOrientation.portraitUp']);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('already the right way, or a square video: the screen is left alone', (tester) async {
      final c = await openHeld(tester, const Size(400, 800));
      c.onVideoShape(9 / 16); // a reel, already upright
      c.onVideoShape(1.0);
      expect(asked, isEmpty);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('once per video: turning it back yourself is not undone', (tester) async {
      final c = await openHeld(tester, const Size(400, 800));
      c.onVideoShape(16 / 9);
      asked.clear();
      c.onVideoShape(16 / 9); // the player reports the size again (a new stream quality…)
      expect(asked, isEmpty);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('the YouTube watch page keeps its own layout', (tester) async {
      // Sideways (the full-screen player): a reel elsewhere would turn the screen upright here.
      final c = await openHeld(tester, const Size(800, 400), youtubeId: 'aaaaaaaaaaa');
      c.onVideoShape(9 / 16);
      expect(asked, isEmpty);
      await tester.pump(const Duration(seconds: 4));
    });
  });

  test('when the player opens, it turns with the phone instead of locking to the video', () {
    expect(VideoPlaybackController.followPhone, [
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  });

  test('the top bar names qualities without the frame rate: 1080p, 720p', () {
    StreamQuality q(String label) => StreamQuality(label: label, quality: 0, videoUri: '', width: 0, height: 0);
    expect(q('1080p60').shortLabel, '1080p');
    expect(q('720p').shortLabel, '720p');
    expect(q('2160p60').shortLabel, '2160p');
    expect(q('4K').shortLabel, '4K');
  });

  test('the quality menu says 1080p, 720p too; two of one size keep their frame rate', () {
    StreamQuality q(String label) => StreamQuality(label: label, quality: 0, videoUri: '', width: 0, height: 0);
    expect(StreamQuality.menuLabels([q('1080p60'), q('720p60'), q('480p')]), ['1080p', '720p', '480p']);
    expect(StreamQuality.menuLabels([q('1080p60'), q('1080p30'), q('720p')]), ['1080p60', '1080p30', '720p']);
  });

  testWidgets('audio only shows a headphones sign instead of a black video', (tester) async {
    await open(tester);
    expect(find.text('Audio only'), findsNothing);
    VideoSessionService.to.audioOnly.value = true;
    await tester.pump();
    expect(find.text('Audio only'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
