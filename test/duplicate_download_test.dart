import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/formatters.dart';
import 'package:toomu/app/data/models/download_task.dart';
import 'package:toomu/app/services/download_service.dart';

/// Downloading something that is already in Downloads asks first instead of saving a second copy.
void main() {
  DownloadTask task(
    String id, {
    String videoId = '',
    String? url,
    String title = 'A video',
    DownloadKind kind = DownloadKind.video,
    DownloadStatus status = DownloadStatus.completed,
  }) =>
      DownloadTask(
        id: id,
        title: title,
        videoId: videoId,
        url: url,
        kind: kind,
        extension: 'mp4',
        filePath: '/d/$id.mp4',
        createdAt: DateTime(2026),
        status: status,
      );

  DownloadTask? dup(List<DownloadTask> tasks,
          {String videoId = '', String? url, String? title, DownloadKind? kind, Set<String> missing = const {}}) =>
      DownloadService.duplicateOf(tasks,
          videoId: videoId, url: url, title: title, kind: kind, exists: (p) => !missing.contains(p));

  test('the same YouTube video downloaded before is found, by id', () {
    final t = task('1', videoId: 'abc');
    expect(dup([t], videoId: 'abc', kind: DownloadKind.video), t);
    expect(dup([t], videoId: 'xyz', kind: DownloadKind.video), isNull);
  });

  test('its sound only is a different download from the video', () {
    expect(dup([task('1', videoId: 'abc')], videoId: 'abc', kind: DownloadKind.audio), isNull);
  });

  test('a finished download whose file was deleted is not a duplicate', () {
    expect(dup([task('1', videoId: 'abc')], videoId: 'abc', kind: DownloadKind.video, missing: {'/d/1.mp4'}), isNull);
  });

  test('a paused or failed download of it counts; a canceled one does not', () {
    final paused = task('1', videoId: 'abc', status: DownloadStatus.paused);
    expect(dup([paused], videoId: 'abc', kind: DownloadKind.video), paused);
    expect(dup([task('2', videoId: 'abc', status: DownloadStatus.canceled)], videoId: 'abc', kind: DownloadKind.video),
        isNull);
  });

  test('a link downloaded before is found whatever its kind, ignoring the #fragment', () {
    final t = task('1', url: 'https://x.com/f.zip', kind: DownloadKind.file);
    expect(dup([t], url: 'https://x.com/f.zip#top'), t);
    expect(dup([t], url: 'https://x.com/g.zip'), isNull);
  });

  test('a file brought back after a reinstall is matched by its title', () {
    // Its file name was made from the title (no ':' in file names), with the quality after it.
    final saved = DownloadService.restoredTask((
      path: '/d/${Formatters.fileName('My song: live')} (720p).mp4',
      kind: DownloadKind.video,
      size: 1,
      modified: DateTime(2026),
    ));
    expect(dup([saved], videoId: 'abc', title: 'My song: live', kind: DownloadKind.video), isNotNull,
        reason: 'title "${saved.title}"');
    expect(dup([task('2', title: 'My song: live')], videoId: 'abc', title: 'My song: live', kind: DownloadKind.video),
        isNull, reason: 'only restored files, which have no id, match by title');
  });
}
