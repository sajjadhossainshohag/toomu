import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/modules/jora_speaker/speaker_session.dart';
import 'package:toomu/app/modules/jora_speaker/speaker_sync.dart';
import 'package:toomu/app/modules/watch_together/room.dart';

import 'support/fake_speaker_player.dart';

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

  test("a friend's Wi-Fi blip doesn't take it out of the room: it plays on, in step, on its side", () async {
    final delays = RoomGuest.reconnectDelays;
    RoomGuest.reconnectDelays = const [Duration(milliseconds: 50), Duration(milliseconds: 100)];
    addTearDown(() => RoomGuest.reconnectDelays = delays);
    final room = await openRoom();
    final friend = FakeSpeakerPlayer();
    final guest = await joinRoom(room, 'Redmi', friend);
    await until(() => room.members.value.isNotEmpty, 'the friend joined');
    final mine = FakeSpeakerPlayer();
    final host = hostWith(room, mine);
    host.stereo();
    await until(() => mine.playing && friend.playing && friend.channel == SpeakerChannel.right, 'stereo plays');
    final id = room.members.value.single.id;

    await room.dropLinks();
    host.setChannel(id, SpeakerChannel.left); // missed by the friend while its link is down
    await until(() => room.members.value.isNotEmpty && !guest.room.reconnecting.value, 'the friend is back');
    expect(guest.room.endReason, isNull);
    expect(room.members.value.single.id, id);
    await until(() => friend.channel == SpeakerChannel.left, 'the friend is told its side again');
    expect(friend.opens, hasLength(1), reason: 'the song is not opened again');
    expect(host.members.value.last.channel, SpeakerChannel.left);

    host.pause();
    final pauseAt = host.timeline.value!;
    await until(() => !mine.playing && !friend.playing, 'both paused after the blip');
    expect((friend.pauses.last - pauseAt.at).abs(), lessThan(40));
  });

  test("a song deleted from the host phone mid-room doesn't leave everyone waiting in silence", () async {
    final room = await openRoom();
    final mine = FakeSpeakerPlayer(cantOpen: (url) => url == songs.first.path);
    final host = hostWith(room, mine);
    await until(() => host.index.value == 1, 'the room goes on to the next song');
    await until(() => mine.playing, 'the next song plays');
    expect(mine.opens.last, songs[1].path);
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
    // On a busy machine it can start late, and has to get ahead first.
    await until(() => fast.speeds.any((s) => s < 1), 'it played slower to stay with the room');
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

  test('fine-tuning a phone that is in step by 10 ms really moves its sound', () async {
    final room = await openRoom();
    final mine = FakeSpeakerPlayer();
    final host = hostWith(room, mine);
    await until(() => mine.playing, 'the host plays');
    await Future<void>.delayed(const Duration(milliseconds: 800));
    double off() => (mine.at - host.position).inMicroseconds / 1000;
    final before = off();
    host.follower.delay = 10; // "this phone sounds early": 10 ms later, please
    await until(() => mine.speeds.any((s) => s < 1), 'the phone slows down a touch',
        timeout: const Duration(seconds: 2));
    await Future<void>.delayed(const Duration(seconds: 3));
    final moved = before - off();
    expect(moved, greaterThan(4), reason: 'its sound moved only $moved ms');
  });

  test("a phone that leaves while its song is still opening doesn't touch the player afterwards", () async {
    // The player is kept for the next room: a seek or play from this one would land in that room's song.
    final player = FakeSpeakerPlayer(openTime: (_) => const Duration(milliseconds: 300));
    final follower = SpeakerFollower(player, hostNow: RoomClock.now);
    follower.update('/music/a.mp3', PlayState(playing: true, position: Duration.zero, at: RoomClock.now() + 2000));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await follower.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(player.seeks, isEmpty);
    expect(player.plays, isEmpty);
  });

  test('leaving the room right after changing the song stops the player only once nothing else runs on it',
      () async {
    // mpv aborted (a talloc canary) when the room's stop ran on the player while a read of the song's place was
    // still under way, after a song change and a failed side filter.
    final player = SlowReadPlayer();
    final follower = SpeakerFollower(player, hostNow: RoomClock.now);
    follower.update('/music/a.mp3', PlayState(playing: true, position: Duration.zero, at: RoomClock.now() + 100));
    await until(() => player.playing, 'the song plays');
    follower.update('/music/b.mp3', PlayState(playing: true, position: Duration.zero, at: RoomClock.now() + 100));
    await until(() => player.opens.length == 2 && player.playing, 'the next song plays');
    await until(() => player.reading, 'the phone measures itself');
    await follower.dispose();
    await follower.dispose(); // leaving twice (the app closing too) stops it once
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(player.overlaps, isEmpty);
    expect(player.stops, 1);
    expect(player.callsAfterStop, isEmpty);
  });

  test("a quick next while a friend's phone is still opening the song doesn't hold that phone up", () async {
    final room = await openRoom();
    var opened = 0;
    // The first link stops answering (the host moved on): mpv would wait for it for a long time.
    final friend = FakeSpeakerPlayer(
        openTime: (_) => opened++ == 0 ? const Duration(seconds: 5) : const Duration(milliseconds: 20));
    await joinRoom(room, 'Redmi', friend);
    await until(() => room.members.value.isNotEmpty, 'the friend joined');
    final mine = FakeSpeakerPlayer();
    final host = hostWith(room, mine);
    await until(() => friend.opens.isNotEmpty, 'the friend opens the first song');
    host.next();
    await until(() => friend.opens.length == 2 && friend.playing && mine.opens.length == 2 && mine.playing,
        'the friend plays the next song with the host', timeout: const Duration(seconds: 2));
    expect((friend.plays.last - mine.plays.last).abs(), lessThan(40));
  });
}

/// A player whose position read takes a while (as a native call can), recording any call that starts while
/// another is still running, and any call after it was stopped.
class SlowReadPlayer extends FakeSpeakerPlayer {
  bool reading = false;
  int _busy = 0, stops = 0;
  final overlaps = <String>[], callsAfterStop = <String>[];

  Future<T> _call<T>(String name, Future<T> Function() f) async {
    if (_busy > 0) overlaps.add(name);
    if (stops > 0) callsAfterStop.add(name);
    _busy++;
    try {
      return await f();
    } finally {
      _busy--;
    }
  }

  @override
  Future<Duration> position() => _call('position', () async {
        reading = true;
        await Future<void>.delayed(const Duration(milliseconds: 60));
        reading = false;
        return super.position();
      });

  @override
  Future<void> seek(Duration to) => _call('seek', () => super.seek(to));

  @override
  Future<void> setSpeed(double s) => _call('speed', () => super.setSpeed(s));

  @override
  Future<void> play() => _call('play', super.play);

  @override
  Future<void> pause() => _call('pause', super.pause);

  @override
  Future<void> stop() => _call('stop', () async {
        stops++;
        await super.stop();
      });
}
