import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/core/utils/startup_timing.dart';
import 'package:toomu/app/core/values/app_constants.dart';
import 'package:toomu/app/data/models/download_task.dart';
import 'package:toomu/app/services/app_services.dart';
import 'package:toomu/app/services/download_service.dart';
import 'package:toomu/app/services/storage_service.dart';

import 'support/download_harness.dart';
import 'support/temp_storage.dart';

/// The downloads list loads after the first frame: whatever comes in before that waits for it.
void main() {
  late DownloadHarness h;

  setUp(() async {
    h = DownloadHarness();
    await h.setUp();
  });
  tearDown(() => h.tearDown());

  DownloadTask saved(String id) => DownloadTask(
        id: id,
        title: 'Saved $id',
        kind: DownloadKind.file,
        extension: 'txt',
        filePath: '${h.root}/Files/$id.txt',
        createdAt: DateTime(2026),
        status: DownloadStatus.completed,
      );

  /// An app start whose first frame hasn't been drawn yet: the list loads when [frame] completes.
  DownloadService startBeforeFirstFrame(Completer<void> frame, {Future<StorageService> Function()? openStore}) {
    Get.delete<DownloadService>(force: true);
    return h.service = Get.put(DownloadService(openStore: openStore).init(after: frame.future));
  }

  test('a download added before the list finished loading is neither lost nor doubled', () async {
    await h.downloads.write(AppConstants.kDownloadTasks, [saved('old').toJson()]);
    final frame = Completer<void>();
    final s = startBeforeFirstFrame(frame);
    expect(s.loaded, isFalse);
    expect(s.tasks, isEmpty, reason: 'the first screen does not wait for the list');

    // A link shared at start-up, say.
    final adding = s.saveBytes(bytes: [1, 2, 3], fileName: 'note.txt');
    final restoring = s.restoreLibrary();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(s.tasks, isEmpty, reason: 'it waits for the saved list');

    frame.complete();
    final added = await adding;
    await restoring;
    await s.ready;
    expect(s.loaded, isTrue);
    expect(s.tasks.map((t) => t.id), unorderedEquals(['old', added.id]));
    final stored = (h.downloads.read<List>(AppConstants.kDownloadTasks) ?? const []).cast<Map>();
    expect(stored.map((t) => t['id']), unorderedEquals(['old', added.id]), reason: 'the saved list was not written over');
  });

  test('the saved downloads list shows after the app starts', () async {
    // As the app opens it: the list's own box, registered by AppServices once the first frame is up.
    final box = await tempBox('downloads_app_${DateTime.now().microsecondsSinceEpoch}', h.dir);
    await StorageService(box).write(AppConstants.kDownloadTasks, [saved('a').toJson(), saved('b').toJson()]);
    Get.delete<StorageService>(tag: StorageService.downloadsBox, force: true);
    final frame = Completer<void>();
    final s = startBeforeFirstFrame(
      frame,
      openStore: () => AppServices.openDownloads(StorageService.to, box: () async => box),
    );
    frame.complete();
    await s.ready;
    expect(s.tasks.map((t) => t.id), ['a', 'b'], reason: 'the saved list shows');
    expect(StorageService.downloads.read<List>(AppConstants.kDownloadTasks)?.length, 2);
    await flushBox(box);
  });

  test('a downloads list that failed to load is loaded again before the next download', () async {
    await h.downloads.write(AppConstants.kDownloadTasks, [saved('a').toJson(), saved('b').toJson()]);
    var opens = 0;
    final s = startBeforeFirstFrame(Completer<void>()..complete(), openStore: () async {
      if (opens++ == 0) throw StateError('box not ready');
      return h.downloads;
    });
    await s.ready;
    expect(s.tasks, isEmpty, reason: 'the first try failed');
    final added = await s.saveBytes(bytes: [1, 2, 3], fileName: 'note.txt');
    expect(s.tasks.map((t) => t.id), unorderedEquals(['a', 'b', added.id]));
    final stored = (h.downloads.read<List>(AppConstants.kDownloadTasks) ?? const []).cast<Map>();
    expect(stored.map((t) => t['id']), unorderedEquals(['a', 'b', added.id]), reason: 'nothing saved was lost');
  });

  test('a downloads list that failed to load shows a moment later without a download', () async {
    await h.downloads.write(AppConstants.kDownloadTasks, [saved('a').toJson()]);
    DownloadService.loadRetry = const Duration(milliseconds: 20);
    addTearDown(() => DownloadService.loadRetry = const Duration(seconds: 5));
    var opens = 0;
    final s = startBeforeFirstFrame(Completer<void>()..complete(), openStore: () async {
      if (opens++ == 0) throw StateError('box not ready');
      return h.downloads;
    });
    await s.ready;
    await DownloadHarness.until(() => s.tasks.isNotEmpty, what: 'the list loaded again');
    expect(s.tasks.map((t) => t.id), ['a']);
  });

  test('the downloads box is opened only after the first frame', () async {
    var opened = false;
    final frame = Completer<void>();
    final s = startBeforeFirstFrame(frame, openStore: () async {
      opened = true;
      return h.downloads;
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(opened, isFalse);
    expect(s.downloadRoot, '', reason: 'unknown until loaded, not an error');
    frame.complete();
    await s.ready;
    expect(opened, isTrue);
    expect(s.downloadRoot, h.root);
  });

  test('pausing everything before the list is in does not save an empty list over it', () async {
    await h.downloads.write(AppConstants.kDownloadTasks, [saved('a').toJson(), saved('b').toJson()]);
    final frame = Completer<void>();
    final s = startBeforeFirstFrame(frame);
    s.pauseAll();
    final cleaning = s.cleanTemporaryFiles();
    frame.complete();
    await cleaning;
    await s.ready;
    expect((h.downloads.read<List>(AppConstants.kDownloadTasks) ?? const []).length, 2);
    expect(s.tasks.map((t) => t.id), ['a', 'b']);
  });

  test('a download folder that cannot be made at start-up does not cost the saved list', () async {
    await h.downloads.write(AppConstants.kDownloadTasks, [saved('a').toJson(), saved('b').toJson()]);
    // The folder is unavailable for now (a file in its place stands for storage that can't be written).
    await Directory(h.root).delete(recursive: true);
    await File(h.root).writeAsString('x');
    final s = startBeforeFirstFrame(Completer<void>()..complete());
    await s.ready;
    expect(s.tasks.map((t) => t.id), ['a', 'b'], reason: 'the list does not need the folders');

    // Once the folder can be made, the next download makes it and the list keeps everything.
    await File(h.root).delete();
    final added = await s.saveBytes(bytes: [1, 2, 3], fileName: 'note.txt');
    final stored = (h.downloads.read<List>(AppConstants.kDownloadTasks) ?? const []).cast<Map>();
    expect(stored.map((t) => t['id']), unorderedEquals(['a', 'b', added.id]));
  });

  test('Settings > Storage still opens when the download folder could not be made at start-up', () async {
    await Directory(h.root).delete(recursive: true);
    await File(h.root).writeAsString('x'); // storage that can't be written for now
    final s = startBeforeFirstFrame(Completer<void>()..complete());
    await s.ready;
    expect(s.downloadRoot, '');
    // What the Storage page measures: nothing there yet, rather than an error that leaves it loading.
    expect(s.folders, (video: '', audio: '', files: ''));
  });

  test('a saved list that cannot be read is not written over', () async {
    await h.downloads.write(AppConstants.kDownloadTasks, 'from another version');
    final s = startBeforeFirstFrame(Completer<void>()..complete());
    await s.ready;
    await s.saveBytes(bytes: [1, 2, 3], fileName: 'note.txt');
    await s.clearCompleted();
    expect(h.downloads.read<Object>(AppConstants.kDownloadTasks), 'from another version');
  });

  test('the start-up line says how long the first frame took and what ran before it', () {
    expect(
      StartupTiming.firstFrameLine(
        sinceMain: const Duration(milliseconds: 400),
        beforeMain: const Duration(milliseconds: 350),
        steps: const [('storage', Duration(milliseconds: 30)), ('crash', Duration(milliseconds: 4))],
      ),
      '[Startup] first frame 750 ms after process start (350 ms before main, 400 ms in Dart); storage 30, crash 4 ms',
    );
    expect(StartupTiming.firstFrameLine(sinceMain: const Duration(milliseconds: 90), steps: const []),
        '[Startup] first frame 90 ms after main');
  });

  test('process age from /proc, with spaces in the process name', () {
    // Field 22 (start time) = 12345 ticks = 123.45 s after boot; uptime 125.00 s.
    final fields = List.filled(20, '0')..[18] = '12345'; // after the state (field 3)
    final stat = '4242 (ui thread x) S ${fields.join(' ')} 0 0';
    expect(StartupTiming.processAgeFrom(stat, '125.00 300.00\n'), const Duration(milliseconds: 1550));
    // A name may hold ") " too: the fields are counted from the last ')'.
    final odd = '4242 (x) S 1 (y) S ${fields.join(' ')} 0 0';
    expect(StartupTiming.processAgeFrom(odd, '125.00 300.00\n'), const Duration(milliseconds: 1550));
    expect(StartupTiming.processAgeFrom('garbage', '1.0'), isNull);
  });
}
