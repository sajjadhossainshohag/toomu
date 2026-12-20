import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/modules/jora_speaker/speaker_session.dart';
import 'package:toomu/app/modules/jora_speaker/speaker_sync.dart';
import 'package:toomu/app/modules/watch_together/room.dart';
import 'package:toomu/app/services/jora_speaker_service.dart';

import 'support/fake_speaker_player.dart';

/// What people do in a Jora Speaker room, step by step, and what they expect to hear on every phone.
Future<void> until(bool Function() ok, String what, {Duration timeout = const Duration(seconds: 6)}) async {
  final end = DateTime.now().add(timeout);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting until $what');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

const songs = [
  SpeakerTrack(title: 'Tum Hi Ho', path: '/music/tum_hi_ho.mp3'),
  SpeakerTrack(title: 'Kesariya', path: '/music/kesariya.m4a'),
  SpeakerTrack(title: 'Apna Bana Le', path: '/music/apna_bana_le.mp3'),
  SpeakerTrack(title: 'Chaleya', path: '/music/chaleya.mp3'),
];

void main() {
  setUp(() {
    SpeakerFollower.checkEvery = const Duration(milliseconds: 40);
    SpeakerFollower.settle = const Duration(milliseconds: 120);
    SpeakerHost.trackLead = const Duration(milliseconds: 700);
    SpeakerHost.playLead = const Duration(milliseconds: 400);
    SpeakerHost.pauseLead = const Duration(milliseconds: 300);
    SpeakerGuest.reportEvery = const Duration(milliseconds: 100);
    SpeakerHost.sideGrace = const Duration(milliseconds: 500);
  });

  Future<RoomHost> openRoom() async {
    final room = RoomHost('Galaxy A54', kind: RoomKind.speaker);
    await room.start(port: 0);
    addTearDown(room.stop);
    return room;
  }

  Future<SpeakerGuest> joinRoom(RoomHost room, String name, FakeSpeakerPlayer player) async {
    final before = room.members.value.length;
    final link = await RoomGuest.join('127.0.0.1', room.port!,
        name: name, kind: RoomKind.speaker, pingEvery: const Duration(milliseconds: 300));
    final guest = SpeakerGuest(link, player);
    addTearDown(guest.leave);
    await until(() => room.members.value.length > before, '$name joined');
    return guest;
  }

  SpeakerHost hostWith(RoomHost room, FakeSpeakerPlayer player,
      {List<SpeakerTrack> tracks = songs, int index = 0, Duration start = Duration.zero}) {
    final host = SpeakerHost(room, player, tracks: tracks, hostName: 'Galaxy A54', index: index, start: start);
    addTearDown(host.end);
    return host;
  }

  int off(FakeSpeakerPlayer a, FakeSpeakerPlayer b) => (a.at - b.at).inMilliseconds.abs();

  group('playing together', () {
    test('a friend who joins while the room is paused waits silently at the same spot, then starts with everyone',
        () async {
      final room = await openRoom();
      final mine = FakeSpeakerPlayer();
      final host = hostWith(room, mine, start: const Duration(seconds: 40));
      await until(() => mine.playing, 'the host plays');
      host.pause();
      await until(() => !mine.playing, 'the host paused');
      final spot = host.timeline.value!.position;

      final friend = FakeSpeakerPlayer();
      await joinRoom(room, 'Redmi', friend);
      await until(() => friend.opens.isNotEmpty && friend.seeks.contains(spot), 'the friend waits at the spot');
      await wait(400);
      expect(friend.playing, isFalse, reason: 'a paused room makes no sound on a new phone');
      expect(friend.plays, isEmpty);

      host.play();
      await until(() => mine.playing && friend.playing, 'both play');
      expect((mine.plays.last - friend.plays.last).abs(), lessThan(40));
      await wait(300);
      expect(off(mine, friend), lessThan(40));
    });

    test('a seek while paused moves every phone there without a sound, and play starts them all there', () async {
      final room = await openRoom();
      final friend = FakeSpeakerPlayer();
      await joinRoom(room, 'Redmi', friend);
      final mine = FakeSpeakerPlayer();
      final host = hostWith(room, mine);
      await until(() => mine.playing && friend.playing, 'both play');
      host.pause();
      await until(() => !mine.playing && !friend.playing, 'both paused');

      host.seek(const Duration(minutes: 1, seconds: 30));
      await until(() => friend.at == const Duration(minutes: 1, seconds: 30), 'the friend moved');
      expect(mine.at, const Duration(minutes: 1, seconds: 30));
      await wait(300);
      expect(friend.playing || mine.playing, isFalse, reason: 'still paused after the seek');

      host.play();
      await until(() => mine.playing && friend.playing, 'both play');
      await wait(300);
      expect(friend.at, greaterThan(const Duration(minutes: 1, seconds: 30)));
      expect(off(mine, friend), lessThan(40));
    });

    test('tapping play/pause quickly many times leaves every phone in the same state at the same spot', () async {
      final room = await openRoom();
      final friend = FakeSpeakerPlayer();
      await joinRoom(room, 'Redmi', friend);
      final mine = FakeSpeakerPlayer();
      final host = hostWith(room, mine);
      await until(() => mine.playing && friend.playing, 'both play');
      await wait(200);

      for (var i = 0; i < 5; i++) {
        host.togglePlay(); // pause, play, pause, play, pause
        await wait(60);
      }
      expect(host.playing, isFalse);
      final spot = host.timeline.value!.position;
      await until(() => !mine.playing && !friend.playing, 'both end paused');
      await until(() => mine.at == spot && friend.at == spot, 'both on the room\'s spot');
    });

    test('next tapped quickly three times ends with every phone on the same song, in step', () async {
      final room = await openRoom();
      final friend = FakeSpeakerPlayer();
      await joinRoom(room, 'Redmi', friend);
      final mine = FakeSpeakerPlayer();
      final host = hostWith(room, mine);
      await until(() => mine.playing && friend.playing, 'both play');

      host
        ..next()
        ..next()
        ..next();
      expect(host.track.title, 'Chaleya');
      await until(() => mine.opens.last == songs[3].path && mine.playing, 'the host plays the 4th song');
      await until(() => friend.playing && friend.opens.length >= 2, 'the friend plays');
      await wait(400);
      expect(off(mine, friend), lessThan(40));
      expect(friend.at, lessThan(const Duration(seconds: 3)), reason: 'the new song starts from its beginning');
    });

    test('next on the last song does nothing; the song plays on', () async {
      final room = await openRoom();
      final mine = FakeSpeakerPlayer();
      final host = hostWith(room, mine, index: 3);
      await until(() => mine.playing, 'the host plays');
      host.next();
      await wait(200);
      expect(host.index.value, 3);
      expect(mine.playing, isTrue);
      expect(mine.opens, hasLength(1));
    });

    test('previous within the first 3 s goes to the song before; later it starts the song again', () async {
      final room = await openRoom();
      final mine = FakeSpeakerPlayer();
      final host = hostWith(room, mine, index: 1, start: const Duration(seconds: 20));
      await until(() => mine.playing, 'the host plays');
      host.previous();
      expect(host.index.value, 1, reason: '20 s in: back to the start of the same song');
      expect(host.timeline.value!.position, Duration.zero);
      await until(() => mine.at < const Duration(seconds: 2) && mine.playing, 'the song starts again');

      host.previous(); // within its first seconds
      expect(host.index.value, 0);
      await until(() => mine.opens.last == songs[0].path && mine.playing, 'the song before plays');
    });

    test('after the last song ends the room stops; play starts that song again on every phone', () async {
      final room = await openRoom();
      final friend = FakeSpeakerPlayer(length: const Duration(seconds: 2));
      await joinRoom(room, 'Redmi', friend);
      final mine = FakeSpeakerPlayer(length: const Duration(seconds: 2));
      final host = hostWith(room, mine, tracks: songs.sublist(3), start: const Duration(milliseconds: 1200));
      await until(() => mine.playing && friend.playing, 'both play');
      await until(() => !host.playing, 'the room stops at the end', timeout: const Duration(seconds: 4));
      await until(() => !mine.playing && !friend.playing, 'every phone is quiet');

      host.play();
      expect(host.timeline.value!.position, Duration.zero, reason: 'from the start, not the end');
      await until(() => mine.playing && friend.playing, 'both play again');
      await wait(300);
      expect(off(mine, friend), lessThan(40));
      expect(mine.at, lessThan(const Duration(seconds: 1)));
    });

    test('a seek past the end of the song goes on to the next song for everyone', () async {
      final room = await openRoom();
      final friend = FakeSpeakerPlayer();
      await joinRoom(room, 'Redmi', friend);
      final mine = FakeSpeakerPlayer();
      final host = hostWith(room, mine);
      await until(() => mine.playing && friend.playing, 'both play');
      host.seek(const Duration(minutes: 10));
      expect(host.timeline.value!.position, const Duration(minutes: 3), reason: 'clamped to the song');
      await until(() => host.index.value == 1, 'the next song');
      await until(() => friend.opens.length == 2 && friend.playing, 'the friend plays the next song');
    });

    test("a friend's phone slow to open a song (2 s) still ends up in step", () async {
      final room = await openRoom();
      final slow = FakeSpeakerPlayer(openTime: (_) => const Duration(seconds: 2), latency: 40);
      await joinRoom(room, 'Old Samsung', slow);
      final mine = FakeSpeakerPlayer();
      hostWith(room, mine);
      await until(() => mine.playing, 'the host plays');
      await until(() => slow.playing, 'the slow phone plays', timeout: const Duration(seconds: 5));
      await wait(800);
      expect(off(mine, slow), lessThan(40));
    });
  });

  group('sides', () {
    test('with three phones there is no one-tap stereo; "all both" gives every phone both sides', () async {
      final room = await openRoom();
      final a = FakeSpeakerPlayer(), b = FakeSpeakerPlayer();
      await joinRoom(room, 'Redmi', a);
      await joinRoom(room, 'Pixel', b);
      final mine = FakeSpeakerPlayer();
      final host = hostWith(room, mine);
      expect(host.canStereo, isFalse);
      host.stereo();
      await wait(200);
      expect([mine.channel, a.channel, b.channel], everyElement(SpeakerChannel.both));

      host
        ..setChannel(0, SpeakerChannel.left)
        ..setChannel(room.members.value.first.id, SpeakerChannel.right);
      await until(() => a.channel == SpeakerChannel.right, 'the friend plays right');
      host.allBoth();
      await until(() => a.channel == SpeakerChannel.both && b.channel == SpeakerChannel.both, 'friends both');
      expect(mine.channel, SpeakerChannel.both);
    });

    test('a third friend joining a stereo pair hears both sides, and stereo is no longer offered', () async {
      final room = await openRoom();
      final a = FakeSpeakerPlayer();
      await joinRoom(room, 'Redmi', a);
      final mine = FakeSpeakerPlayer();
      final host = hostWith(room, mine);
      host.stereo();
      await until(() => a.channel == SpeakerChannel.right, 'stereo');

      final c = FakeSpeakerPlayer();
      await joinRoom(room, 'Pixel', c);
      expect(host.canStereo, isFalse);
      await until(() => c.playing, 'the new phone plays');
      expect(c.channel, SpeakerChannel.both);
    });

    test('when the stereo friend leaves, the host phone plays both sides again (no half song)', () async {
      final room = await openRoom();
      final friend = FakeSpeakerPlayer();
      final guest = await joinRoom(room, 'Redmi', friend);
      final mine = FakeSpeakerPlayer();
      final host = hostWith(room, mine);
      host.stereo();
      await until(() => mine.channel == SpeakerChannel.left && friend.channel == SpeakerChannel.right, 'stereo');

      await guest.leave();
      await until(() => room.members.value.isEmpty, 'the friend left');
      await until(() => mine.channel == SpeakerChannel.both, 'the host phone plays both sides',
          timeout: const Duration(seconds: 2));
      expect(host.members.value.single.channel, SpeakerChannel.both);
    });

    test('a friend that left and joins again (not a blip) gets the side the room needs, not a stale one',
        () async {
      final room = await openRoom();
      final friend = FakeSpeakerPlayer();
      final first = await joinRoom(room, 'Redmi', friend);
      final mine = FakeSpeakerPlayer();
      final host = hostWith(room, mine);
      host.stereo();
      await until(() => friend.channel == SpeakerChannel.right, 'stereo');
      await first.leave();
      await until(() => room.members.value.isEmpty, 'the friend left');

      final again = FakeSpeakerPlayer();
      await joinRoom(room, 'Redmi', again);
      await until(() => again.playing, 'the friend plays again');
      await wait(300);
      // Either stereo is set up again or everyone plays both: never left alone on this phone with nothing right.
      final sides = {mine.channel, again.channel};
      expect(sides.containsAll({SpeakerChannel.left, SpeakerChannel.right}) || (sides.length == 1 && sides.first == SpeakerChannel.both),
          isTrue, reason: 'host ${mine.channel}, friend ${again.channel}');
    });
  });

  group('the app around the room', () {
    late List<String> said;
    late List<FakeSpeakerPlayer> made;

    setUp(() {
      made = [];
      JoraSpeakerService.newPlayer = () {
        final p = FakeSpeakerPlayer();
        made.add(p);
        return p;
      };
      said = [];
      JoraSpeakerService.say = said.add;
      JoraSpeakerService.takeAudioFocus = () async => const Stream<AudioInterruptionEvent>.empty();
      JoraSpeakerService.releaseAudioFocus = () async {};
    });

    test("when the host ends the room, a friend's phone goes quiet and says the host ended it", () async {
      final room = RoomHost('Galaxy A54', kind: RoomKind.speaker);
      await room.start(port: 0);
      final mine = FakeSpeakerPlayer();
      final host = SpeakerHost(room, mine, tracks: songs, hostName: 'Galaxy A54');
      final service = JoraSpeakerService();
      addTearDown(service.leave);
      expect(await service.join('127.0.0.1', room.port!), isTrue);
      await until(() => made.single.playing, "the friend's phone plays");

      await host.end();
      await until(() => service.role.value == SpeakerRole.none, 'the friend is out of the room');
      expect(made.single.playing, isFalse);
      expect(said, ['Galaxy A54 ended the room.']);
    });

    test('hosting a room and then joining another leaves the first, so one phone is never in two rooms', () async {
      final other = RoomHost('Pixel 8', kind: RoomKind.speaker);
      await other.start(port: 0);
      addTearDown(other.stop);
      final service = JoraSpeakerService();
      addTearDown(service.leave);
      await service.hostTracks(songs);
      expect(service.role.value, SpeakerRole.host);

      expect(await service.join('127.0.0.1', other.port!), isTrue);
      expect(service.role.value, SpeakerRole.guest);
      await until(() => other.members.value.length == 1, 'joined the other room');
      expect(service.members, isEmpty, reason: 'the hosted room is gone');
    });

    test('a Watch together room is not joined as a speaker room', () async {
      final movie = RoomHost('Galaxy A54');
      await movie.start(port: 0);
      addTearDown(movie.stop);
      final service = JoraSpeakerService();
      addTearDown(service.leave);
      final joined = await service.join('127.0.0.1', movie.port!);
      await wait(300);
      expect(joined && service.role.value == SpeakerRole.guest, isFalse);
    });

    test('fine-tuning stops at ±300 ms however often it is tapped', () {
      final service = JoraSpeakerService();
      for (var i = 0; i < 40; i++) {
        service.nudge(10);
      }
      expect(service.delayMs.value, 300);
      for (var i = 0; i < 80; i++) {
        service.nudge(-10);
      }
      expect(service.delayMs.value, -300);
    });

    test('the fine-tuning carries over to the next room this phone joins', () async {
      final service = JoraSpeakerService();
      addTearDown(service.leave);
      service.nudge(50);
      final room = await openRoom();
      final host = hostWith(room, FakeSpeakerPlayer());
      expect(await service.join('127.0.0.1', room.port!), isTrue);
      await until(() => made.single.playing, 'the friend plays');
      await wait(800);
      final mineAt = host.position;
      final friendAt = made.single.at;
      expect((mineAt - friendAt).inMilliseconds, inInclusiveRange(20, 80),
          reason: 'the friend sounds ~50 ms later than the room');
    });
  });
}
