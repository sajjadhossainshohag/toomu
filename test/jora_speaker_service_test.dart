import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
// The video player's own screen lock (media_kit_video counts who needs the screen on).
// ignore: implementation_imports
import 'package:media_kit_video/src/utils/wakelock.dart';
import 'package:toomu/app/modules/jora_speaker/speaker_session.dart';
import 'package:toomu/app/modules/watch_together/room.dart';
import 'package:toomu/app/services/jora_speaker_service.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';

import 'support/fake_speaker_player.dart';

/// The phone's screen: kept on or not.
class _Screen extends WakelockPlusPlatformInterface {
  bool on = false;

  @override
  Future<void> toggle({required bool enable}) async => on = enable;

  @override
  Future<bool> get enabled async => on;
}

void main() {
  late RoomHost room;

  late List<String> said;
  late StreamController<AudioInterruptionEvent> focus;
  late int focusTaken, focusReleased;

  setUp(() async {
    JoraSpeakerService.newPlayer = FakeSpeakerPlayer.new;
    said = [];
    JoraSpeakerService.say = said.add;
    focus = StreamController<AudioInterruptionEvent>.broadcast();
    focusTaken = focusReleased = 0;
    JoraSpeakerService.takeAudioFocus = () async {
      focusTaken++;
      return focus.stream;
    };
    JoraSpeakerService.releaseAudioFocus = () async => focusReleased++;
    room = RoomHost('Galaxy A54', kind: RoomKind.speaker);
    await room.start(port: 0);
    addTearDown(room.stop);
  });

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 300));

  test('tapping a room twice quickly joins it once, not twice on the same player', () async {
    final service = JoraSpeakerService();
    addTearDown(service.leave);
    await Future.wait([service.join('127.0.0.1', room.port!), service.join('127.0.0.1', room.port!)]);
    await settle();
    expect(room.members.value, hasLength(1));
    expect(service.role.value, SpeakerRole.guest);
  });

  test('leaving while still joining does not end up in the room', () async {
    final service = JoraSpeakerService();
    addTearDown(service.leave);
    final joining = service.join('127.0.0.1', room.port!);
    await service.leave();
    expect(await joining, isFalse);
    await settle();
    expect(service.role.value, SpeakerRole.none);
    expect(room.members.value, isEmpty);
  });

  test("leaving a room for a video keeps the screen on for the video, and a paused video doesn't let it lock "
      'mid-room', () async {
    final screen = _Screen();
    final before = wakelockPlusPlatformInstance;
    wakelockPlusPlatformInstance = screen;
    addTearDown(() => wakelockPlusPlatformInstance = before);
    final service = Get.put(JoraSpeakerService());
    addTearDown(Get.reset);
    addTearDown(service.leave);
    Future<void> flush() => Future<void>.delayed(const Duration(milliseconds: 20));

    expect(await service.join('127.0.0.1', room.port!), isTrue);
    await flush();
    expect(screen.on, isTrue, reason: 'kept on in a room');

    final video = Wakelock();
    video
      ..enable() // a video plays (the room pauses for it)...
      ..disable(); // ...and is paused again: the room still plays on this phone
    await flush();
    expect(screen.on, isTrue, reason: 'the room still needs the screen on');

    video.enable(); // a video plays: this friend's phone leaves the room
    await service.leave();
    await flush();
    expect(screen.on, isTrue, reason: 'the video still needs the screen on');
    video.disable();
    await flush();
    expect(screen.on, isFalse);
  });

  test("a friend's phone that loses the host for good says the connection was lost, not that the host ended it",
      () async {
    final delays = RoomGuest.reconnectDelays;
    RoomGuest.reconnectDelays = const [Duration(milliseconds: 50), Duration(milliseconds: 100)];
    addTearDown(() => RoomGuest.reconnectDelays = delays);
    final service = JoraSpeakerService();
    addTearDown(service.leave);
    expect(await service.join('127.0.0.1', room.port!), isTrue);
    await settle();
    await room.vanish();
    final end = DateTime.now().add(const Duration(seconds: 5));
    while (service.role.value != SpeakerRole.none && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(service.role.value, SpeakerRole.none);
    expect(said.single, "Lost the connection to Galaxy A54's room.");
  });

  test("a friend's phone in a room leaves it when a call comes in, and gives the sound back after", () async {
    final service = JoraSpeakerService();
    addTearDown(service.leave);
    expect(await service.join('127.0.0.1', room.port!), isTrue);
    expect(focusTaken, 1, reason: 'the room takes the audio focus');
    focus.add(AudioInterruptionEvent(true, AudioInterruptionType.pause)); // the phone rings
    await settle();
    expect(service.role.value, SpeakerRole.none);
    expect(focusReleased, 1);
  });

  test('a call on the host phone pauses the room for everyone, and it plays on after the call', () async {
    final service = JoraSpeakerService();
    addTearDown(service.leave);
    await service.hostTracks(const [SpeakerTrack(title: 'Tum Hi Ho', path: '/music/tum_hi_ho.mp3')]);
    expect(service.role.value, SpeakerRole.host);
    expect(service.timeline.value!.playing, isTrue);

    focus.add(AudioInterruptionEvent(true, AudioInterruptionType.pause));
    await settle();
    expect(service.timeline.value!.playing, isFalse, reason: 'paused while the phone rings');
    expect(service.role.value, SpeakerRole.host);

    focus.add(AudioInterruptionEvent(false, AudioInterruptionType.pause)); // the call ended
    await settle();
    expect(service.timeline.value!.playing, isTrue);
  });

  test("another app's music on the host phone pauses the room and doesn't start it again by itself", () async {
    final service = JoraSpeakerService();
    addTearDown(service.leave);
    await service.hostTracks(const [SpeakerTrack(title: 'Tum Hi Ho', path: '/music/tum_hi_ho.mp3')]);
    focus.add(AudioInterruptionEvent(true, AudioInterruptionType.unknown));
    await settle();
    expect(service.timeline.value!.playing, isFalse);
    focus.add(AudioInterruptionEvent(false, AudioInterruptionType.pause));
    await settle();
    expect(service.timeline.value!.playing, isFalse);

    // Android dropped the room's focus for good: playing again takes it back, and still hears the next call.
    service.togglePlay();
    await settle();
    expect(service.timeline.value!.playing, isTrue);
    expect(focusTaken, 2);
    expect(focus.hasListener, isTrue);
  });

  test('a notification sound (ducking) leaves the room alone', () async {
    final service = JoraSpeakerService();
    addTearDown(service.leave);
    expect(await service.join('127.0.0.1', room.port!), isTrue);
    focus.add(AudioInterruptionEvent(true, AudioInterruptionType.duck));
    await settle();
    expect(service.role.value, SpeakerRole.guest);
  });
}
