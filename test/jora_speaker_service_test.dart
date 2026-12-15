import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
// The video player's own screen lock (media_kit_video counts who needs the screen on).
// ignore: implementation_imports
import 'package:media_kit_video/src/utils/wakelock.dart';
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

  setUp(() async {
    JoraSpeakerService.newPlayer = FakeSpeakerPlayer.new;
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
}
