import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/data/providers/youtube_provider.dart';
import 'package:toomu/app/modules/home/controllers/home_controller.dart';
import 'package:toomu/app/modules/video_player/controllers/video_playback_controller.dart';
import 'package:toomu/app/modules/video_player/views/video_player_view.dart';
import 'package:toomu/app/modules/youtube/controllers/youtube_controller.dart';
import 'package:toomu/app/core/utils/chapters.dart';
import 'package:toomu/app/core/utils/host_os.dart';
import 'package:toomu/app/services/download_service.dart';
import 'package:toomu/app/services/remote_config_service.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';
import 'package:toomu/app/services/youtube_account_service.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'support/temp_storage.dart';

Video _video(String id, String title) => Video(VideoId(id), title, 'Cabin Builders', ChannelId('UC${'b' * 22}'), null,
    '2 days ago', null, 'About it', const Duration(minutes: 18), ThumbnailSet(id), null, const Engagement(123456, 4500, null), false);

class _Source implements WatchSource {
  @override
  Future<Video> video(String id) async => _video(id, 'Building a tiny house');
  @override
  Future<Channel> channel(ChannelId id) async => Channel(id, 'Cabin Builders', '', '', 1200000);
  @override
  Future<List<Video>> related(Video v) async => [_video('bbbbbbbbbbb', 'Street food tour')];
  @override
  Future<CommentsPage?> comments(Video v) async => null;
  @override
  Future<List<Comment>> replies(Comment c) async => const [];
  @override
  Future<List<Chapter>> chapters(Video video) async => const [];
}

class _Yt extends YoutubeController {
  @override
  WatchSource get watchSource => _Source();
}

class _Home extends HomeController {
  @override
  // ignore: must_call_super
  void onReady() {}
}

class _Playback extends VideoPlaybackController {
  @override
  Future<void> load(VideoPlaylist args) async {}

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

  Future<VideoPlaybackController> open(WidgetTester tester, Size screen) async {
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('redraw_${n++}', dir)));
      for (final tag in [StorageService.downloadsBox, StorageService.logsBox, StorageService.positionsBox]) {
        Get.put(StorageService(await tempBox('redraw_${n++}', dir)), tag: tag);
      }
      Get.put(SettingsService().init());
      Get.put(YoutubeAccountService());
      Get.put(RemoteConfigService());
      Get.put(DownloadService());
      Get.put(VideoSessionService())
          .items
          .add(const VideoItem(uri: 'x', title: 'Building a tiny house', remoteKey: 'yt:aaaaaaaaaaa'));
    });
    addTearDown(Get.reset);
    Get.put<HomeController>(_Home());
    Get.put<YoutubeController>(_Yt());
    // No video surface in a test: the "closing" state draws none (the picture's own frames are mpv's, not these).
    final c = Get.put<VideoPlaybackController>(_Playback())
      ..exiting.value = true
      ..duration.value = const Duration(minutes: 18);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = screen;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const GetMaterialApp(home: VideoPlayerView()));
    await tester.pump(const Duration(seconds: 2));
    return c;
  }

  /// Frames Flutter itself asks for over [seconds] of play with the controls hidden (one position report a second,
  /// as the player sends them then), pumped at 60 Hz.
  Future<int> framesWhilePlaying(WidgetTester tester, VideoPlaybackController c, {int seconds = 4}) async {
    c
      ..playing.value = true
      ..controlsVisible.value = false;
    await tester.pump(const Duration(seconds: 1)); // the controls fade away
    await tester.pump(const Duration(seconds: 1));
    var frames = 0;
    for (var s = 0; s < seconds; s++) {
      c.position.value = Duration(seconds: 60 + s);
      for (var f = 0; f < 60; f++) {
        if (tester.binding.hasScheduledFrame) frames++;
        await tester.pump(const Duration(microseconds: 16667));
      }
    }
    return frames;
  }

  testWidgets('a playing video with its controls hidden does not make the app redraw every frame (watch page)',
      (tester) async {
    final c = await open(tester, const Size(390, 844));
    final frames = await framesWhilePlaying(tester, c);
    debugPrint('watch page: $frames frames in 4 s');
    expect(frames, lessThanOrEqualTo(8), reason: 'about one a second for the position, not 60');
    c.playing.value = false;
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a playing video with its controls hidden does not make the app redraw every frame (full screen)',
      (tester) async {
    final c = await open(tester, const Size(844, 390));
    final frames = await framesWhilePlaying(tester, c);
    debugPrint('full screen: $frames frames in 4 s');
    expect(frames, lessThanOrEqualTo(8), reason: 'about one a second for the position, not 60');
    c.playing.value = false;
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a video playing full screen asks for a screen rate that suits its frames, and gives it back',
      (tester) async {
    HostOs.override = 'android';
    addTearDown(() => HostOs.override = null);
    final asked = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('toomu/video'), (call) async {
      if (call.method == 'videoFrameRate') asked.add((call.arguments as Map)['fps']);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('toomu/video'), null));
    final c = await open(tester, const Size(844, 390));
    c.watchFrameRate();
    c.playing.value = true;
    VideoSessionService.to.videoFps.value = 30;
    await tester.pump();
    expect(asked, [30.0]);

    // Upright: the watch page scrolls under the player, so the app's usual rate comes back.
    tester.view.physicalSize = const Size(390, 844);
    await tester.pump();
    expect(asked, [30.0, null]);
    tester.view.physicalSize = const Size(844, 390);
    await tester.pump();
    expect(asked, [30.0, null, 30.0]);

    c.playing.value = false; // paused: the controls are up
    await tester.pump();
    expect(asked.last, isNull);
    c.playing.value = true;
    c.inPip.value = true;
    await tester.pump();
    expect(asked.last, isNull, reason: 'picture-in-picture leaves the rate to the app in front');
    c.inPip.value = false;
    await tester.pump();
    expect(asked.last, 30.0);
    c.releaseFrameRate(); // as onClose does
    expect(asked.last, isNull, reason: 'closed: the fastest rate again');
    await tester.pump(const Duration(seconds: 10));
  });
}
