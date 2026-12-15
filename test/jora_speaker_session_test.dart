import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/modules/jora_speaker/speaker_session.dart';
import 'package:toomu/app/modules/jora_speaker/speaker_sync.dart';
import 'package:toomu/app/modules/watch_together/room.dart';

/// A phone's audio player, simulated on the room clock: its sound starts [latency] ms after it is told to
/// play or jump, and its song runs [drift] times as fast as it should (a phone's audio clock is never exact).
class FakeSpeakerPlayer implements SpeakerPlayer {
  FakeSpeakerPlayer({
    this.latency = 0,
    this.drift = 1,
    this.length = const Duration(minutes: 3),
    this.refusesFilter = false,
  });

  final int latency;
  final double drift;
  final Duration length;
  final bool refusesFilter;

  final opens = <String>[];
  final plays = <int>[];
  final pauses = <int>[];
  final seeks = <Duration>[];
  final speeds = <double>[];
  bool playing = false;
  double speed = 1;
  Duration _base = Duration.zero;
  int _since = 0;
  bool _open = false;

  /// Simulates the player stalling (the phone busy): its song stands still until [stallUntil].
  int stallUntil = 0;

  @override
  SpeakerChannel channel = SpeakerChannel.both;

  static int now() => RoomClock.now();

  Duration _pos(int t) {
    if (!playing || t <= _since) return _base;
    final from = max(_since, stallUntil);
    if (t <= from) return _base;
    final p = _base + Duration(microseconds: ((t - from) * 1000 * speed * drift).round());
    return p > length ? length : p;
  }

  void _rebase() {
    final t = now();
    if (playing && t > _since) {
      _base = _pos(t);
      _since = t;
    }
  }

  @override
  Future<void> open(String url) async {
    opens.add(url);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    _open = true;
    playing = false;
    _base = Duration.zero;
  }

  @override
  Duration get duration => _open ? length : Duration.zero;

  @override
  Future<void> play() async {
    if (playing) return;
    plays.add(now());
    playing = true;
    _since = now() + latency;
  }

  @override
  Future<void> pause() async {
    if (!playing) return;
    pauses.add(now());
    _base = _pos(now());
    playing = false;
  }

  @override
  Future<void> seek(Duration to) async {
    seeks.add(to);
    _base = to;
    if (playing) _since = now() + latency;
  }

  @override
  Future<void> setSpeed(double s) async {
    _rebase();
    speeds.add(s);
    speed = s;
  }

  @override
  Future<void> setChannel(SpeakerChannel c) async => channel = refusesFilter ? SpeakerChannel.both : c;

  @override
  Future<Duration> position() async => _pos(now());

  /// Where the song is now, read without the follower.
  Duration get at => _pos(now());

  @override
  Future<void> stop() async {
    playing = false;
    _open = false;
  }
}

