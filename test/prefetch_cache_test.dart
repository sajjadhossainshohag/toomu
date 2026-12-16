import 'dart:async';

import 'package:flutter/gestures.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/prefetch_cache.dart';
import 'package:toomu/app/data/models/yt_info.dart';
import 'package:toomu/app/data/providers/youtube_provider.dart';
import 'package:toomu/app/widgets/press_start.dart';

/// A finger pressing a video card starts its lookup before the tap; the tap joins it.
void main() {
  group('PrefetchCache', () {
    late DateTime now;
    late PrefetchCache<String, int> cache;
    late int started;
    late List<PrefetchSignal> signals;

    Future<int> Function(PrefetchSignal) lookup(Completer<int> c) => (s) {
          started++;
          signals.add(s);
          return c.future;
        };

    setUp(() {
      now = DateTime(2026, 12, 1);
      cache = PrefetchCache(ttl: const Duration(seconds: 45), maxEntries: 3, now: () => now);
      started = 0;
      signals = [];
    });

    test('the tap takes the lookup the press started instead of starting another', () async {
      final c = Completer<int>();
      cache.prefetch('a', lookup(c));
      cache.prefetch('a', lookup(c)); // pressed again
      final taken = cache.take('a');
      expect(taken, isNotNull);
      c.complete(7);
      expect(await taken, 7);
      expect(started, 1);
      // Done answers are reused too, within the time limit.
      now = now.add(const Duration(seconds: 30));
      expect(await cache.take('a'), 7);
    });

    test('a prefetch older than the time limit is not reused', () async {
      cache.prefetch('a', lookup(Completer<int>()..complete(1)));
      now = now.add(const Duration(seconds: 45));
      expect(cache.take('a'), isNull);
      expect(cache.has('a'), isFalse);
      cache.prefetch('a', lookup(Completer<int>()..complete(2)));
      expect(started, 2);
    });

    test('a press that becomes a scroll stops its lookup and the tap starts fresh', () async {
      final c = Completer<int>();
      cache.prefetch('a', lookup(c));
      cache.cancel('a');
      expect(signals.single.cancelled, isTrue);
      expect(cache.take('a'), isNull);
      c.complete(1);
    });

    test('cancel leaves a lookup a tap already took, and a finished one', () async {
      final c = Completer<int>();
      cache.prefetch('a', lookup(c));
      final taken = cache.take('a')!;
      cache.cancel('a');
      expect(signals.single.cancelled, isFalse);
      c.complete(3);
      expect(await taken, 3);

      cache.prefetch('b', lookup(Completer<int>()..complete(4)));
      await Future<void>.delayed(Duration.zero);
      cache.cancel('b');
      expect(signals.last.cancelled, isFalse);
      expect(await cache.take('b'), 4);
    });

    test('only the most recently used few are kept', () async {
      for (final k in ['a', 'b', 'c']) {
        cache.prefetch(k, lookup(Completer<int>()));
      }
      cache.take('a'); // used again: now the newest
      cache.prefetch('d', lookup(Completer<int>()));
      expect(cache.length, 3);
      expect(cache.has('b'), isFalse, reason: 'the least recently used goes');
      expect(cache.has('a'), isTrue);
      expect(cache.has('c'), isTrue);
      expect(cache.has('d'), isTrue);
    });

    test('a failed lookup is forgotten so the open tries again', () async {
      final c = Completer<int>();
      final f = cache.prefetch('a', lookup(c));
      c.completeError(StateError('offline'));
      await expectLater(f, throwsStateError);
      expect(cache.take('a'), isNull);
    });
  });

  group('YouTube fast lookup started by a press', () {
    late int lookups;
    late List<PrefetchSignal?> signals;
    late Map<String, Completer<FastLinks?>> pending;
    final links = FastLinks(YtInfo.fromJson(const {'id': 'abc', 'title': 't'}), 'visionos', full: true);

    setUp(() {
      lookups = 0;
      signals = [];
      pending = {};
      YoutubeProvider.forgetFastLookups();
      YoutubeProvider.lookUpForTest = (id, signal) {
        lookups++;
        signals.add(signal);
        return (pending[id] = Completer<FastLinks?>()).future;
      };
    });
    tearDown(() {
      YoutubeProvider.lookUpForTest = null;
      YoutubeProvider.forgetFastLookups();
    });

    test('tapping a pressed card opens with the lookup already under way', () async {
      final yt = YoutubeProvider();
      yt.prefetch('abc');
      final open = yt.fastLinks('abc');
      expect(lookups, 1);
      pending['abc']!.complete(links);
      expect(await open, same(links));
      // Cached for later opens (downloads, Play audio).
      expect(await yt.fastLinks('abc'), same(links));
      expect(lookups, 1);
    });

    test('a press that scrolled away stops its lookup; a later tap looks up again', () async {
      final yt = YoutubeProvider();
      yt.prefetch('abc');
      yt.cancelPrefetch('abc');
      expect(signals.single!.cancelled, isTrue);
      final open = yt.fastLinks('abc');
      expect(lookups, 2);
      pending['abc']!.complete(links);
      expect(await open, same(links));
    });

    test('a press whose lookup found no links does not keep later opens from looking again', () async {
      final yt = YoutubeProvider();
      yt.prefetch('abc'); // a long press for the menu, say, while the network was down
      pending['abc']!.complete(null);
      await Future<void>.delayed(Duration.zero);
      final open = yt.fastLinks('abc');
      expect(lookups, 2, reason: 'nothing found is not an answer to keep');
      pending['abc']!.complete(links);
      expect(await open, same(links));
    });

    test('pressing a card whose lookup is already running starts nothing more', () async {
      final yt = YoutubeProvider();
      final open = yt.fastLinks('abc');
      yt.prefetch('abc');
      expect(lookups, 1);
      pending['abc']!.complete(links);
      await open;
      yt.prefetch('abc'); // cached now
      expect(lookups, 1);
    });
  });

  testWidgets('a press held still and then dragged into a scroll cancels what it started', (tester) async {
    var started = 0, cancelled = 0;
    await tester.pumpWidget(MaterialApp(
      home: ListView(
        children: [
          for (var i = 0; i < 20; i++)
            PressStart(
              onStart: () => started++,
              onCancel: () => cancelled++,
              child: GestureDetector(onTap: () {}, child: SizedBox(height: 120, child: Text('card $i'))),
            ),
        ],
      ),
    ));
    final gesture = await tester.startGesture(tester.getCenter(find.text('card 1')));
    await tester.pump(const Duration(milliseconds: 80));
    expect(started, 1);
    await gesture.moveBy(const Offset(0, -40));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(cancelled, 1);

    // A tap: started, never cancelled.
    await tester.tap(find.text('card 2'));
    await tester.pumpAndSettle();
    expect(started, 2);
    expect(cancelled, 1);
  });
  testWidgets('a right click on a card (Windows) does not start a lookup', (tester) async {
    var started = 0;
    await tester.pumpWidget(MaterialApp(
      home: PressStart(
        onStart: () => started++,
        child: GestureDetector(onTap: () {}, child: const SizedBox(height: 120, child: Text('card'))),
      ),
    ));
    final mouse = await tester.startGesture(
      tester.getCenter(find.text('card')),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pump(const Duration(milliseconds: 80));
    await mouse.up();
    await tester.pumpAndSettle();
    expect(started, 0);

    // The left button does, as a finger does.
    await tester.tap(find.text('card'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(started, 1);
  });
}
