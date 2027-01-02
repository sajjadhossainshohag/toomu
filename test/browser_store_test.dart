import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/modules/browser/address.dart';
import 'package:toomu/app/services/browser_store.dart';
import 'package:toomu/app/services/storage_service.dart';

import 'support/temp_storage.dart';

void main() {
  late Directory dir;
  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  var n = 0;
  Future<StorageService> box() async => StorageService(await tempBox('browser_${n++}', dir));

  /// A store over [main] (tabs, bookmarks) and [history] (its own box).
  BrowserStore store(StorageService main, StorageService history) => BrowserStore(main, () async => history);

  test('history and bookmarks are still there after a restart', () async {
    final main = await box();
    final hist = await box();
    final a = store(main, hist);
    await a.loadHistory();
    a
      ..visit('https://a.com/', '')
      ..retitle('https://a.com/', 'Alpha')
      ..toggleBookmark('https://b.com/', 'Beta');
    a.onClose(); // app closing: the pending history write happens now

    final b = store(main, hist);
    await b.loadHistory();
    expect(b.history.entries.single.title, 'Alpha');
    expect(b.bookmarks.has('https://b.com'), isTrue);
  });

  test('history lives in its own box: saving tabs never rewrites it', () async {
    final main = await box();
    final hist = await box();
    final s = store(main, hist);
    await s.loadHistory();
    s.visit('https://a.com/', 'A');
    s.onClose();
    s.saveTabs([(url: 'https://a.com/', title: 'A')], 0);
    expect(main.read<dynamic>('history'), isNull);
    expect(hist.read<List<dynamic>>('history'), hasLength(1));
    expect(hist.read<dynamic>('tabs'), isNull);
  });

  test('history is not read until the browser needs it', () async {
    var opened = 0;
    final hist = await box();
    final s = BrowserStore(await box(), () async {
      opened++;
      return hist;
    });
    s.savedTabs;
    s.bookmarks.items;
    expect(opened, 0);
    await Future.wait([s.loadHistory(), s.loadHistory()]);
    expect(opened, 1, reason: 'read once');
  });

  test('a history read that failed once is tried again, and visits never throw', () async {
    final hist = await box();
    var attempts = 0;
    final s = BrowserStore(await box(), () async {
      if (++attempts == 1) throw const FileSystemException('disk busy');
      return hist;
    });
    final errors = <Object>[];
    await runZonedGuarded(() async {
      s.visit('https://a.com/', 'A'); // first read fails: logged, not thrown
      await Future<void>.delayed(Duration.zero);
    }, (e, _) => errors.add(e));
    expect(errors, isEmpty);
    await s.loadHistory(); // tried again
    expect(attempts, 2);
    expect(s.history.entries.map((v) => v.url), ['https://a.com/'], reason: 'the early visit is kept');
  });

  test('pages visited while history is still loading are kept, newest first', () async {
    final hist = await box();
    await hist.write('history', [
      {'u': 'https://old.com/', 't': 'Old', 'a': 1000},
    ]);
    final gate = Completer<void>();
    final s = BrowserStore(await box(), () async {
      await gate.future;
      return hist;
    });
    s.visit('https://new.com/', 'New'); // starts the load
    s.onClose(); // nothing may be written over the saved history yet
    expect(hist.read<List<dynamic>>('history'), hasLength(1));
    gate.complete();
    await s.loadHistory();
    expect(s.history.entries.map((v) => v.title), ['New', 'Old']);
    s.onClose();
    expect(hist.read<List<dynamic>>('history'), hasLength(2));
  });

  test('history is written once for a burst of page events, not on each', () async {
    final hist = await box();
    final s = store(await box(), hist);
    await s.loadHistory();
    final before = s.historyVersion.value;
    s
      ..visit('https://a.com/', '')
      ..retitle('https://a.com/', 'A')
      ..retitle('https://a.com/', 'A'); // unchanged: nothing to do
    expect(hist.read<List<dynamic>>('history'), isNull, reason: 'not yet: waits for the burst to end');
    expect(s.historyVersion.value, before + 2, reason: 'screens update at once, but not for no change');
    await Future<void>.delayed(const Duration(milliseconds: 2100));
    expect(hist.read<List<dynamic>>('history'), hasLength(1));
  });

  group('a long history', () {
    List<Map<String, Object>> many(int n) => [
      for (var i = 0; i < n; i++) {'u': 'https://old$i.com/', 't': 'Old $i', 'a': 1000000 - i},
    ];

    test('a page visited is saved without writing the thousands before it again', () async {
      final main = await box(), hist = await box();
      await hist.write('history', many(2500));
      final before = hist.read<List<dynamic>>('history');
      final s = store(main, hist);
      await s.loadHistory();
      s
        ..visit('https://new.com/', '')
        ..retitle('https://new.com/', 'New')
        ..onClose();
      expect(hist.read<List<dynamic>>('history'), same(before), reason: 'not written again');

      final again = store(main, hist);
      await again.loadHistory();
      expect(again.history.entries, hasLength(2501));
      expect(again.history.entries.first.title, 'New');
      expect(again.history.entries[1].title, 'Old 0');
    });

    test('many pages over several starts all stay, in order, each once', () async {
      final main = await box(), hist = await box();
      await hist.write('history', many(1000));
      for (var start = 0; start < 6; start++) {
        final s = store(main, hist);
        await s.loadHistory();
        for (var i = 0; i < 45; i++) {
          s.visit('https://p$start-$i.com/', 'P $start $i');
          if (i % 10 == 0) s.onClose();
        }
        s.onClose();
      }
      final s = store(main, hist);
      await s.loadHistory();
      expect(s.history.entries, hasLength(1000 + 6 * 45));
      expect(s.history.entries.take(270).map((v) => v.title), [
        for (var start = 5; start >= 0; start--)
          for (var i = 44; i >= 0; i--) 'P $start $i',
      ]);
      expect(s.history.entries.skip(270).map((v) => v.title), [for (var i = 0; i < 1000; i++) 'Old $i']);
    });

    test('the newest page opened again after a restart is not listed twice', () async {
      final main = await box(), hist = await box();
      await hist.write('history', [
        {'u': 'https://a.com/', 't': 'A', 'a': DateTime.now().millisecondsSinceEpoch - 60000},
        ...many(1000),
      ]);
      final s = store(main, hist);
      await s.loadHistory();
      s
        ..visit('https://a.com/', 'A again')
        ..onClose();
      final again = store(main, hist);
      await again.loadHistory();
      expect(again.history.entries, hasLength(1001));
      expect(again.history.entries.first.title, 'A again');
    });

    test('a page reopened now and then over hours is still one row after a restart', () async {
      final main = await box(), hist = await box();
      final at = DateTime.now().millisecondsSinceEpoch;
      await hist.write('history', [
        {'u': 'https://a.com/', 't': 'A', 'a': at - 29 * 60000},
        ...many(1000),
      ]);
      var s = store(main, hist);
      await s.loadHistory();
      s
        ..visit('https://a.com/', 'A')
        ..onClose();
      // As if its first visit had been two hours ago, each next one within half an hour of the last.
      await hist.write('history', [
        {'u': 'https://a.com/', 't': 'A', 'a': at - 120 * 60000},
        ...many(1000),
      ]);
      s = store(main, hist);
      await s.loadHistory();
      expect(s.history.entries, hasLength(1001));
    });

    test('a visit removed, and a history cleared, do not come back', () async {
      final main = await box(), hist = await box();
      await hist.write('history', many(1000));
      var s = store(main, hist);
      await s.loadHistory();
      s
        ..visit('https://new.com/', 'New')
        ..visit('https://secret.com/', 'Secret')
        ..onClose();
      s = store(main, hist);
      await s.loadHistory();
      s
        ..removeVisit(s.history.entries.first)
        ..onClose();
      s = store(main, hist);
      await s.loadHistory();
      expect(s.history.entries.first.title, 'New');
      expect(s.history.entries, hasLength(1001));

      s.visit('https://more.com/', 'More');
      await s.clearHistory();
      s.onClose();
      s = store(main, hist);
      await s.loadHistory();
      expect(s.history.entries, isEmpty);
      expect('${main.read<dynamic>('recent_visits')}', isNot(contains('com')), reason: 'nothing left on disk either');
    });
  });

  test('clearing history waits for it to load, so nothing comes back', () async {
    final hist = await box();
    await hist.write('history', [
      {'u': 'https://old.com/', 't': 'Old', 'a': 1000},
    ]);
    final s = store(await box(), hist);
    await s.clearHistory();
    await Future<void>.delayed(Duration.zero);
    expect(s.history.entries, isEmpty);
    expect(hist.read<List<dynamic>>('history'), isEmpty);
  });

  test('open tabs and the shown one come back next time', () async {
    final main = await box();
    store(main, await box()).saveTabs([(url: 'https://a.com/', title: 'A'), (url: newTabUrl, title: 'New tab')], 1);
    final back = store(main, await box()).savedTabs;
    expect(back.tabs.map((t) => t.url), ['https://a.com/', newTabUrl]);
    expect(back.tabs.first.title, 'A');
    expect(back.active, 1);
  });

  test('first time: no saved tabs', () async {
    final saved = store(await box(), await box()).savedTabs;
    expect(saved.tabs, isEmpty);
  });

  test('find in page counter', () {
    expect(findCount(2, 5), '2/5');
    expect(findCount(0, 0), '0/0');
  });
}
