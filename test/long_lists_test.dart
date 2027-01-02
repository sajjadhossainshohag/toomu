import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:toomu/app/core/theme/app_theme.dart';
import 'package:toomu/app/data/models/track.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/data/providers/local_music_provider.dart';
import 'package:toomu/app/data/providers/local_video_provider.dart';
import 'package:toomu/app/modules/browser/browsing_data.dart';
import 'package:toomu/app/modules/browser/controllers/browser_session.dart';
import 'package:toomu/app/modules/browser/views/history_page.dart';
import 'package:toomu/app/modules/music/controllers/collection_controller.dart';
import 'package:toomu/app/modules/music/controllers/music_controller.dart';
import 'package:toomu/app/modules/music/views/collection_view.dart';
import 'package:toomu/app/modules/music/views/music_view.dart';
import 'package:toomu/app/modules/music/views/widgets/song_tile.dart';
import 'package:toomu/app/modules/videos/controllers/videos_controller.dart';
import 'package:toomu/app/modules/videos/views/video_folder_view.dart';
import 'package:toomu/app/modules/videos/views/videos_view.dart';
import 'package:toomu/app/modules/videos/views/widgets/video_tile.dart';
import 'package:toomu/app/services/audio_player_service.dart';
import 'package:toomu/app/services/browser_store.dart';
import 'package:toomu/app/services/download_service.dart';
import 'package:toomu/app/services/permission_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';

import 'support/fake_just_audio.dart';
import 'support/temp_storage.dart';

/// Dragging the scrollbar (Windows) or jumping through a long list: only the rows that end up on screen may be
/// built. Building all those in between froze the app, and asked the phone for every cover on the way.

class _Songs extends LocalMusicProvider {
  @override
  Future<List<Track>> songs() async => [
    for (var i = 0; i < 1000; i++)
      Track.fromMediaStore({
        'id': i,
        'title': i.isEven ? 'Song $i' : 'গান $i',
        'path': '/s/Music/$i.mp3',
        'uri': 'file:///s/Music/$i.mp3',
        'album': 'One album',
        'duration': 200000,
        'dateAdded': i,
      }),
  ];
}

class _Videos extends LocalVideoProvider {
  @override
  Future<List<VideoItem>> videos() async => [
    for (var i = 0; i < 1000; i++)
      VideoItem.fromMediaStore({
        'id': i,
        'uri': 'content://media/external/video/media/$i',
        'name': i.isEven ? 'Clip $i.mp4' : 'A much longer name for this one that takes up two whole lines $i.mp4',
        'path': '/s/DCIM/Camera/$i.mp4',
        'duration': 60000,
        'size': 1000,
        'dateAdded': i,
        'folder': 'Camera',
      }),
  ];
}

class _Allowed extends PermissionService {
  @override
  Future<bool> requestAudio() async => true;

  @override
  Future<bool> requestVideo() async => true;
}

