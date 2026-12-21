import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/modules/jora_speaker/speaker_session.dart';
import 'package:toomu/app/modules/tv_link/tv_server.dart';
import 'package:toomu/app/modules/watch_together/room.dart';
import 'package:toomu/app/services/jora_speaker_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/tv_link_service.dart';
import 'package:toomu/app/services/video_session_service.dart';
import 'package:toomu/app/services/watch_together_service.dart';

import 'support/fake_speaker_player.dart';
import 'support/temp_storage.dart';

/// Watch together, Jora Speaker and TV Link on one phone at the same time: each was made alone, and they share
/// the room ports, the phone's player and its sound.
void main() {
  late Directory dir;
  var n = 0;
  late VideoSessionService session;
  late List<String> said;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  setUp(() async {
    WatchTogetherService.debugPort = 0;
    TvLinkService.debugPort = 0;
    Get.put(StorageService(await tempBox('nearby_${n++}', dir)));
    session = Get.put(VideoSessionService());
    JoraSpeakerService.newPlayer = FakeSpeakerPlayer.new;
    said = [];
    JoraSpeakerService.say = said.add;
    JoraSpeakerService.takeAudioFocus = () async => null;
    JoraSpeakerService.releaseAudioFocus = () async {};
  });

  tearDown(() async {
    if (Get.isRegistered<JoraSpeakerService>()) await JoraSpeakerService.to.leave();
    if (Get.isRegistered<WatchTogetherService>()) await WatchTogetherService.to.leave();
    if (Get.isRegistered<TvLinkService>()) await TvLinkService.to.stop(resume: false);
    WatchTogetherService.debugPort = null;
    TvLinkService.debugPort = null;
    Get.reset();
  });

  void show(String name) {
    final f = File('${dir.path}/$name.mp4')..writeAsBytesSync(List.filled(100, 1));
    session.items.assignAll([VideoItem.file(f.path, title: name)]);
    session.index.value = 0;
  }

  test('tapping "Start a room" twice leaves no second room running after the room ends', () async {
    show('Movie');
    final together = WatchTogetherService.to;
    final before = RoomHost.debugRunning;
    await Future.wait([together.startHosting(), together.startHosting()]);
    expect(together.role.value, TogetherRole.host);
    expect(RoomHost.debugRunning - before, 1, reason: 'one room');
    await together.leave();
    expect(RoomHost.debugRunning, before, reason: 'no room left on the Wi-Fi (holding a port Jora Speaker needs)');
  });

  test('a room whose player closed while it was starting does not stay on the Wi-Fi', () async {
    show('Movie');
    final together = WatchTogetherService.to;
    final before = RoomHost.debugRunning;
    final starting = together.startHosting();
    await together.leave(); // the player closed (VideoSessionService.onSessionEnd)
    await starting;
    expect(together.role.value, TogetherRole.none);
    expect(RoomHost.debugRunning, before);
  });

  test("joining a speaker room while watching in a friend's room leaves that room instead of pausing it for "
      'everyone', () async {
    final watchRoom = RoomHost('Pixel 8');
    final watchPort = await watchRoom.start(port: 0);
    addTearDown(watchRoom.stop);
    final commands = <({bool? playing, Duration? position, double? rate})>[];
    watchRoom.commands.listen(commands.add);
    final together = WatchTogetherService.to;
    expect(await together.join('127.0.0.1', watchPort), isTrue);
    await until(() => watchRoom.members.value.length == 1);

    final speakerRoom = RoomHost('Galaxy A54', kind: RoomKind.speaker);
    final speakerPort = await speakerRoom.start(port: 0);
    addTearDown(speakerRoom.stop);
    expect(await JoraSpeakerService.to.join('127.0.0.1', speakerPort), isTrue);

    expect(together.role.value, TogetherRole.none);
    await until(() => watchRoom.members.value.isEmpty);
    expect(commands, isEmpty, reason: "the friends' movie isn't paused");
  });

  test("starting a speaker room pauses the TV playing this phone's video, so two sounds don't play at once",
      () async {
    show('Movie');
    final tv = TvLinkService.to;
    tv.pausePhone = () async {};
    tv.keepAwake = (_) {};
    await tv.start();
    expect(tv.debugServer!.playing, isTrue);
    await JoraSpeakerService.to.hostTracks(const [SpeakerTrack(title: 'Tum Hi Ho', path: '/music/tum_hi_ho.mp3')]);
    expect(JoraSpeakerService.to.role.value, SpeakerRole.host);
    expect(tv.debugServer!.playing, isFalse);
  });

  test('a TV taking over the video while the phone hosts a speaker room pauses the room for everyone', () async {
    show('Movie');
    final speaker = JoraSpeakerService.to;
    await speaker.hostTracks(const [SpeakerTrack(title: 'Tum Hi Ho', path: '/music/tum_hi_ho.mp3')]);
    expect(speaker.timeline.value!.playing, isTrue);
    final tv = TvLinkService.to;
    tv.pausePhone = () async {};
    tv.keepAwake = (_) {};
    await tv.start();
    final server = tv.debugServer!;
    final ws = await WebSocket.connect('ws://127.0.0.1:${server.port}${TvLinkServer.socketPath}');
    addTearDown(ws.close);
    ws.add(jsonEncode({'t': 'hello', 'k': server.pageToken})); // the TV opened the page: it plays the movie
    await until(() => tv.phase.value == TvLinkPhase.connected);
    await until(() => speaker.timeline.value?.playing == false);
    expect(speaker.role.value, SpeakerRole.host);
  });
}

Future<void> until(bool Function() ok) async {
  final end = DateTime.now().add(const Duration(seconds: 5));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('condition never met');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
