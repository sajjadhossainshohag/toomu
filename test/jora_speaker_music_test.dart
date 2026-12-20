import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:just_audio/just_audio.dart';
import 'package:toomu/app/data/models/track.dart';
import 'package:toomu/app/modules/jora_speaker/speaker_session.dart';
import 'package:toomu/app/modules/jora_speaker/views/jora_speaker_sheet.dart';
import 'package:toomu/app/modules/player/controllers/player_controller.dart';
import 'package:toomu/app/modules/player/views/player_view.dart';
import 'package:toomu/app/modules/watch_together/room.dart';
import 'package:toomu/app/services/audio_player_service.dart';
import 'package:toomu/app/services/jora_speaker_service.dart';
import 'package:toomu/app/services/storage_service.dart';

import 'support/fake_speaker_player.dart';
import 'support/temp_storage.dart';

/// The music player and Jora Speaker on one phone: what a person does with both, and what they expect.

/// The app's music player without a real player: "playing" is what the person pressed.
class _Music extends AudioPlayerService {
  int pauses = 0;

  @override
  Future<void> pause() async {
    pauses++;
    playing.value = false;
  }
}

/// No Wi-Fi search in tests.
class _Speaker extends JoraSpeakerService {
  @override
  Future<List<FoundRoom>> findRooms() async => const [];
}

