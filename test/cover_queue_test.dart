import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/host_os.dart';
import 'package:toomu/app/data/providers/local_music_provider.dart';
import 'package:toomu/app/data/providers/local_video_provider.dart';

/// Covers and video thumbnails come from Android one by one; a fast scroll asks for hundreds.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('toomu/media_library');

  /// What Android was asked for, in order, each with its answer still open.
  late List<(String, Completer<Uint8List?>)> asked;

  setUp(() {
    HostOs.override = 'android';
    asked = [];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) {
      final answer = Completer<Uint8List?>();
      asked.add(('${call.method} ${(call.arguments as Map)['id']}', answer));
      return answer.future;
    });
  });
  tearDown(() async {
    for (var i = 0; i < asked.length; i++) {
      if (!asked[i].$2.isCompleted) asked[i].$2.complete(null);
      await pumpEventQueue();
    }
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    HostOs.override = null;
    ArtworkCache.clear();
    VideoThumbCache.clear();
  });

  Future<void> answerNext(int i, [int byte = 1]) async {
    asked[i].$2.complete(Uint8List.fromList([byte]));
    await pumpEventQueue();
  }

  test('after a fling the covers on screen load before the ones scrolled past', () async {
    for (var id = 0; id < 200; id++) {
      unawaited(ArtworkCache.load(id));
    }
    await pumpEventQueue();
    expect(asked, hasLength(3), reason: 'the rest wait here, where their order can still change');
    for (var i = 0; i < 10; i++) {
      await answerNext(i);
    }
    expect(asked.skip(3).map((a) => a.$1), [for (var id = 199; id > 189; id--) 'artwork $id']);
  });

  test('scrolling back to a cover still waiting moves it to the front', () async {
    for (var id = 0; id < 50; id++) {
      unawaited(ArtworkCache.load(id));
    }
    final again = ArtworkCache.load(20);
    await pumpEventQueue();
    await answerNext(0);
    expect(asked[3].$1, 'artwork 20');
    await answerNext(3, 7);
    expect(await again, [7]);
    expect(asked.where((a) => a.$1 == 'artwork 20'), hasLength(1));
  });

  test('songs and videos share the queue, every cover still loads, and one that fails holds up none', () async {
    final all = [for (var id = 0; id < 8; id++) id.isEven ? ArtworkCache.load(id) : VideoThumbCache.load(id)];
    await pumpEventQueue();
    expect(asked, hasLength(3));
    asked[0].$2.completeError(PlatformException(code: 'ERROR'));
    await pumpEventQueue();
    for (var i = 1; i < 8; i++) {
      await answerNext(i, i);
    }
    final covers = await Future.wait(all);
    expect(covers.where((c) => c == null), hasLength(1));
    expect(asked.map((a) => a.$1).toSet(), hasLength(8));
  });

  test('a cover forgotten by the cache while it waited is still delivered, asked for once', () async {
    final first = ArtworkCache.load(0, size: 720);
    final waiting = [for (var id = 1; id < 20; id++) ArtworkCache.load(id)];
    ArtworkCache.clear(); // memory pressure
    final again = ArtworkCache.load(5);
    await pumpEventQueue();
    for (var i = 0; i < asked.length; i++) {
      await answerNext(i);
    }
    expect(await Future.wait([first, ...waiting, again]), everyElement(isNotNull));
    expect(asked.where((a) => a.$1 == 'artwork 5'), hasLength(1));
  });
}
