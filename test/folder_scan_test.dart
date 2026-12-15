import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/folder_scan.dart';
import 'package:toomu/app/modules/settings/views/storage_page.dart' show measurePath;

/// Settings → Storage measures again after each cleanup: folders that didn't change aren't walked again,
/// and the sizes stay right when files come and go.
void main() {
  late Directory tmp;
  late int clock;

  // Listings look settled: the scan's clock runs ahead of the folders' times.
  int later() => clock;
  Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 20)); // a new folder time

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('toomu_scan_');
    clock = DateTime.now().millisecondsSinceEpoch + 60 * 1000;
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  void file(String rel, int bytes) => File('${tmp.path}/$rel')
    ..createSync(recursive: true)
    ..writeAsBytesSync(List.filled(bytes, 1));

  FolderScan again(FolderScan last) => FolderScan(last.known, later);

  test('an unchanged tree is not listed again and measures the same', () {
    file('a/1.jpg', 10);
    file('a/b/2.jpg', 20);
    file('a/b/c/.hidden', 5);
    final first = FolderScan(null, later);
    expect(first.measure('${tmp.path}/a'), (bytes: 35, files: 2));
    expect(first.listed, 3);
    expect(first.measure('${tmp.path}/a'), measurePath('${tmp.path}/a'));

    final second = again(first);
    expect(second.measure('${tmp.path}/a'), (bytes: 35, files: 2));
    expect(second.listed, 0);
  });

  test('files added, deleted or renamed deep inside are seen; only their folder is listed again', () async {
    file('a/1.jpg', 10);
    file('a/b/2.jpg', 20);
    final first = FolderScan(null, later)..measure('${tmp.path}/a');
    await tick();
    file('a/b/3.jpg', 30);
    File('${tmp.path}/a/b/2.jpg').renameSync('${tmp.path}/a/b/2b.jpg');
    final second = again(first);
    expect(second.measure('${tmp.path}/a'), (bytes: 60, files: 3));
    expect(second.listed, 1, reason: 'only a/b changed');

    await tick();
    File('${tmp.path}/a/b/3.jpg').deleteSync();
    Directory('${tmp.path}/a/b').deleteSync(recursive: true);
    final third = again(second);
    expect(third.measure('${tmp.path}/a'), (bytes: 10, files: 1));
    expect(third.measure('${tmp.path}/a'), measurePath('${tmp.path}/a'));
  });

  test('a folder changed just before it was listed is listed again (a file may still have been written)', () {
    file('a/1.jpg', 10);
    clock = DateTime.now().millisecondsSinceEpoch; // listed right after the change
    final first = FolderScan(null, later)..measure('${tmp.path}/a');
    File('${tmp.path}/a/1.jpg').writeAsBytesSync(List.filled(15, 1)); // grew in place: the folder's time stays
    clock += 60 * 1000;
    final second = again(first);
    expect(second.measure('${tmp.path}/a'), (bytes: 15, files: 1));
    expect(second.listed, 1);
  });

  test('a listing is trusted only for a few minutes: files rewritten in place show up after that', () {
    file('a/1.jpg', 10);
    final first = FolderScan(null, later)..measure('${tmp.path}/a');
    File('${tmp.path}/a/1.jpg').writeAsBytesSync(List.filled(15, 1));
    expect(again(first).measure('${tmp.path}/a').bytes, 10, reason: 'within the time limit');
    clock += FolderScan.maxAge.inMilliseconds;
    expect(again(first).measure('${tmp.path}/a').bytes, 15);
  });

  test('download folders: hidden and partial files are not counted; sizes of files come from the listing', () {
    file('Video/Movie (720p).mp4', 100);
    file('Video/Next.mp4.part', 50);
    file('Video/.nomedia', 0);
    final scan = FolderScan(null, later);
    expect(scan.measureDownloads('${tmp.path}/Video'), (bytes: 100, files: 1));
    expect(scan.sizeOf('${tmp.path}/Video/Movie (720p).mp4'), 100);
    expect(scan.sizeOf('${tmp.path}/Audio/x.mp3'), isNull);
    expect(scan.measureDownloads('${tmp.path}/Missing'), (bytes: 0, files: 0));
  });

  test('a file deleted from a folder this scan did not look at is not shown with its old size', () {
    file('Old/Movie.mp4', 100);
    final first = FolderScan(null, later)..measureDownloads('${tmp.path}/Old');
    File('${tmp.path}/Old/Movie.mp4').deleteSync();
    // A later look at other folders only: Old's listing is remembered but not checked.
    final second = again(first)..measureDownloads('${tmp.path}/Video');
    expect(second.sizeOf('${tmp.path}/Old/Movie.mp4'), isNull);
  });

  test('what one scan saw is kept for the next, on another isolate', () async {
    FolderScans.forget();
    file('a/1.jpg', 10);
    final path = '${tmp.path}/a';
    final first = await FolderScans.run((scan) => (scan.measure(path), scan.listed));
    expect(first, ((bytes: 10, files: 1), 1));
    // The real clock: listed just now, so not yet trusted; the remembered listing is there all the same.
    final second = await FolderScans.run((scan) => scan.known.containsKey(path));
    expect(second, isTrue);
    FolderScans.forget();
  });
}
