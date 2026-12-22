import 'dart:async';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:toomu/app/data/models/video_meta.dart';
import 'package:toomu/app/data/models/yt_info.dart';
import 'package:toomu/app/data/models/youtube_stream.dart';
import 'package:toomu/app/data/repositories/video_resume_repository.dart';
import 'package:toomu/app/modules/video_player/controllers/video_playback_controller.dart';
import 'package:toomu/app/modules/youtube/controllers/youtube_controller.dart';
import 'package:toomu/app/routes/app_pages.dart';
import 'package:toomu/app/services/remote_config_service.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';
import 'package:toomu/app/services/youtube_account_service.dart';
import 'package:toomu/app/services/ytdlp_service.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'support/temp_storage.dart';

/// What people do with YouTube and the video player, and what they expect to happen.

Video _video(String id, String title) => Video(VideoId(id), title, 'Cabin Builders', ChannelId('UC${'b' * 22}'), null,
    '2 days ago', null, 'About it', const Duration(minutes: 18), ThumbnailSet(id), null, const Engagement(1, 1, null),
    false);

/// The YouTube tab without the network: what a link or a search would open is written down instead.
class _YouTube extends YoutubeController {
  final opened = <String>[];
  final collections = <String>[];
  final searched = <String>[];

  @override
  Future<void> showFormats(String videoId) async {
    opened.add(videoId);
    // The format sheet's header, as its lookup fills it.
    selectedVideo.value = VideoMeta(id: videoId, title: 'Shared video', author: 'Someone', thumbnailUrl: '');
  }

  @override
  Future<void> openCollection(String url) async => collections.add(url);

  @override
  Future<void> search(String query) async => searched.add(query);
}

/// The open player (Up next plays in it). Made by the player screen's binding, it takes the screen's video as
/// the real one does (its arguments, when it is made), and then whatever it is asked to load.
class _Player extends VideoPlaybackController {
  final loaded = <VideoPlaylist>[];

  /// The video on its screen.
  final _showing = RxnString();
  String? get showing => _showing.value;

  @override
  Future<void> load(VideoPlaylist args) async {
    loaded.add(args);
    _showing.value = args.items.single.title;
  }

  @override
  // ignore: must_call_super
  void onInit() {
    final args = Get.arguments;
    if (args is VideoPlaylist) _showing.value = args.items.single.title;
  }

  @override
  // ignore: must_call_super
  void onClose() {}
}