Future<void> until(bool Function() ok, String what, {Duration timeout = const Duration(seconds: 6)}) async {
  final end = DateTime.now().add(timeout);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting until $what');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

const songs = [
  SpeakerTrack(title: 'Tum Hi Ho', path: '/music/tum_hi_ho.mp3'),
  SpeakerTrack(title: 'Kesariya', path: '/music/kesariya.m4a'),
];

void main() {
  setUp(() {
    SpeakerFollower.checkEvery = const Duration(milliseconds: 40);
    SpeakerFollower.settle = const Duration(milliseconds: 120);
    SpeakerHost.trackLead = const Duration(milliseconds: 700);
    SpeakerHost.playLead = const Duration(milliseconds: 400);
    SpeakerHost.pauseLead = const Duration(milliseconds: 300);
    SpeakerGuest.reportEvery = const Duration(milliseconds: 100);
  });

  Future<RoomHost> openRoom() async {
    final room = RoomHost('Galaxy A54', kind: RoomKind.speaker);
    await room.start(port: 0);
    return room;
  }

  Future<SpeakerGuest> joinRoom(RoomHost room, String name, FakeSpeakerPlayer player) async {
    final link = await RoomGuest.join('127.0.0.1', room.port!,
        name: name, kind: RoomKind.speaker, pingEvery: const Duration(milliseconds: 300));
    final guest = SpeakerGuest(link, player);
    addTearDown(guest.leave);
    return guest;
  }

  SpeakerHost hostWith(RoomHost room, FakeSpeakerPlayer player, {int index = 0, Duration start = Duration.zero}) {
    final host = SpeakerHost(room, player, tracks: songs, hostName: 'Galaxy A54', index: index, start: start);
    addTearDown(host.end);
    return host;
  }

  test('every phone, the host too, starts the song on the same instant', () async {
    final room = await openRoom();
    final a = FakeSpeakerPlayer(), b = FakeSpeakerPlayer();
    await joinRoom(room, 'Redmi Note 13', a);
    await joinRoom(room, 'Pixel 7', b);
    await until(() => room.members.value.length == 2, 'both friends joined');
    final mine = FakeSpeakerPlayer();
    final host = hostWith(room, mine);
    final start = host.timeline.value!.at;
    await until(() => [mine, a, b].every((p) => p.plays.isNotEmpty), 'every phone plays');

    for (final p in [mine, a, b]) {
      expect((p.plays.single - start).abs(), lessThan(40), reason: 'started ${p.plays.single - start} ms off');
      expect(p.seeks.last, Duration.zero, reason: 'waited at the start of the song');
    }
    expect(mine.opens.single, songs.first.path);
    expect(a.opens.single, startsWith('http://127.0.0.1:${room.port}${WatchTogether.mediaPath}'));
  });

  test('a friend who joins mid-song comes in where the others are and stays in step', () async {
    final room = await openRoom();
    final mine = FakeSpeakerPlayer();
    final host = hostWith(room, mine, start: const Duration(seconds: 30));
    await until(() => mine.playing, 'the host plays');
    await Future<void>.delayed(const Duration(milliseconds: 300));

    final late = FakeSpeakerPlayer(latency: 60);
    final guest = await joinRoom(room, 'Late friend', late);
    await until(() => late.playing, 'the friend plays');
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    final off = (late.at - host.position).inMilliseconds.abs();
    expect(off, lessThan(40), reason: 'the friend is $off ms off the room');
    expect(guest.follower.error.value!.abs(), lessThan(40));
  });

  test('pause on the host stops every phone on the same instant and at the same spot, and play starts them together',
      () async {
    final room = await openRoom();
    final friend = FakeSpeakerPlayer();
    await joinRoom(room, 'Redmi', friend);
    await until(() => room.members.value.isNotEmpty, 'the friend joined');
    final mine = FakeSpeakerPlayer();
    final host = hostWith(room, mine);
    await until(() => mine.playing && friend.playing, 'both play');
    await Future<void>.delayed(const Duration(milliseconds: 300));

    host.pause();
    final pauseAt = host.timeline.value!;
    await until(() => !mine.playing && !friend.playing, 'both paused');
    for (final p in [mine, friend]) {
      expect((p.pauses.last - pauseAt.at).abs(), lessThan(40));
    }
    await until(() => friend.at == pauseAt.position && mine.at == pauseAt.position, 'both on the same spot');

    host.play();
    final resume = host.timeline.value!;
    expect(resume.position, pauseAt.position);
    await until(() => mine.plays.length == 2 && friend.plays.length == 2, 'both play again');
    expect((mine.plays.last - friend.plays.last).abs(), lessThan(40));
    expect((friend.plays.last - resume.at).abs(), lessThan(40));
  });

  test('a seek on the host moves every phone to the same moment of the song', () async {
    final room = await openRoom();
    final friend = FakeSpeakerPlayer();
    await joinRoom(room, 'Redmi', friend);
    await until(() => room.members.value.isNotEmpty, 'the friend joined');
    final mine = FakeSpeakerPlayer();
    final host = hostWith(room, mine);
    await until(() => mine.playing && friend.playing, 'both play');
    host.seek(const Duration(minutes: 2));
    await until(() => friend.seeks.contains(const Duration(minutes: 2)), 'the friend jumped');
    await Future<void>.delayed(const Duration(milliseconds: 900));
    expect((friend.at - mine.at).inMilliseconds.abs(), lessThan(40));
    expect(friend.at, greaterThan(const Duration(minutes: 2)));
  });

  test('with two phones, one tap gives real stereo: this phone left, the friend right', () async {
    final room = await openRoom();
    final friend = FakeSpeakerPlayer();
    final guest = await joinRoom(room, 'Redmi', friend);
    await until(() => room.members.value.isNotEmpty, 'the friend joined');
    final mine = FakeSpeakerPlayer();
    final host = hostWith(room, mine);
    expect(host.canStereo, isTrue);

    host.stereo();
    await until(() => friend.channel == SpeakerChannel.right, "the friend's phone plays the right side");
    expect(mine.channel, SpeakerChannel.left);
    expect(guest.channel.value, SpeakerChannel.right);
    await until(() => host.members.value.last.plays == SpeakerChannel.right, 'the host sees it');
    expect(host.members.value.first.channel, SpeakerChannel.left);
  });

  test("a phone whose player can't play one side tells the host it plays both", () async {
    final room = await openRoom();
    final old = FakeSpeakerPlayer(refusesFilter: true);
    await joinRoom(room, 'Old phone', old);
    await until(() => room.members.value.isNotEmpty, 'the friend joined');
    final host = hostWith(room, FakeSpeakerPlayer());
    final id = room.members.value.single.id;
    host.setChannel(id, SpeakerChannel.left);
    await until(() => host.members.value.last.channel == SpeakerChannel.left, 'asked for the left side');
    await until(() => host.members.value.last.plays == SpeakerChannel.both, 'the host learns it plays both');
  });

  test('a phone whose player runs a little fast is slowed down a touch, never jumped', () async {
    final room = await openRoom();
    // 1% fast: a hundred times what phones' sound clocks are really off by. Catching up in proportion to the
    // gap, such a phone settles about 33 ms ahead (a real one: well under 1 ms).
    final fast = FakeSpeakerPlayer(drift: 1.01);
    final guest = await joinRoom(room, 'Fast phone', fast);
    await until(() => room.members.value.isNotEmpty, 'the friend joined');
    final mine = FakeSpeakerPlayer();
    hostWith(room, mine);
    await until(() => fast.playing, 'the friend plays');
    final seeksAtStart = fast.seeks.length;
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(fast.speeds.where((s) => s < 1), isNotEmpty, reason: 'it played slower to stay with the room');
    expect(fast.speeds.every((s) => s >= 0.97 && s <= 1.03), isTrue);
    expect(fast.seeks.length, seeksAtStart, reason: 'no jump for a small drift');
    expect((fast.at - mine.at).inMilliseconds.abs(), lessThan(45));
    expect(guest.follower.error.value!.abs(), lessThan(45));
  });

  test('a phone left far behind (busy for a moment) jumps back to the others', () async {
    final room = await openRoom();
    final friend = FakeSpeakerPlayer();
    await joinRoom(room, 'Busy phone', friend);
    await until(() => room.members.value.isNotEmpty, 'the friend joined');
    final mine = FakeSpeakerPlayer();
    hostWith(room, mine);
    await until(() => friend.playing && mine.playing, 'both play');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final seeks = friend.seeks.length;
    friend.stallUntil = RoomClock.now() + 900;
    await until(() => friend.seeks.length > seeks, 'the friend jumped');
    await until(() => RoomClock.now() > friend.stallUntil, 'the friend is no longer busy');
    await until(() => (friend.at - mine.at).inMilliseconds.abs() < 40, 'the friend is back in step',
        timeout: const Duration(seconds: 3));
  });

  test('next song on the host plays on every phone, together', () async {
    final room = await openRoom();
    final friend = FakeSpeakerPlayer();
    await joinRoom(room, 'Redmi', friend);
    await until(() => room.members.value.isNotEmpty, 'the friend joined');
    final mine = FakeSpeakerPlayer();
    final host = hostWith(room, mine);
    await until(() => mine.playing && friend.playing, 'both play');
    host.next();
    expect(host.index.value, 1);
    await until(() => friend.opens.length == 2 && friend.plays.length == 2 && mine.plays.length == 2, 'both play the next');
    expect(mine.opens.last, songs[1].path);
    expect(friend.opens.last, isNot(friend.opens.first), reason: 'a new link for the new song');
    expect((friend.plays.last - mine.plays.last).abs(), lessThan(40));
  });

  test('at the end of a song the room goes on to the next one by itself', () async {
    final room = await openRoom();
    final friend = FakeSpeakerPlayer(length: const Duration(seconds: 2));
    await joinRoom(room, 'Redmi', friend);
    await until(() => room.members.value.isNotEmpty, 'the friend joined');
    final mine = FakeSpeakerPlayer(length: const Duration(seconds: 2));
    final host = hostWith(room, mine, start: const Duration(milliseconds: 1200));
    await until(() => host.index.value == 1, 'the next song', timeout: const Duration(seconds: 5));
    await until(() => friend.opens.length == 2 && friend.playing, 'the friend plays the next song');
  });

  test('the host sees how far off each phone is', () async {
    final room = await openRoom();
    await joinRoom(room, 'Redmi', FakeSpeakerPlayer());
    await until(() => room.members.value.isNotEmpty, 'the friend joined');
    final host = hostWith(room, FakeSpeakerPlayer());
    await until(() => host.members.value.length == 2 && host.members.value.every((m) => m.errorMs != null),
        'every phone reported');
    expect(host.members.value.first.isHost, isTrue);
    expect(host.members.value.last.name, 'Redmi');
    expect(host.members.value.every((m) => m.errorMs!.abs() < 40), isTrue);
  });
}
