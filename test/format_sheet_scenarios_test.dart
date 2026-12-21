import 'dart:async';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/data/models/download_task.dart';
import 'package:toomu/app/data/models/media_format.dart';
import 'package:toomu/app/data/models/video_meta.dart';
import 'package:toomu/app/data/models/yt_info.dart';
import 'package:toomu/app/data/providers/youtube_provider.dart';
import 'package:toomu/app/data/providers/ytdlp/ytdlp_bridge.dart';
import 'package:toomu/app/modules/youtube/controllers/youtube_controller.dart';
import 'package:toomu/app/services/download_service.dart';
import 'package:toomu/app/services/remote_config_service.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/youtube_account_service.dart';
import 'package:toomu/app/services/ytdlp_service.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'support/temp_storage.dart';

/// The Download / Watch sheet a shared link or a card's ⋮ → Download opens: its lookups, the qualities it
/// offers, Download, and links shared one after another.

Video _video(String id, String title) => Video(VideoId(id), title, 'Cabin Builders', ChannelId('UC${'b' * 22}'), null,
    '2 days ago', null, 'About it', const Duration(minutes: 18), ThumbnailSet(id), null, const Engagement(1, 1, null),
    false);

YtInfo _info(String id) => YtInfo.fromJson({
      'id': id,
      'title': 'Title of $id',
      'uploader': 'Someone',
      'duration': 200,
      'formats': [
        {'format_id': '140', 'ext': 'm4a', 'vcodec': 'none', 'acodec': 'mp4a.40.2', 'abr': 129.5, 'filesize': 3200000},
        {'format_id': '137', 'ext': 'mp4', 'vcodec': 'avc1.640028', 'acodec': 'none', 'height': 1080, 'filesize': 8e7},
        {'format_id': '136', 'ext': 'mp4', 'vcodec': 'avc1.4d401f', 'acodec': 'none', 'height': 720, 'filesize': 4e7},
        {'format_id': '18', 'ext': 'mp4', 'vcodec': 'avc1.42001E', 'acodec': 'mp4a.40.2', 'height': 360, 'filesize': 1e7},
      ],
    });

/// YouTube without the network: each video's title and links answer when the test says ([titles] and
/// [links] hold the open lookups by id).
class _YouTubeSite extends YoutubeProvider {
  final titles = <String, Completer<Video>>{};
  final links = <String, Completer<FastLinks?>>{};

  @override
  Future<Video> video(String videoId) => (titles[videoId] ??= Completer()).future;

  @override
  Future<FastLinks?> fastLinks(String videoId, {Duration? duration, bool skipWhileFailing = false}) =>
      (links[videoId] ??= Completer()).future;
}

/// yt-dlp that is never needed: the quick lookup's whole-file links fill the sheet.
class _YtDlp extends YtDlpService {
  final looked = <String>[];

  /// yt-dlp's answer when it is asked (none: still looking).
  Object? fails;

  @override
  Future<YtInfo> info(String url) {
    looked.add(url);
    final e = fails;
    return e == null ? Completer<YtInfo>().future : Future.error(e);
  }

  @override
  void cancelInfo(String url) {}
}

class _Downloads extends DownloadService {
  final queued = <(VideoMeta, MediaFormat)>[];

  @override
  DownloadTask? findDuplicate({String videoId = '', String? url, String? title, DownloadKind? kind}) => null;

  @override
  Future<DownloadTask> enqueue({required VideoMeta video, required MediaFormat format}) async {
    queued.add((video, format));
    return DownloadTask(
      id: 'x',
      title: video.title,
      kind: format.kind,
      extension: format.extension,
      filePath: '/x',
      createdAt: DateTime(2026),
    );
  }
}

/// The YouTube tab, with the sheet's lookups real and its widget left out.
class _Tab extends YoutubeController {
  _Tab(_YouTubeSite site) : super(provider: site);

  int sheets = 0;

  @override
  void showSheet() => sheets++;
}

