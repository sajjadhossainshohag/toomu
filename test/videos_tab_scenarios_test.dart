import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/data/providers/local_video_provider.dart';
import 'package:toomu/app/modules/videos/controllers/videos_controller.dart';
import 'package:toomu/app/services/download_service.dart';
import 'package:toomu/app/services/permission_service.dart';
import 'package:toomu/app/services/video_session_service.dart';

import 'support/temp_storage.dart';

/// The Videos tab as people use it: the phone's folders, sorting, searching, deleting. The phone's video
/// library is [_Library] (MediaStore gives each video its folder's name only, as Android's bucket name).

class _Library extends LocalVideoProvider {
  _Library(this.onPhone);

  final List<VideoItem> onPhone;
  bool allow = true;

  @override
  Future<List<VideoItem>> videos() async => [...onPhone];

  @override
  Future<bool> delete(List<int> ids) async {
    if (!allow) return false;
    for (final v in onPhone.where((v) => ids.contains(v.id))) {
      File(v.path!).deleteSync();
    }
    onPhone.removeWhere((v) => ids.contains(v.id));
    return true;
  }
}

class _Allowed extends PermissionService {
  @override
  Future<bool> requestVideo() async => true;
}

class _Downloads extends DownloadService {
  final forgotten = <String>[];

  @override
  Future<void> forgetFile(String path) async => forgotten.add(path);
}

class _Player extends VideoSessionService {
  final stopped = <String>[];

  @override
  Future<void> stopIfPlaying(Iterable<String> paths) async => stopped.addAll(paths);
}

void main() {
  late Directory dir;
  var ids = 0;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  /// A video file on the phone, as MediaStore reports it.
  VideoItem video(String name, {String folder = '/storage/emulated/0/Movies', int? added, int size = 1000, int secs = 60}) {
    final id = ++ids;
    final file = File('${dir.path}$folder/$name.mp4')..createSync(recursive: true);
    return VideoItem.fromMediaStore({
      'id': id,
      'uri': 'content://media/external/video/media/$id',
      'name': '$name.mp4',
      'path': file.path,
      'duration': secs * 1000,
      'size': size,
      'dateAdded': added ?? id,
      'folder': folder.split('/').last,
    });
  }

  Future<(VideosController, _Library)> videosTab(List<VideoItem> list) async {
    Get.testMode = true;
    Get.put<PermissionService>(_Allowed());
    Get.put<DownloadService>(_Downloads());
    Get.put<VideoSessionService>(_Player());
    final library = _Library(list);
    VideosController.newProvider = () => library;
    final c = Get.put(VideosController());
    await c.load();
    addTearDown(Get.reset);
    return (c, library);
  }

  // Widget tests first: a plain test's controller leaves its after-the-first-frame load waiting for a frame.
  testWidgets('a delete the phone refuses keeps the video', (tester) async {
    await tester.runAsync(() async {
      final clip = video('Keep');
      final (c, library) = await videosTab([clip]);
      library.allow = false;
      await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
      c.selection.ids.add(clip.uri);
      final deleting = c.deleteSelected();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      await deleting;
      expect(c.videos.map((v) => v.title), ['Keep']);
      expect((Get.find<VideoSessionService>() as _Player).stopped, isEmpty);
    });
  });

  testWidgets('deleting the video that plays stops it and takes its download row away', (tester) async {
    await tester.runAsync(() async {
      final clip = video('Clip');
      final (c, library) = await videosTab([clip, video('Other')]);
      await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
      c.selection.ids.add(clip.uri);
      final deleting = c.deleteSelected();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      await deleting;
      expect(c.videos.map((v) => v.title), ['Other']);
      expect((Get.find<VideoSessionService>() as _Player).stopped, [clip.path]);
      expect((Get.find<DownloadService>() as _Downloads).forgotten, [clip.path]);
      expect(c.selection.ids, isEmpty);
    });
  });

  test('two folders with the same name (phone and SD card camera) stay apart', () async {
    final (c, _) = await videosTab([
      video('Birthday', folder: '/storage/emulated/0/DCIM/Camera'),
      video('Beach', folder: '/storage/1234-ABCD/DCIM/Camera'),
      video('Trailer', folder: '/storage/emulated/0/Movies'),
    ]);
    final cameras = c.folders.where((f) => f.name == 'Camera').toList();
    expect(cameras, hasLength(2));
    expect(cameras.map((f) => f.videos.single.title).toSet(), {'Birthday', 'Beach'});
  });

  test('sorted by name, episodes come in order (2 before 10)', () async {
    final (c, _) = await videosTab([
      for (final n in [10, 2, 1, 11, 3]) video('Show Episode $n', folder: '/storage/emulated/0/Show'),
    ]);
    c.sort.value = VideoSort.name;
    expect(c.videos.map((v) => v.title), [
      for (final n in [1, 2, 3, 10, 11]) 'Show Episode $n',
    ]);
    expect(c.folders.single.videos.map((v) => v.title).first, 'Show Episode 1');
  });

  test('the other sorts: newest, largest, longest first', () async {
    final (c, _) = await videosTab([
      video('Old big', added: 1, size: 900, secs: 30),
      video('New small', added: 3, size: 100, secs: 10),
      video('Mid long', added: 2, size: 500, secs: 99),
    ]);
    expect(c.videos.first.title, 'New small');
    c.sort.value = VideoSort.size;
    expect(c.videos.first.title, 'Old big');
    c.sort.value = VideoSort.duration;
    expect(c.videos.first.title, 'Mid long');
  });

  test('search finds a video by its name or its folder', () async {
    final (c, _) = await videosTab([
      video('Holiday', folder: '/storage/emulated/0/Movies'),
      video('Lecture 1', folder: '/storage/emulated/0/Telegram Video'),
    ]);
    c.query.value = 'holi';
    await Future<void>.delayed(const Duration(milliseconds: 260));
    expect(c.videos.map((v) => v.title), ['Holiday']);
    c.query.value = 'telegram';
    await Future<void>.delayed(const Duration(milliseconds: 260));
    expect(c.videos.map((v) => v.title), ['Lecture 1']);
  });
}
