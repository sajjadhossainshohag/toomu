import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/modules/watch_together/room.dart';
import 'package:toomu/app/modules/watch_together/together_session.dart';

import 'watch_together_session_test.dart' show FakePlayer;

/// A room as friends use it, beyond watch_together_session_test: two friends at once, a friend joining while
/// the host is paused, the host's playback speed, and the host turning to a video that can't be shared.
void main() {
  setUp(() {
    HostSession.heartbeat = const Duration(milliseconds: 100);
    GuestSession.followEvery = const Duration(milliseconds: 100);
    GuestSession.settle = const Duration(milliseconds: 200);
  });

  Future<void> until(bool Function() ok, String what) async {
    final end = DateTime.now().add(const Duration(seconds: 5));
    while (!ok()) {
      if (DateTime.now().isAfter(end)) fail('timed out waiting until $what');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  const song = WatchMedia.youtube('dQw4w9WgXcQ', 'A song');

  /// The host's room, playing [song] at 10:00 unless told otherwise.
  Future<(FakePlayer, int)> host({bool playing = true, Duration at = const Duration(minutes: 10)}) async {
    final player = FakePlayer(shareable: (media: song, file: null))
      ..playing = playing
      ..position = at;
    final room = RoomHost('Host');
    final port = await room.start(port: 0);
    final session = HostSession(room, player);
    addTearDown(session.end);
    return (player, port);
  }

  /// A friend joining the room on [port]; the video it opens is loaded at once.
  Future<FakePlayer> friend(int port, String name) async {
    final player = FakePlayer(duration: Duration.zero);
    final session = GuestSession(await RoomGuest.join('127.0.0.1', port, name: name), player, open: (m, url) async {
      player.duration = const Duration(hours: 2);
    });
    addTearDown(session.leave);
    return player;
  }

  Duration near(Duration d) => Duration(seconds: (d.inMilliseconds / 1000).round());

  test('two friends: one pausing pauses the host and the other friend', () async {
    final (h, port) = await host();
    final a = await friend(port, 'A');
    final b = await friend(port, 'B');
    await until(() => a.playing && b.playing, 'both friends play');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    a.userPlay(false);
    await until(() => !h.playing, 'the host pauses');
    await until(() => !b.playing, 'the other friend pauses');
  });

  test('two friends: one jumping ahead takes the host and the other friend there', () async {
    final (h, port) = await host();
    final a = await friend(port, 'A');
    final b = await friend(port, 'B');
    await until(() => a.playing && b.playing, 'both friends play');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    a.userSeek(const Duration(minutes: 30));
    await until(() => near(h.position) == const Duration(minutes: 30), 'the host is at 30:00');
    await until(() => (b.position - const Duration(minutes: 30)).abs() < const Duration(seconds: 2),
        'the other friend is at 30:00 (is ${b.position})');
  });

  test('a friend joining while the host is paused opens the video at the host\'s spot and waits paused', () async {
    final (_, port) = await host(playing: false, at: const Duration(minutes: 42));
    final a = await friend(port, 'A');
    await until(() => near(a.position) == const Duration(minutes: 42), 'the friend is at 42:00');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(a.playing, isFalse);
  });

  test('a friend jumping while everyone is paused moves the room there, still paused', () async {
    final (h, port) = await host(playing: false, at: const Duration(minutes: 5));
    final a = await friend(port, 'A');
    final b = await friend(port, 'B');
    await until(() => near(a.position) == const Duration(minutes: 5) && near(b.position) == const Duration(minutes: 5),
        'both friends at 5:00');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    a.userSeek(const Duration(minutes: 20));
    await until(() => near(h.position) == const Duration(minutes: 20), 'the host is at 20:00');
    await until(() => near(b.position) == const Duration(minutes: 20), 'the other friend is at 20:00');
    expect([h.playing, a.playing, b.playing], [false, false, false]);
  });

  test('the host watching at 1.5x: friends play at 1.5x too, so they don\'t fall behind and jump every few seconds',
      () async {
    final (h, port) = await host();
    final a = await friend(port, 'A');
    await until(() => a.playing, 'the friend plays');
    h.userRate(1.5);
    await until(() => a.rate == 1.5, 'the friend plays at 1.5x (is ${a.rate})');
    h.userRate(1);
    await until(() => a.rate == 1, 'the friend is back at normal speed');
  });

  test('a friend changing the speed asks the room, and everyone plays at it', () async {
    final (h, port) = await host();
    final a = await friend(port, 'A');
    final b = await friend(port, 'B');
    await until(() => a.playing && b.playing, 'both friends play');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    a.userRate(2);
    await until(() => h.rate == 2, 'the host plays at 2x (is ${h.rate})');
    await until(() => b.rate == 2, 'the other friend plays at 2x');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(a.rate, 2, reason: 'the room does not set the friend back');
  });

  test('the host turning to a video it can\'t share: friends pause where they are, not jumped about', () async {
    final (h, port) = await host();
    final a = await friend(port, 'A');
    await until(() => a.playing && near(a.position) == const Duration(minutes: 10), 'the friend plays at 10:00');
    a.seeks.clear();
    // A stream from a web page: nothing the room can send.
    h
      ..shareable = null
      ..position = const Duration(seconds: 5);
    h.openMedia(const WatchMedia.youtube('-', '-'));
    h.shareable = null;
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(a.seeks.where((s) => s < const Duration(minutes: 9)), isEmpty,
        reason: 'the friend was jumped to the other video\'s place: ${a.seeks}');
    expect(a.playing, isFalse, reason: 'the friend plays on alone');
  });
}