void main() {
  late Directory dir;
  var n = 0;
  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));
  setUp(() => JustAudioPlatform.instance = FakeJustAudio());

  Future<StorageService> box() async => StorageService(await tempBox('long_${n++}', dir));

  /// Jumps to the end of the list holding the [row]s and gives how many were built on the way.
  Future<int> rowsBuiltByJump(WidgetTester t, Type row) async {
    final position = t
        .stateList<ScrollableState>(find.ancestor(of: find.byType(row).first, matching: find.byType(Scrollable)))
        .firstWhere((s) => s.position.axis == Axis.vertical)
        .position;
    final built = <Widget>{};
    debugOnRebuildDirtyWidget = (e, _) {
      if (e.widget.runtimeType == row) built.add(e.widget);
    };
    try {
      position.jumpTo(position.maxScrollExtent);
      await t.pump();
      position.jumpTo(position.maxScrollExtent); // the end may have been a guess
      await t.pump();
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    expect(position.pixels, position.maxScrollExtent);
    return built.length;
  }

  Future<void> boxes() async {
    Get.put(await box());
    for (final tag in [
      StorageService.queueBox,
      StorageService.queuePlaceBox,
      StorageService.positionsBox,
      StorageService.positionNowBox,
    ]) {
      Get.put(await box(), tag: tag);
    }
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
    Get.reset();
  }

  Future<MusicController> music() async {
    Get.testMode = true;
    await boxes();
    Get.put<PermissionService>(_Allowed());
    Get.put(DownloadService());
    Get.put(AudioPlayerService());
    Get.put(VideoSessionService());
    MusicController.newProvider = _Songs.new;
    final c = Get.put(MusicController());
    await c.load();
    return c;
  }

  testWidgets('jumping to the end of 1000 songs does not build every song on the way', (t) async {
    await t.runAsync(music);
    await t.pumpWidget(const GetMaterialApp(home: Scaffold(body: MusicView())));
    await t.pump();
    expect(find.text('Shuffle'), findsOneWidget);
    expect(await rowsBuiltByJump(t, SongTile), inInclusiveRange(5, 60));
    await close(t);
  });

  testWidgets('jumping to the end of a 1000-song album does not build every song on the way', (t) async {
    late MusicController c;
    await t.runAsync(() async => c = await music());
    Get.lazyPut(CollectionController.new);
    await t.pumpWidget(const GetMaterialApp(home: Scaffold()));
    Get.to<void>(
      () => const CollectionView(),
      arguments: MusicCollection(title: 'One album', subtitle: '1000 songs', tracks: c.songs),
      transition: Transition.noTransition,
    );
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.text('1000 songs'), findsOneWidget);
    expect(await rowsBuiltByJump(t, SongTile), inInclusiveRange(5, 60));
    await close(t);
  });

  testWidgets('jumping to the end of 1000 videos does not build every video on the way', (t) async {
    await t.runAsync(() async {
      Get.testMode = true;
      await boxes();
      Get.put<PermissionService>(_Allowed());
      Get.put(DownloadService());
      Get.put(AudioPlayerService());
      Get.put(VideoSessionService());
      VideosController.newProvider = _Videos.new;
      await Get.put(VideosController()).load();
    });
    await t.pumpWidget(const GetMaterialApp(home: Scaffold(body: VideosView())));
    await t.pump();
    expect(await rowsBuiltByJump(t, VideoTile), inInclusiveRange(5, 60));

    Get.to<void>(
      () => const VideoFolderView(),
      arguments: Get.find<VideosController>().folders.single,
      transition: Transition.noTransition,
    );
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(await rowsBuiltByJump(t, VideoTile), inInclusiveRange(5, 60));
    await close(t);
  });

  testWidgets('jumping to the end of a long history does not build every page on the way', (t) async {
    await t.runAsync(() async {
      Get.testMode = true;
      final main = await box(), pages = await box();
      final now = DateTime.now();
      await pages.write('history', [
        for (var i = 0; i < 1000; i++)
          {'u': 'about:page$i', 't': 'Page $i', 'a': now.subtract(Duration(hours: i)).millisecondsSinceEpoch},
      ]);
      await Get.put(BrowserStore(main, () async => pages)).loadHistory();
    });
    await t.pumpWidget(GetMaterialApp(home: HistoryPage(session: BrowserSession())));
    await t.pump();
    expect(find.text('Today'), findsOneWidget);
    expect(await rowsBuiltByJump(t, PageRow), inInclusiveRange(5, 60));
    expect(find.text('Page 999'), findsOneWidget);
    await close(t);
  });

  testWidgets('a row with a fixed height is as tall as it was by itself, in large text and Bangla too', (t) async {
    await t.runAsync(() async {
      // The app's own fonts: Bangla lines are taller than Latin ones.
      for (final (family, file) in [('Inter', 'Inter'), ('Hind Siliguri', 'HindSiliguri')]) {
        final font = FontLoader(family);
        for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
          final bytes = File('assets/fonts/$file-$weight.ttf').readAsBytesSync();
          font.addFont(Future.value(ByteData.sublistView(bytes)));
        }
        await font.load();
      }
      await music();
    });
    VideosController.newProvider = _Videos.new;
    Get.put(VideosController()); // the tiles watch its watched-so-far bars
    final day = DateTime(2026);
    final rows = <(Widget prototype, List<Widget> rows)>[
      (
        SongTile.prototype,
        [for (final s in Get.find<MusicController>().songs.take(2)) SongTile(track: s, onTap: () {})],
      ),
      (
        VideoTile.prototype,
        [
          const VideoItem(uri: 'a', title: 'Two lines of title, as long names of videos on a phone take them', size: 9),
          const VideoItem(uri: 'b', title: 'দুই লাইনের বাংলা নাম, ফোনের ভিডিওর লম্বা নামের মতো করে লেখা একটা নাম', size: 9),
        ].map((v) => VideoTile(video: v, onTap: () {})).toList(),
      ),
      (
        PageRow.prototype,
        [
          for (final title in ['A page', 'একটি পাতা'])
            PageRow(
              visit: PageVisit(url: 'about:x', title: title, at: day),
              onTap: () {},
              onRemove: () {},
            ),
        ],
      ),
    ];
    for (final scale in [1.0, 1.3, 2.0]) {
      for (final (prototype, real) in rows) {
        await t.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            theme: AppTheme.light,
            home: MediaQuery.withClampedTextScaling(
              minScaleFactor: scale,
              maxScaleFactor: scale,
              child: Scaffold(body: SingleChildScrollView(child: Column(children: <Widget>[prototype, ...real]))),
            ),
          ),
        );
        final type = find.byType(prototype.runtimeType);
        final height = t.getSize(type.first).height;
        for (var i = 1; i <= real.length; i++) {
          final own = t.getSize(type.at(i)).height;
          final reason = '${prototype.runtimeType} $i, text × $scale';
          expect(own, lessThanOrEqualTo(height + 0.5), reason: 'cut off: $reason');
          if (scale == 1.0) expect(own, closeTo(height, 1.5), reason: 'not as before: $reason');
        }
      }
    }
    await close(t);
  });
}
