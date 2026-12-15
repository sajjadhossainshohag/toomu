import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/data/models/download_task.dart';
import 'package:get/get.dart';
import 'package:toomu/app/services/download_service.dart';
import 'package:toomu/app/services/permission_service.dart';

import 'support/download_harness.dart';

/// Android 13+ asks for videos and music separately: here only videos may be read.
class _VideosOnly extends PermissionService {
  bool music = false;
  @override
  Future<bool> canReadMedia({bool all = false}) async => !all || music;
}

/// Downloads live in Download/Toomu, which Android keeps when the app is uninstalled; the list of downloads
/// is app data, which goes with it.
void main() {
  late DownloadHarness h;

  setUp(() async {
    h = DownloadHarness();
    await h.setUp();
  });
  tearDown(() => h.tearDown());

  void file(String rel, {int bytes = 10}) => File('${h.root}/$rel')
    ..createSync(recursive: true)
    ..writeAsBytesSync(List.filled(bytes, 1));

  /// A reinstall: the files are still there, the app's storage starts empty.
  Future<void> reinstall() async {
    await h.downloads.remove(DownloadService.libraryRestoredKey);
    await h.downloads.remove('download_tasks');
    await h.start();
    await h.service.restoreLibrary();
  }

  test('downloads kept on the phone come back in Completed after reinstalling', () async {
    file('Video/Cats (720p).mp4');
    file('Video/Cats (720p) (1).mp4');
    file('Audio/Song.mp3');
    file('Files/manual.pdf');
    await reinstall();

    final done = h.service.tasks.where((t) => t.status.value == DownloadStatus.completed).toList();
    expect(done.map((t) => t.filePath.split('/').last).toSet(),
        {'Cats (720p).mp4', 'Cats (720p) (1).mp4', 'Song.mp3', 'manual.pdf'});
    final cats = done.firstWhere((t) => t.filePath.endsWith('Cats (720p).mp4'));
    expect(cats.title, 'Cats');
    expect(cats.qualityLabel, '720p');
    expect(cats.kind, DownloadKind.video);
    expect(done.firstWhere((t) => t.filePath.endsWith('.mp3')).kind, DownloadKind.audio);
    expect(done.firstWhere((t) => t.filePath.endsWith('.pdf')).kind, DownloadKind.file);
  });

  test('partial, hidden and subtitle files are not restored as downloads', () async {
    file('Video/Movie.mp4');
    file('Video/Movie.en.srt');
    file('Video/Movie.mp4.part');
    file('Video/.merging_1.mp4');
    file('Video/.nomedia', bytes: 0);
    file('Audio/cover.jpg');
    await reinstall();
    expect(h.service.tasks.map((t) => t.filePath.split('/').last), ['Movie.mp4']);
  });

  test('restoring runs once: a file taken off the list stays off after a restart', () async {
    file('Video/Movie.mp4');
    await reinstall();
    expect(h.service.tasks, hasLength(1));
    await h.service.remove(h.service.tasks.single);
    await h.start();
    await h.service.restoreLibrary();
    expect(h.service.tasks, isEmpty);
  });

  test('an app updated from an older version keeps its own list, files removed from it stay off', () async {
    file('Video/Kept.mp4');
    final t = await h.service.saveBytes(bytes: [1, 2, 3], fileName: 'Listed.mp4');
    await h.downloads.remove(DownloadService.libraryRestoredKey); // older versions never set it
    await h.start();
    await h.service.restoreLibrary();
    expect(h.service.tasks.map((x) => x.filePath), [t.filePath]);
  });

  test('a probe file left in the download folder is swept as a temporary file', () async {
    file('.probe-123-456', bytes: 2);
    await h.service.cleanTemporaryFiles();
    expect(File('${h.root}/.probe-123-456').existsSync(), isFalse);
  });

  test('an app updated with an emptied list keeps it empty: cleared downloads do not come back', () async {
    file('Video/Cleared.mp4');
    await h.downloads.write('download_tasks', <Object>[]); // what an older version saved after "Clear completed"
    await h.downloads.remove(DownloadService.libraryRestoredKey);
    await h.start();
    await h.service.restoreLibrary();
    expect(h.service.tasks, isEmpty);
  });

  test('a new install that downloads before it may read the old files still gets them after a restart', () async {
    await h.service.saveBytes(bytes: [1, 2], fileName: 'New.mp4'); // a list is saved now
    file('Video/Old.mp4');
    await h.downloads.write(DownloadService.libraryRestoredKey, false); // the new install couldn't read them yet
    await h.start();
    // h.start() already ran the restore once it could read (on this host it always can).
    expect(h.service.tasks.map((t) => t.title), ['New', 'Old']);
  });

  test('a file restored on Windows is titled by its name, not its whole path', () {
    final t = DownloadService.restoredTask((
      path: r'C:\Users\me\Downloads\Toomu\Video\Cats (720p).mp4',
      kind: DownloadKind.video,
      size: 10,
      modified: DateTime(2026),
    ));
    expect(t.title, 'Cats');
    expect(t.qualityLabel, '720p');
  });

  test('music from the earlier install still comes back when only videos were allowed at first', () async {
    final perms = _VideosOnly();
    Get.delete<PermissionService>(force: true);
    Get.put<PermissionService>(perms);
    file('Video/Old.mp4');
    await reinstall();
    expect(h.service.tasks.map((t) => t.title), ['Old']);

    // Music is allowed later: Android now shows the music files to Toomu.
    file('Audio/Song.mp3');
    perms.music = true;
    perms.mediaGrants.value++;
    await DownloadHarness.until(() => h.service.tasks.length == 2, what: 'the music to be restored');
    expect(h.service.tasks.map((t) => t.title).toSet(), {'Old', 'Song'});
  });
  test('music the permission was hiding comes back though its folder looks unchanged', () async {
    // Android doesn't change a folder when a grant lets Toomu see more of it: the same folder, same time.
    Future<void> sameFolderTime(String rel) async {
      final r = await Process.run('touch', ['-m', '-d', '@1700000000', '${h.root}/$rel']);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    }

    final perms = _VideosOnly();
    Get.delete<PermissionService>(force: true);
    Get.put<PermissionService>(perms);
    file('Video/Old.mp4');
    Directory('${h.root}/Audio').createSync(recursive: true);
    await sameFolderTime('Audio');
    await reinstall();
    expect(h.service.tasks.map((t) => t.title), ['Old'], reason: 'the music is hidden for now');

    // Music is allowed: the song was there all along, now Toomu may see it.
    file('Audio/Song.mp3');
    await sameFolderTime('Audio');
    perms.music = true;
    perms.mediaGrants.value++;
    await DownloadHarness.until(() => h.service.tasks.length == 2, what: 'the music to be restored');
    expect(h.service.tasks.map((t) => t.title).toSet(), {'Old', 'Song'});
  });
}
