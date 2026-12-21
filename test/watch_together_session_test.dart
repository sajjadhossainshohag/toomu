import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/modules/watch_together/room.dart';
import 'package:toomu/app/modules/watch_together/together_session.dart';

/// A player that does what it's told and reports it, as the app's player does.
class FakePlayer implements TogetherPlayer {
  FakePlayer({this.shareable, this.duration = const Duration(hours: 2)});

  @override
  bool playing = false;
  @override
  Duration position = Duration.zero;
  @override
  double rate = 1;
  @override
  Duration duration;
  @override
  ({WatchMedia media, String? file})? shareable;

  final seeks = <Duration>[];
  final _playing = StreamController<bool>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final _rates = StreamController<double>.broadcast();
  final _media = StreamController<void>.broadcast();

  @override
  Stream<bool> get playingChanges => _playing.stream;
  @override
  Stream<Duration> get positions => _positions.stream;
  @override
  Stream<double> get rates => _rates.stream;
  @override
  Stream<void> get mediaChanges => _media.stream;

  @override
  Future<void> play() async => _playing.add(playing = true);
  @override
  Future<void> pause() async => _playing.add(playing = false);
  @override
  Future<void> seek(Duration to) async {
    seeks.add(to);
    _positions.add(position = to);
  }

  @override
  Future<void> setRate(double r) async => _rates.add(rate = r);

  /// The person picking a playback speed.
  void userRate(double r) => _rates.add(rate = r);

  /// The person using this phone.
  void userPlay(bool p) => _playing.add(playing = p);
  void userSeek(Duration to) => _positions.add(position = to);
  /// The same video opened again at another quality (the data saver's switch, a reconnect): media_kit's open
  /// stops the old file first (paused, at 0, no duration), then the new one loads at [position] and plays on.
  Future<void> reopen({Duration loading = const Duration(milliseconds: 400)}) async {
    final at = position, was = playing, length = duration;
    duration = Duration.zero;
    _playing.add(playing = false);
    _positions.add(position = Duration.zero);
    await Future<void>.delayed(loading);
    duration = length;
    _positions.add(position = at);
    _playing.add(playing = was);
  }

  /// The same video opened again in another stream, as media_kit reports it without a duration change:
  /// a stop (paused, at 0) and then the stream playing on where it was.
  Future<void> reopenSameVideo() async {
    final at = position;
    _media.add(null);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    _playing.add(playing = false);
    _positions.add(position = Duration.zero);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    _playing.add(playing = true);
    _positions.add(position = at);
  }