void main() {
  late Directory dir;
  var n = 0;
  late List<VideoPlaylist> opened;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  Future<void> services(WidgetTester tester) async {
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('vy_main_${n++}', dir)));
      Get.put(StorageService(await tempBox('vy_pos_${n++}', dir)), tag: StorageService.positionsBox);
      Get.put(SettingsService().init());
      Get.put(YoutubeAccountService());
      Get.put(RemoteConfigService());
      Get.put(YtDlpService());
    });
    addTearDown(Get.reset);
  }

  /// The app, with the player's screen writing down what it was asked to play.
  Future<void> app(WidgetTester tester) async {
    opened = [];
    await tester.pumpWidget(GetMaterialApp(
      home: const Scaffold(body: Text('YouTube tab')),
      getPages: [
        GetPage<void>(
          name: Routes.videoPlayer,
          page: () {
            opened.add(Get.arguments as VideoPlaylist);
            return const Scaffold(body: Text('Player'));
          },
        ),
      ],
    ));
  }

  group('links people paste or share', () {
    testWidgets('a WhatsApp message with a youtu.be link opens that video, not a search for the message',
        (tester) async {
      await services(tester);
      final yt = _YouTube();
      await yt.submit('Dekho!! https://youtu.be/dQw4w9WgXcQ?si=AbCdEf12 😂');
      expect(yt.opened, ['dQw4w9WgXcQ']);
      expect(yt.searched, isEmpty);
    });

    testWidgets('Shorts, mobile, YouTube Music, live and embedded links each open their video', (tester) async {
      await services(tester);
      final yt = _YouTube();
      const links = {
        'https://youtube.com/shorts/aBcDeFgHiJk?feature=share': 'aBcDeFgHiJk',
        'https://m.youtube.com/watch?v=Zyx987_-abc&pp=ygUF': 'Zyx987_-abc',
        'https://music.youtube.com/watch?v=QwErTyUiOp1&list=RDAMVMQwErTyUiOp1': 'QwErTyUiOp1',
        'https://www.youtube.com/live/LiVeStReAm1?si=x': 'LiVeStReAm1',
        'https://www.youtube-nocookie.com/embed/EmBeDdEd123': 'EmBeDdEd123',
        'youtube.com/watch?v=NoScheme_01': 'NoScheme_01',
      };
      for (final link in links.keys) {
        await yt.submit(link);
      }
      expect(yt.opened, links.values.toList());
      expect(yt.searched, isEmpty);
    });

    testWidgets('a playlist link opens the playlist and words search YouTube', (tester) async {
      await services(tester);
      final yt = _YouTube();
      await yt.submit('https://www.youtube.com/playlist?list=PLx0sYbCqOb8TBPRdmBHs5Iftvv9TPboYG');
      expect(yt.collections, hasLength(1));
      await yt.submit('  arijit singh live  ');
      expect(yt.searched, ['arijit singh live']);
      expect(yt.opened, isEmpty);
    });

    testWidgets('a shared link with a time in it (?t=90) plays from that moment, as on YouTube', (tester) async {
      await services(tester);
      await app(tester);
      final yt = _YouTube();
      await yt.submit('https://youtu.be/dQw4w9WgXcQ?si=AbC&t=90');
      unawaited(yt.watchVideo()); // Watch, in the sheet the link opened
      await tester.pumpAndSettle();
      expect(opened.single.items.single.remoteKey, 'yt:dQw4w9WgXcQ');
      expect(opened.single.startAt, const Duration(seconds: 90));

      await yt.submit('https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=1m30s');
      unawaited(yt.watchVideo());
      await tester.pumpAndSettle();
      expect(opened.last.startAt, const Duration(minutes: 1, seconds: 30));
    });

    testWidgets('a link without a time starts where the person left the video (no forced start)', (tester) async {
      await services(tester);
      await app(tester);
      final yt = _YouTube();
      await yt.submit('https://youtu.be/dQw4w9WgXcQ');
      unawaited(yt.watchVideo());
      await tester.pumpAndSettle();
      expect(opened.single.startAt, isNull);
    });
  });

  group('watching', () {
    testWidgets('tapping a card opens the player on that video, keyed so its place is remembered', (tester) async {
      await services(tester);
      await app(tester);
      final yt = _YouTube();
      unawaited(yt.watchFromCard(_video('aaaaaaaaaaa', 'Building a tiny house')));
      await tester.pumpAndSettle();
      final item = opened.single.items.single;
      expect(item.title, 'Building a tiny house');
      expect(item.resumeKey, 'yt:aaaaaaaaaaa');
      expect(opened.single.resolve, isNotNull, reason: 'the stream is looked up in the player, not before');
    });

    testWidgets('Up next and back: Previous walks back through the videos played in a row, a new tap starts afresh',
        (tester) async {
      await services(tester);
      await app(tester);
      final yt = _YouTube();
      final a = _video('aaaaaaaaaaa', 'A'), b = _video('bbbbbbbbbbb', 'B'), c = _video('ccccccccccc', 'C');
      unawaited(yt.watchFromCard(a));
      await tester.pumpAndSettle();
      Get.put(VideoSessionService());
      final player = Get.put<VideoPlaybackController>(_Player()) as _Player;
      await yt.watchInPlace(b, from: a); // A ended: Up next plays B in the open player
      await yt.watchInPlace(c, from: b);
      expect([for (final p in player.loaded) p.items.single.title], ['B', 'C']);
      expect(yt.canWatchBack, isTrue);

      await yt.watchBack();
      await yt.watchBack();
      expect([for (final p in player.loaded.skip(2)) p.items.single.title], ['B', 'A']);
      expect(yt.canWatchBack, isFalse);

      await yt.watchInPlace(b, from: a);
      Get.delete<VideoPlaybackController>(force: true); // the player closed
      unawaited(yt.watchFromCard(c)); // a new video from the feed
      await tester.pumpAndSettle();
      expect(yt.canWatchBack, isFalse, reason: 'Previous does not go back to the old chain');
    });

    testWidgets('with a video playing, Watch on another video (a shared link) plays the new one, not the old one',
        (tester) async {
      await services(tester);
      Get.put(VideoSessionService());
      // The real player screen: its binding makes the player once, and the screen shows what that player plays.
      await tester.pumpWidget(GetMaterialApp(
        home: const Scaffold(body: Text('YouTube tab')),
        getPages: [
          GetPage<void>(
            name: Routes.videoPlayer,
            binding: BindingsBuilder(() => Get.lazyPut<VideoPlaybackController>(_Player.new)),
            page: () => Scaffold(
              body: Obx(() => Text('Playing ${(Get.find<VideoPlaybackController>() as _Player).showing}')),
            ),
          ),
        ],
      ));
      final yt = _YouTube();
      unawaited(yt.watchFromCard(_video('aaaaaaaaaaa', 'Old video')));
      await tester.pumpAndSettle();
      expect(find.text('Playing Old video'), findsOneWidget);

      // Another YouTube video shared to Toomu: its sheet opens over the player, and Watch is tapped.
      await yt.submit('https://youtu.be/bbbbbbbbbbb');
      yt.selectedVideo.value = const VideoMeta(id: 'bbbbbbbbbbb', title: 'New video', author: 'X', thumbnailUrl: '');
      unawaited(Get.bottomSheet<void>(const SizedBox(height: 200, child: Text('Formats'))));
      await tester.pumpAndSettle();
      unawaited(yt.watchVideo());
      await tester.pumpAndSettle();
      expect((Get.find<VideoPlaybackController>() as _Player).showing, 'New video');
      expect(find.text('Playing New video'), findsOneWidget);
      expect(find.text('Playing Old video'), findsNothing, reason: 'the old video stayed on screen');
    });

    test("a YouTube video's stream, and the simpler one it falls back to, keep the video's place", () {
      final info = YtInfo.fromJson({
        'id': 'aaaaaaaaaaa',
        'title': 'T',
        'formats': [
          {'format_id': '140', 'ext': 'm4a', 'vcodec': 'none', 'acodec': 'mp4a.40.2', 'abr': 129.5, 'url': 'https://a/140'},
          {'format_id': '137', 'ext': 'mp4', 'vcodec': 'avc1.640028', 'acodec': 'none', 'height': 1080, 'url': 'https://v/137'},
          {'format_id': '18', 'ext': 'mp4', 'vcodec': 'avc1.42001E', 'acodec': 'mp4a.40.2', 'height': 360, 'url': 'https://c/18'},
        ],
      });
      final item = YoutubeStream.pick(info, videoId: 'aaaaaaaaaaa', title: 'T')!;
      expect(item.resumeKey, 'yt:aaaaaaaaaaa');
      expect(item.fallback!.resumeKey, 'yt:aaaaaaaaaaa');
      expect(item.withQuality(item.qualities.last).resumeKey, 'yt:aaaaaaaaaaa');
    });
  });

  group('where a video was left', () {
    late VideoResumeRepository resume;
    const twenty = Duration(minutes: 20);

    Future<void> positions(WidgetTester tester) async {
      await tester.runAsync(() async {
        Get.put(StorageService(await tempBox('vy_pos_${n++}', dir)), tag: StorageService.positionsBox);
      });
      addTearDown(Get.reset);
      resume = VideoResumeRepository.instance;
    }

    testWidgets('stopped at 12:30 of a 20 min video: it opens there and its thumbnail shows 62%', (tester) async {
      await positions(tester);
      await tester.runAsync(() => resume.save('/Movies/Film.mp4', const Duration(minutes: 12, seconds: 30), twenty));
      expect(resume.positionOf('/Movies/Film.mp4'), const Duration(minutes: 12, seconds: 30));
      expect(resume.progressOf('/Movies/Film.mp4', twenty), closeTo(0.625, 0.001));
    });

    testWidgets('watched to the credits (last 10 s): it starts from the beginning next time', (tester) async {
      await positions(tester);
      await tester.runAsync(() async {
        await resume.save('/Movies/Film.mp4', const Duration(minutes: 12), twenty);
        await resume.save('/Movies/Film.mp4', twenty - const Duration(seconds: 5), twenty);
      });
      expect(resume.positionOf('/Movies/Film.mp4'), isNull);
    });

    testWidgets('while a video plays only its own small entry is written, and it counts everywhere', (tester) async {
      late GetStorage list, now;
      await tester.runAsync(() async {
        list = await tempBox('vy_list_${n++}', dir);
        now = await tempBox('vy_now_${n++}', dir);
        Get.put(StorageService(list), tag: StorageService.positionsBox);
        Get.put(StorageService(now), tag: StorageService.positionNowBox);
      });
      addTearDown(Get.reset);
      resume = VideoResumeRepository.instance;
      Map<dynamic, dynamic>? stored() => list.read<Map>(VideoResumeRepository.storageKey);
      await tester.runAsync(() async {
        await resume.save('a', const Duration(minutes: 1), twenty);
        await resume.tick('b', const Duration(minutes: 2), twenty);
        await resume.tick('b', const Duration(minutes: 3), twenty);
      });
      expect(stored(), {'a': 60000}, reason: 'the list is not written every few seconds');
      // The app is killed here: the next start reads both files.
      expect(resume.positionOf('b'), const Duration(minutes: 3));
      expect(resume.progressOf('b', twenty), closeTo(0.15, 0.001));

      await tester.runAsync(() => resume.tick('c', const Duration(minutes: 4), twenty));
      expect(stored(), {'a': 60000, 'b': 180000}, reason: 'the video before goes into the list');
      await tester.runAsync(() => resume.tick('a', twenty, twenty));
      expect(resume.positionOf('a'), isNull, reason: 'watched to the end');
      expect(resume.positionOf('c'), const Duration(minutes: 4));

      await tester.runAsync(() async {
        await resume.tick('c', const Duration(minutes: 5), twenty);
        await resume.forget(['c']); // deleted, or moved to the private folder
      });
      expect(resume.positionOf('c'), isNull);
      expect('${now.read<Map>('now')}${stored()}', isNot(contains('c')), reason: 'its name stays nowhere');
      expect(resume.positionOf('b'), const Duration(minutes: 3));
    });

    testWidgets('only peeked (8 s): not remembered', (tester) async {
      await positions(tester);
      await tester.runAsync(() => resume.save('yt:aaaaaaaaaaa', const Duration(seconds: 8), twenty));
      expect(resume.positionOf('yt:aaaaaaaaaaa'), isNull);
    });

    testWidgets('an old favourite watched again is kept when hundreds of other videos are watched after it',
        (tester) async {
      await positions(tester);
      await tester.runAsync(() async {
        await resume.save('favourite', const Duration(minutes: 5), twenty);
        for (var i = 0; i < 299; i++) {
          await resume.save('v$i', const Duration(minutes: 1), twenty);
        }
        await resume.save('favourite', const Duration(minutes: 6), twenty); // watched again
        await resume.save('one more', const Duration(minutes: 1), twenty);
      });
      expect(resume.positionOf('favourite'), const Duration(minutes: 6));
      expect(resume.positionOf('v0'), isNull, reason: 'the least recently watched goes');
    });
  });
}