void main() {
  late Directory dir;
  var n = 0;
  late _YouTubeSite site;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  Future<_Tab> tab() async {
    Get.testMode = true;
    Get.put(StorageService(await tempBox('fs_main_${n++}', dir)));
    Get.put(SettingsService().init());
    Get.put(YoutubeAccountService());
    Get.put(RemoteConfigService());
    Get.put<YtDlpService>(_YtDlp());
    Get.put<DownloadService>(_Downloads());
    site = _YouTubeSite();
    addTearDown(Get.reset);
    return _Tab(site);
  }

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 30));

  group('a shared link', () {
    test('the sheet fills from the quick lookup: the video\'s title, its qualities best first, MP3 and M4A',
        () async {
      final yt = await tab();
      unawaited(yt.openVideo('aaaaaaaaaaa'));
      await settle();
      expect(yt.formatsLoading.value, isTrue);
      site.titles['aaaaaaaaaaa']!.complete(_video('aaaaaaaaaaa', 'Building a tiny house'));
      site.links['aaaaaaaaaaa']!.complete(FastLinks(_info('aaaaaaaaaaa'), 'vision', full: true));
      await settle();
      expect(yt.formatsLoading.value, isFalse);
      expect(yt.selectedVideo.value!.title, 'Building a tiny house');
      expect(yt.videoFormats.map((f) => f.label), ['1080p', '720p', '360p']);
      expect(yt.audioFormats.map((f) => f.name), ['MP3', 'Original audio']);
      expect((Get.find<YtDlpService>() as _YtDlp).looked, isEmpty, reason: 'whole-file links: no yt-dlp run');
    });

    test('a second link shared right after the first shows the second video, not the first one\'s late title',
        () async {
      final yt = await tab();
      unawaited(yt.openVideo('aaaaaaaaaaa'));
      await settle();
      // Closed, and another video shared before the first one's title came.
      unawaited(yt.openVideo('bbbbbbbbbbb'));
      await settle();
      site.titles['aaaaaaaaaaa']!.complete(_video('aaaaaaaaaaa', 'The first video'));
      await settle();
      expect(yt.selectedVideo.value?.id, isNot('aaaaaaaaaaa'),
          reason: 'the first video\'s title filled the second one\'s sheet: Download would save the first video');
      site.titles['bbbbbbbbbbb']!.complete(_video('bbbbbbbbbbb', 'The second video'));
      site.links['bbbbbbbbbbb']!.complete(FastLinks(_info('bbbbbbbbbbb'), 'vision', full: true));
      await settle();
      expect(yt.selectedVideo.value!.title, 'The second video');
    });

    test('a video that can\'t be had (removed) says why instead of spinning', () async {
      final yt = await tab();
      (Get.find<YtDlpService>() as _YtDlp).fails = YtDlpException('ERROR: [youtube] ccccccccccc: Video unavailable');
      unawaited(yt.openVideo('ccccccccccc'));
      await settle();
      site.links['ccccccccccc']!.complete(null);
      await settle();
      expect(yt.formatsLoading.value, isFalse);
      expect(yt.formatsError.value, isNotNull);
      expect(yt.formatsError.value!.toLowerCase(), contains('unavailable'));
    });
  });

  group('Download', () {
    testWidgets('picking 720p queues that video at 720p, closes the sheet and is the next sheet\'s pick',
        (tester) async {
      late _Tab yt;
      await tester.runAsync(() async => yt = await tab());
      await tester.pumpWidget(const GetMaterialApp(home: Scaffold(body: Text('YouTube tab'))));
      unawaited(Get.bottomSheet<void>(const SizedBox(height: 200, child: Text('Download sheet'))));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        unawaited(yt.openVideo('aaaaaaaaaaa', known: _video('aaaaaaaaaaa', 'Building a tiny house')));
        await settle();
        site.links['aaaaaaaaaaa']!.complete(FastLinks(_info('aaaaaaaaaaa'), 'vision', full: true));
        await settle();
        final p720 = yt.videoFormats.firstWhere((f) => f.label == '720p');
        unawaited(yt.download(p720));
        await settle();
      });
      await tester.pumpAndSettle();
      final queued = (DownloadService.to as _Downloads).queued.single;
      expect(queued.$1.id, 'aaaaaaaaaaa');
      expect(queued.$2.label, '720p');
      expect(find.text('Download sheet'), findsNothing, reason: 'the sheet closes');
      expect(yt.lastVideoQuality, 720);
      await tester.pump(const Duration(seconds: 3));
    });
  });
}