  void openMedia(WatchMedia m) {
    shareable = (media: m, file: null);
    _media.add(null);
  }
}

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

  Future<(FakePlayer host, FakePlayer guest, List<(WatchMedia, String?)> opened)> together(
      {WatchMedia media = const WatchMedia.youtube('dQw4w9WgXcQ', 'A song'), String? file}) async {
    final hostPlayer = FakePlayer(shareable: (media: media, file: file))
      ..playing = true
      ..position = const Duration(minutes: 10);
    final room = RoomHost('Host');
    final port = await room.start(port: 0);
    final host = HostSession(room, hostPlayer);
    final guestPlayer = FakePlayer();
    final opened = <(WatchMedia, String?)>[];
    final guest = GuestSession(await RoomGuest.join('127.0.0.1', port, name: 'Friend'), guestPlayer,
        open: (m, url) async => opened.add((m, url)));
    addTearDown(() async {
      await guest.leave();
      await host.end();
    });
    return (hostPlayer, guestPlayer, opened);
  }

  test("a friend's phone opens the host's YouTube video and jumps to where the host is", () async {
    final (_, guest, opened) = await together();
    await until(() => opened.isNotEmpty, 'the video opens');
    expect(opened.single.$1.id, 'dQw4w9WgXcQ');
    expect(opened.single.$2, isNull, reason: 'YouTube: the friend streams it from YouTube');
    await until(() => guest.playing && guest.position >= const Duration(minutes: 10), 'it plays at the host\'s place');
  });

  test("the host's downloaded movie opens on the friend's phone from the host", () async {
    final (_, _, opened) = await together(media: const WatchMedia.file('', 'Movie'), file: '/storage/Movie.mkv');
    await until(() => opened.isNotEmpty, 'the movie opens');
    expect(opened.single.$2, startsWith('http://127.0.0.1:'));
    expect(opened.single.$2, contains(WatchTogether.mediaPath));
  });

  test('the host pausing pauses the friend', () async {
    final (host, guest, _) = await together();
    await until(() => guest.playing, 'the friend plays');
    host.userPlay(false);
    await until(() => !guest.playing, 'the friend pauses');
  });

  test("the friend's pause and seek are played on the host for everyone", () async {
    final (host, guest, _) = await together();
    await until(() => guest.playing, 'the friend plays');
    await Future<void>.delayed(GuestSession.settle);
    guest.userPlay(false);
    await until(() => !host.playing, 'the host pauses');
    guest.userSeek(const Duration(minutes: 30));
    await until(() => host.seeks.contains(const Duration(minutes: 30)), 'the host jumps');
  });

  test('the friend following the host does not send the jump back (no tug of war)', () async {
    final (host, guest, _) = await together();
    await until(() => guest.seeks.isNotEmpty, 'the friend catches up');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(host.seeks, isEmpty, reason: "the friend's catch-up seek came from the room, not the person");
  });

  test('a pause right after the friend caught up with the host is kept, not undone', () async {
    final (host, guest, _) = await together();
    await until(() => guest.playing && guest.seeks.isNotEmpty, 'the friend catches up');
    await Future<void>.delayed(GuestSession.settle);
    guest.userPlay(false);
    await until(() => !host.playing, 'the host pauses for everyone');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(guest.playing, isFalse);
  });

  test('a new video on the host opens on the friend too', () async {
    final (host, _, opened) = await together();
    await until(() => opened.isNotEmpty, 'the first video opens');
    host.openMedia(const WatchMedia.youtube('abcdefghijk', 'Next one'));
    await until(() => opened.length == 2, 'the next video opens');
    expect(opened.last.$1.id, 'abcdefghijk');
  });

  test("a friend's quality switch does not pause the room or send everyone back to the start", () async {
    final (host, guest, _) = await together();
    await until(() => guest.playing && guest.seeks.isNotEmpty, 'the friend catches up');
    await Future<void>.delayed(GuestSession.settle);
    await guest.reopen();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(host.playing, isTrue, reason: 'reloading the stream is not the friend pressing pause');
    expect(host.seeks, isNot(contains(Duration.zero)), reason: 'nor a jump to the start');
  });

  test("the host's quality switch does not pause friends or send them back to the start", () async {
    final (host, guest, _) = await together();
    await until(() => guest.playing && guest.seeks.isNotEmpty, 'the friend catches up');
    await Future<void>.delayed(GuestSession.settle);
    await host.reopen();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(guest.seeks, isNot(contains(Duration.zero)));
    expect(guest.playing, isTrue);
  });

  test("a friend's quality switch reported without a duration change doesn't pause the room or send everyone back", () async {
    final (host, guest, _) = await together();
    await until(() => guest.playing && guest.seeks.isNotEmpty, 'the friend catches up');
    await Future<void>.delayed(GuestSession.settle * 2);
    await guest.reopenSameVideo();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(host.seeks.where((s) => s < const Duration(minutes: 1)), isEmpty,
        reason: 'the stream starting over at 0 is not the friend seeking');
    expect(host.playing, isTrue, reason: 'the stream stopping for a moment is not the friend pausing');
  });

  test("the host's quality switch reported without a duration change doesn't send the friends back", () async {
    final (host, guest, _) = await together();
    await until(() => guest.playing && guest.seeks.isNotEmpty, 'the friend catches up');
    await Future<void>.delayed(GuestSession.settle * 2);
    final before = guest.seeks.length;
    await host.reopenSameVideo();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(guest.seeks.skip(before).where((s) => s < const Duration(minutes: 1)), isEmpty);
  });
}
