import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/modules/jora_speaker/native_calls.dart';

void main() {
  test("changing the song while the side filter fails doesn't run two mpv calls at once", () async {
    final calls = NativeCalls();
    var running = 0, most = 0;
    final log = <String>[];
    Future<void> native(String name, {int ms = 5}) async {
      running++;
      if (running > most) most = running;
      log.add(name);
      await Future<void>.delayed(Duration(milliseconds: ms));
      running--;
    }

    final loaded = Completer<void>();
    final open = calls.load(() => native('loadfile'), () => loaded.future);
    // The left side is picked, mpv says the filter failed (dropped to both), the song is read meanwhile.
    final left = calls.afterLoad(() => native('af left'));
    final drop = calls.afterLoad(() => native('af off'));
    final read = calls.run(() => native('audio-pts'));
    await read;
    expect(log, ['loadfile', 'audio-pts'], reason: 'no filter change while the song loads');
    loaded.complete();
    await Future.wait([open, left, drop]);
    expect(log, ['loadfile', 'audio-pts', 'af left', 'af off']);
    expect(most, 1, reason: 'two mpv calls ran at once');
  });

  test('a newer song goes in while the one before still loads', () async {
    final calls = NativeCalls();
    final log = <String>[];
    final first = Completer<void>(), second = Completer<void>();
    unawaited(calls.load(() async => log.add('a'), () => first.future).catchError((_) {}));
    final b = calls.load(() async => log.add('b'), () => second.future);
    final side = calls.afterLoad(() async => log.add('af'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(log, ['a', 'b']);
    first.completeError(StateError('replaced'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(log, ['a', 'b'], reason: 'the filter waits for the newest song');
    second.complete();
    await Future.wait([b, side]);
    expect(log, ['a', 'b', 'af']);
  });

  test('a failing call does not stop the ones after it', () async {
    final calls = NativeCalls();
    await expectLater(calls.run<void>(() async => throw StateError('mpv said no')), throwsStateError);
    expect(await calls.run(() async => 42), 42);
  });
}
