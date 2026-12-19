import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/core/utils/chapters.dart';
import 'package:toomu/app/data/providers/youtube_provider.dart';
import 'package:toomu/app/modules/video_player/controllers/watch_details_controller.dart';
import 'package:toomu/app/modules/video_player/views/description_sheet.dart';
import 'package:toomu/app/modules/video_player/views/watch_details.dart';
import 'package:toomu/app/modules/youtube/controllers/youtube_controller.dart';
import 'package:toomu/app/services/download_service.dart';
import 'package:toomu/app/services/remote_config_service.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/youtube_account_service.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'support/temp_storage.dart';

const _id = 'aaaaaaaaaaa';

Video _video(String id, String title, {String description = ''}) => Video(VideoId(id), title, 'UI Collective',
    ChannelId('UC${'b' * 22}'), DateTime.now().subtract(const Duration(days: 10)), null, null, description,
    const Duration(minutes: 10), ThumbnailSet(id), null, const Engagement(9400, 117, null), false);

class _Source implements WatchSource {
  final asked = <String>[];

  @override
  Future<Video> video(String videoId) async {
    asked.add(videoId);
    return videoId == _id
        ? _video(_id, 'Build AI Agents That Test Your App | Claude Code and a very long title that goes on',
            description: 'Train Claude on Your Design System: https://youtu.be/VezxOhvoXqU\n\n2:06 Uploading User Context')
        : _video(videoId, 'Train Claude on Your Design System');
  }

  @override
  Future<Channel> channel(ChannelId id) async => Channel(id, 'UI Collective', '', '', 120000);

  @override
  Future<List<Video>> related(Video video) async => const [];

  @override
  Future<CommentsPage?> comments(Video video) async => null;

  @override
  Future<List<Comment>> replies(Comment comment) async => const [];

  @override
  Future<List<Chapter>> chapters(Video video) async => const [];
}

class _Yt extends YoutubeController {
  final played = <String>[];

  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  Future<void> watchInPlace(Video video, {Video? from}) async => played.add(video.id.value);
}

void main() {
  late Directory dir;
  var n = 0;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  Future<(_Yt, _Source)> open(WidgetTester tester, Size size, {double textScale = 1}) async {
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('wd_${n++}', dir)));
      for (final tag in [StorageService.downloadsBox, StorageService.logsBox, StorageService.positionsBox]) {
        Get.put(StorageService(await tempBox('wd_${n++}', dir)), tag: tag);
      }
      Get.put(SettingsService().init());
      Get.put(YoutubeAccountService());
      Get.put(RemoteConfigService());
      Get.put(DownloadService());
    });
    addTearDown(Get.reset);
    final yt = Get.put<YoutubeController>(_Yt()) as _Yt;
    final source = _Source();
    Get.put(WatchDetailsController(_id, source), tag: _id, permanent: true);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      GetMaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: size, textScaler: TextScaler.linear(textScale)),
          child: const Scaffold(body: WatchDetails(videoId: _id)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (yt, source);
  }

  testWidgets('the watch page header is like YouTube: one line of channel, views, likes, age and "more"', (
    tester,
  ) async {
    await open(tester, const Size(390, 844));
    expect(find.textContaining('UI Collective', findRichText: true), findsOneWidget);
    expect(find.textContaining('9.4K views', findRichText: true), findsOneWidget);
    expect(find.textContaining('117 likes', findRichText: true), findsOneWidget);
    expect(find.textContaining('more', findRichText: true), findsOneWidget);
    for (final t in ['Save', 'Share', 'Copy link']) {
      expect(find.byTooltip(t), findsOneWidget, reason: t);
    }
    expect(find.text('Download'), findsOneWidget);
    expect(find.textContaining('2:06'), findsNothing, reason: 'the description waits behind "more"');
  });

  testWidgets('"more" opens the description sheet: stats, a card for the linked video that plays it, timestamps', (
    tester,
  ) async {
    final (yt, source) = await open(tester, const Size(390, 844));
    await tester.tap(find.textContaining('more', findRichText: true));
    await tester.pumpAndSettle();
    expect(find.text('Description'), findsOneWidget);
    expect(find.text('Likes'), findsOneWidget);
    expect(find.text('Views'), findsOneWidget);
    expect(source.asked, contains('VezxOhvoXqU'), reason: 'the card looks its video up');
    expect(find.byType(LinkedVideoCard), findsOneWidget);
    expect(find.text('Train Claude on Your Design System'), findsOneWidget);
    await tester.tap(find.byType(LinkedVideoCard));
    await tester.pumpAndSettle();
    expect(yt.played, ['VezxOhvoXqU']);
    expect(find.text('Description'), findsNothing, reason: 'the sheet closed for the new video');
  });

  testWidgets('no overflow on a narrow phone with large text, header or sheet', (tester) async {
    await open(tester, const Size(320, 640), textScale: 2);
    expect(tester.takeException(), isNull);
    await tester.tap(find.textContaining('more', findRichText: true));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
