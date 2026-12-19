import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/open_files.dart';

void main() {
  final t0 = DateTime(2026, 12, 15, 23, 7);

  /// A movie playing [minutes] with a check every minute: Flutter's video texture leaves [perMinute] files
  /// (frame fences) open, which a Java collection closes (or doesn't, with [collectHelps] false) and a picture
  /// refresh closes when [refreshHelps]. Returns the most files ever open and the steps taken.
  ({int most, List<OpenFilesAction> steps}) play({
    required int minutes,
    required int perMinute,
    bool collectHelps = true,
    bool refreshHelps = true,
    int limit = 32768,
  }) {
    final guard = OpenFilesGuard();
    const base = 420; // the app's own files
    var leaked = 0;
    var most = 0;
    final steps = <OpenFilesAction>[];
    for (var m = 1; m <= minutes; m++) {
      leaked += perMinute;
      final open = base + leaked;
      if (open > most) most = open;
      final step = guard.check(open, limit: limit, now: t0.add(Duration(minutes: m)));
      steps.add(step);
      if (step == OpenFilesAction.collect && collectHelps) leaked = 0;
      if (step == OpenFilesAction.refresh && (collectHelps || refreshHelps)) leaked = 0;
    }
    return (most: most, steps: steps);
  }

  test('a movie that leaks a file per frame is cleaned up before the app runs out of files', () {
    // HONOR, Android 17: a 24 fps movie died after ~22 minutes every time ("status=-24", too many open files).
    final r = play(minutes: 120, perMinute: 24 * 60);
    expect(r.most, lessThan(32768 * 0.3));
    expect(r.steps, contains(OpenFilesAction.collect));
    expect(r.steps, isNot(contains(OpenFilesAction.refresh)));
  });

  test('a 60 fps video leaking a file per frame never gets near the limit either', () {
    final r = play(minutes: 120, perMinute: 60 * 60);
    expect(r.most, lessThan(32768 * 0.3));
  });

  test('a movie that leaks a file per frame is refreshed before the app runs out of files when collecting does not help', () {
    final r = play(minutes: 120, perMinute: 24 * 60, collectHelps: false);
    expect(r.steps, contains(OpenFilesAction.refresh));
    expect(r.most, lessThan(32768 * 0.7));
  });

  test('a video that opens no more files is left alone', () {
    final guard = OpenFilesGuard();
    for (var m = 1; m <= 180; m++) {
      expect(guard.check(400 + (m % 3) * 20, limit: 32768, now: t0.add(Duration(minutes: m))), OpenFilesAction.none);
    }
  });

  test('a refresh that did not help is not repeated every minute', () {
    final guard = OpenFilesGuard();
    final steps = [
      for (var m = 0; m < 5; m++) guard.check(21000 + m * 1440, limit: 32768, now: t0.add(Duration(minutes: m))),
    ];
    expect(steps.first, OpenFilesAction.refresh);
    expect(steps.skip(1), everyElement(OpenFilesAction.collect));
  });

  test('without a known limit Android\'s usual 32768 is assumed', () {
    expect(OpenFilesGuard().check(20000, now: t0), OpenFilesAction.refresh);
  });

  test('open files are grouped by kind: frame fences, buffers, sockets, pipes, devices, files', () {
    expect(OpenFiles.kindOf('anon_inode:sync_file'), 'sync_file');
    expect(OpenFiles.kindOf('anon_inode:dmabuf'), 'dmabuf');
    expect(OpenFiles.kindOf('/dmabuf:'), 'dmabuf');
    expect(OpenFiles.kindOf('anon_inode:[eventfd]'), 'eventfd');
    expect(OpenFiles.kindOf('socket:[123456]'), 'socket');
    expect(OpenFiles.kindOf('pipe:[98765]'), 'pipe');
    expect(OpenFiles.kindOf('/dev/binderfs/binder'), '/dev/binderfs/binder');
    expect(OpenFiles.kindOf('/storage/emulated/0/Download/Toomu/movie.mkv'), 'files');
  });

  test('the census line names the count, the limit and the 3 commonest kinds', () {
    const c = FdCensus(open: 31012, limit: 32768, kinds: {'socket': 64, 'sync_file': 30480, 'pipe': 20, 'dmabuf': 212});
    expect(c.line, 'open files 31012/32768 (sync_file 30480, dmabuf 212, socket 64)');
  });

  test('the soft limit is read from /proc/self/limits', () {
    const limits = 'Limit                     Soft Limit           Hard Limit           Units     \n'
        'Max processes             25632                25632                processes \n'
        'Max open files            32768                32768                files     \n';
    expect(OpenFiles.softLimit(limits), 32768);
    expect(OpenFiles.softLimit('nothing here'), isNull);
  });

  test('the census counts and samples the open-file links of a folder', () {
    final dir = Directory.systemTemp.createTempSync('fd');
    addTearDown(() => dir.deleteSync(recursive: true));
    for (var i = 0; i < 900; i++) {
      Link('${dir.path}/$i').createSync(i.isEven ? 'anon_inode:sync_file' : 'socket:[$i]');
    }
    final limits = File('${dir.path}.limits')..writeAsStringSync('Max open files            1024                 4096                 files\n');
    addTearDown(limits.deleteSync);
    final c = OpenFiles.countNow(dir: dir.path, limits: limits.path);
    expect(c.open, 900);
    expect(c.limit, 1024);
    // An estimate from 400 of the 900 links, in whatever order the disk lists them: about ±17 typically, so a
    // ±30 bound failed now and then on CI (416). 10 % still catches a wrong count or a skewed sample.
    expect(c.kind('sync_file'), closeTo(450, 90));
    expect(c.kind('socket'), closeTo(450, 90));
  }, skip: Platform.isWindows);
}