Future<void> until(bool Function() ok, String what, {Duration timeout = const Duration(seconds: 6)}) async {
  final end = DateTime.now().add(timeout);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting until $what');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Directory dir;
  var n = 0;
  late List<String> said;
  late List<FakeSpeakerPlayer> made;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  setUp(() {
    SpeakerFollower.checkEvery = const Duration(milliseconds: 40);
    SpeakerFollower.settle = const Duration(milliseconds: 120);
    SpeakerHost.trackLead = const Duration(milliseconds: 700);
    SpeakerHost.playLead = const Duration(milliseconds: 400);
    SpeakerHost.pauseLead = const Duration(milliseconds: 300);
    SpeakerGuest.reportEvery = const Duration(milliseconds: 100);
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

  /// Song files on this phone (a room serves only files).
  Future<List<Track>> songsOnPhone(List<String> titles) async {
    final folder = await Directory('${dir.path}/music_${n++}').create();
    return [
      for (final t in titles)
        Track(
          id: 'local:$t',
          title: t,
          uri: 'file://${folder.path}/$t.mp3',
          path: (await File('${folder.path}/$t.mp3').writeAsString('ID3')).path,
        ),
    ];
  }

  const youtubeSong = Track(id: 'yt:abc', title: 'A YouTube song', uri: 'https://youtube.com/watch?v=abc');

  Future<_Music> music() async {
    Get.put(StorageService(await tempBox('jm_main_${n++}', dir)));
    Get.put(StorageService(await tempBox('jm_queue_${n++}', dir)), tag: StorageService.queueBox);
    final m = Get.put<AudioPlayerService>(_Music()) as _Music;
    addTearDown(Get.reset);
    return m;
  }

  Track withSource(Track t) => Track(
        id: t.id,
        title: t.title,
        uri: t.uri,
        sourceBuilder: (item) => AudioSource.uri(Uri.parse(t.uri)),
      );

  group('the music player and a room on this phone', () {
    test('starting a room from the music player pauses the music and plays the same song from the same spot',
        () async {
      final m = await music();
      final files = await songsOnPhone(['Tum Hi Ho', 'Kesariya', 'Chaleya']);
      // The queue: a file, a YouTube song, the playing file, a deleted file, a file.
      final deleted = Track(id: 'local:gone', title: 'Deleted', uri: 'file:///nowhere/gone.mp3', path: '/nowhere/gone.mp3');
      m.queue.assignAll([files[0], withSource(youtubeSong), files[1], deleted, files[2]]);
      m.currentIndex.value = 2;
      m.position.value = const Duration(seconds: 42);
      m.playing.value = true;
      final speaker = Get.put(JoraSpeakerService());
      addTearDown(speaker.leave);

      expect(speaker.canHost, isTrue);
      await speaker.startHosting();
      expect(speaker.role.value, SpeakerRole.host);
      expect(m.playing.value, isFalse, reason: 'two songs at once');
      expect(speaker.title.value, 'Kesariya');
      expect(speaker.count.value, 3, reason: 'the YouTube song and the deleted file are left out');
      expect(speaker.index.value, 1);
      await until(() => made.single.playing, 'the room plays');
      expect(made.single.opens.single, files[1].path);
      expect(speaker.timeline.value!.position, const Duration(seconds: 42));
    });

    test('a YouTube song in the music player can\'t start a room; the music plays on', () async {
      final m = await music();
      m.queue.assignAll([withSource(youtubeSong)]);
      m.currentIndex.value = 0;
      m.playing.value = true;
      final speaker = Get.put(JoraSpeakerService());
      addTearDown(speaker.leave);
      expect(speaker.canHost, isFalse);
      await speaker.startHosting();
      expect(speaker.role.value, SpeakerRole.none);
      expect(m.playing.value, isTrue);
    });

    test('playing music on the host phone pauses the room for everyone', () async {
      final m = await music();
      m.queue.assignAll(await songsOnPhone(['Tum Hi Ho']));
      m.currentIndex.value = 0;
      final speaker = Get.put(JoraSpeakerService());
      addTearDown(speaker.leave);
      await speaker.startHosting();
      await until(() => made.single.playing, 'the room plays');

      m.playing.value = true; // the person presses play in the music player
      await until(() => !made.single.playing, 'the room is paused');
      expect(speaker.timeline.value!.playing, isFalse);
      expect(said.last, 'Paused for everyone while this phone plays something else.');
    });

    test('playing the room again on the host phone pauses the music player (never two songs at once)', () async {
      final m = await music();
      m.queue.assignAll(await songsOnPhone(['Tum Hi Ho']));
      m.currentIndex.value = 0;
      final speaker = Get.put(JoraSpeakerService());
      addTearDown(speaker.leave);
      await speaker.startHosting();
      await until(() => made.single.playing, 'the room plays');
      m.playing.value = true;
      await until(() => !made.single.playing, 'the room is paused');

      speaker.togglePlay(); // play, in the Jora Speaker sheet
      await until(() => made.single.playing, 'the room plays again');
      expect(m.playing.value, isFalse, reason: 'the music player still plays under the room');
    });

    test("a friend's phone that plays its own music leaves the room; the host sees it go", () async {
      final m = await music();
      final room = RoomHost('Galaxy A54', kind: RoomKind.speaker);
      await room.start(port: 0);
      final host = SpeakerHost(room, FakeSpeakerPlayer(),
          tracks: const [SpeakerTrack(title: 'Tum Hi Ho', path: '/music/tum_hi_ho.mp3')], hostName: 'Galaxy A54');
      addTearDown(host.end);
      m.playing.value = true; // the friend was listening to music
      final speaker = Get.put(JoraSpeakerService());
      addTearDown(speaker.leave);
      expect(await speaker.join('127.0.0.1', room.port!), isTrue);
      expect(m.playing.value, isFalse, reason: 'joining pauses the music');
      await until(() => made.single.playing, 'the friend plays the room');

      m.playing.value = true;
      await until(() => speaker.role.value == SpeakerRole.none, 'the friend left');
      expect(said.last, 'Left the room: this phone plays something else.');
      await until(() => room.members.value.isEmpty, 'the host sees it go');
      expect(made.single.playing, isFalse);
    });
  });

  group('the screens', () {
    Future<(_Music, _Speaker)> screen(WidgetTester tester) async {
      tester.view
        ..physicalSize = const Size(412, 915)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late _Music m;
      late List<Track> files;
      await tester.runAsync(() async {
        m = await music();
        files = await songsOnPhone(['Tum Hi Ho', 'Kesariya']);
      });
      m.queue.assignAll(files);
      m.currentIndex.value = 0;
      final speaker = Get.put<JoraSpeakerService>(_Speaker()) as _Speaker;
      Get.put(PlayerController());
      return (m, speaker);
    }

    testWidgets('in a room the full player shows the room panel instead of its own controls, and gets them back',
        (tester) async {
      final (_, speaker) = await screen(tester);
      await tester.pumpWidget(const MaterialApp(home: PlayerView()));
      expect(find.byTooltip('Queue'), findsOneWidget);
      expect(find.text('Jora Speaker is on'), findsNothing);

      speaker
        ..role.value = SpeakerRole.host
        ..title.value = 'Tum Hi Ho';
      await tester.pump();
      expect(find.text('Jora Speaker is on'), findsOneWidget);
      expect(find.text('Play, pause and sides'), findsOneWidget);
      expect(find.byIcon(Icons.skip_next_rounded), findsNothing, reason: "the music player's own controls");

      speaker.role.value = SpeakerRole.guest;
      speaker.hostName.value = 'Galaxy A54';
      await tester.pump();
      expect(find.text('Playing with Galaxy A54'), findsOneWidget);

      speaker.role.value = SpeakerRole.none;
      await tester.pump();
      expect(find.text('Playing with Galaxy A54'), findsNothing);
    });

    testWidgets("as the room moves on, the full player's big title shows the song every phone plays", (tester) async {
      final (_, speaker) = await screen(tester);
      speaker
        ..role.value = SpeakerRole.host
        ..title.value = 'Tum Hi Ho';
      await tester.pumpWidget(const MaterialApp(home: PlayerView()));
      speaker.title.value = 'Kesariya'; // the room went on to the next song
      await tester.pump();
      expect(find.text('Kesariya'), findsOneWidget, reason: 'the big title is the song the room plays');
      expect(find.text('Tum Hi Ho'), findsNothing, reason: 'the music player\'s paused song looks like it plays');
    });

    testWidgets("as a friend, the full player doesn't show this phone's own paused song as playing", (tester) async {
      final (_, speaker) = await screen(tester);
      speaker
        ..role.value = SpeakerRole.guest
        ..hostName.value = 'Galaxy A54'
        ..title.value = 'Bohemian Rhapsody';
      await tester.pumpWidget(const MaterialApp(home: PlayerView()));
      await tester.pump();
      expect(find.text('Tum Hi Ho'), findsNothing, reason: "this phone's own song is paused, the room plays another");
    });

    testWidgets('Music tab → Jora Speaker with a song on this phone in the player offers to start a room',
        (tester) async {
      await screen(tester);
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: JoraSpeakerSheet(fromPlayer: false))));
      await tester.pump();
      expect(find.text('Join a friend nearby'), findsOneWidget);
      expect(find.text('Start with this song'), findsOneWidget,
          reason: 'the Music tab is where people look for it; it said "start it from the music player"');
    });

    testWidgets('Music tab → Jora Speaker while hosting shows the room, with End', (tester) async {
      final (_, speaker) = await screen(tester);
      speaker
        ..role.value = SpeakerRole.host
        ..title.value = 'Tum Hi Ho'
        ..count.value = 2;
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: JoraSpeakerSheet(fromPlayer: false))));
      await tester.pump();
      expect(find.text('End Jora Speaker', skipOffstage: false), findsOneWidget);
      expect(find.text('Join a friend nearby'), findsNothing);
      await tester.pumpWidget(const SizedBox()); // stops the sheet's clock
    });
  });
}
