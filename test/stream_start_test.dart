import 'dart:async';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/modules/video_player/controllers/video_playback_controller.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';

import 'support/temp_storage.dart';

/// "Sometimes videos not playing": a YouTube stream that never starts, or fails with nothing left to try, left the
/// spinner turning for ever without a word.
class _Streams implements PlayerStream {
  final positions = StreamController<Duration>.broadcast();

  @override
  Stream<Duration> get position => positions.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayer implements Player {
  @override
  PlayerState state = const PlayerState();
  final feed = _Streams();

  @override
  PlayerStream get stream => feed;
  @override
  PlatformPlayer? get platform => null;
  @override
  Future<void> stop() async {}
  @override
  Future<void> seek(Duration duration) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session extends VideoSessionService {
  final fake = _FakePlayer();
  final opened = <String>[];

  @override
  Player get player => fake;

  @override
  bool attach(VideoPlaylist args, void Function(MethodCall call) onPlatformCall) {
    items.assignAll(args.items);
    index.value = 0;
    return false;
  }

  @override
  Future<void> openItem(VideoItem item, {bool play = true, Duration? start}) async {
    opened.add(item.uri);
    fake.state = PlayerState(playing: play); // loading: nothing known yet
  }

  @override
  Future<VideoItem?> replacementFor(VideoItem failed) async => failed.fallback;

  @override
  Future<void> logDecoder() async {}

  @override
  Future<void> logHealth(String after) async {}
}

class _Player extends VideoPlaybackController {
  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  // ignore: must_call_super
  void onClose() {}
}

const _simple = VideoItem(uri: 'https://v/360.mp4', title: 'A video', remoteKey: 'yt:aaaaaaaaaaa');
const _sharp = VideoItem(uri: 'https://v/1440.webm', title: 'A video', remoteKey: 'yt:aaaaaaaaaaa', fallback: _simple);

void main() {
  late Directory dir;
  var n = 0;
  late _Session session;
  late _Player c;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  Future<void> play(WidgetTester tester, VideoItem item) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('toomu/video'),
      (_) async => null,
    );
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('ss_${n++}', dir)));
      Get.put(StorageService(await tempBox('ss_pos_${n++}', dir)), tag: StorageService.positionsBox);
      Get.put(SettingsService().init());
    });
    session = Get.put<VideoSessionService>(_Session()) as _Session;
    addTearDown(Get.reset);
    c = _Player();
    Get.put<VideoPlaybackController>(c);
    await tester.pumpWidget(const GetMaterialApp(home: Scaffold()));
    await c.load(VideoPlaylist([item], 0));
  }

  /// The player, as mpv reports it: loaded, at [at].
  void loaded(Duration at, {bool playing = true, Duration buffer = Duration.zero}) {
    session.fake.state = PlayerState(
      playing: playing,
      duration: const Duration(minutes: 10),
      position: at,
      buffer: buffer,
    );
    session.fake.feed.positions.add(at);
  }

  /// Playing: mpv reports the position every moment.
  void plays() {
    loaded(const Duration(seconds: 1));
    loaded(const Duration(seconds: 2));
  }

  final message = find.text("Can't play this video");

  Future<void> wait(WidgetTester tester, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  testWidgets('a stream that never starts moves on to the simpler one by itself', (tester) async {
    await play(tester, _sharp);
    await wait(tester, 30);
    expect(session.opened, [_sharp.uri, _simple.uri]);
    plays();
    await wait(tester, 60);
    expect(message, findsNothing);
    expect(session.opened, [_sharp.uri, _simple.uri]);
  });

  testWidgets('a stream that never starts, with nothing left to try, says so', (tester) async {
    await play(tester, _simple);
    await wait(tester, 22);
    expect(message, findsOneWidget);
    expect(session.opened, [_simple.uri], reason: 'not opened over and over');
    await wait(tester, 40);
  });

  testWidgets('the simpler stream never starting either ends in the message, not a spinner', (tester) async {
    await play(tester, _sharp);
    await wait(tester, 43);
    expect(session.opened, [_sharp.uri, _simple.uri]);
    expect(message, findsOneWidget);
    await wait(tester, 40);
  });

  testWidgets('an error with nothing left to try says so', (tester) async {
    await play(tester, _simple);
    unawaited(c.onPlayerError('tcp: connection reset'));
    await wait(tester, 5);
    expect(message, findsOneWidget);
    await wait(tester, 60);
  });

  testWidgets('a video that plays is left alone, even if mpv reports a harmless error', (tester) async {
    await play(tester, _sharp);
    loaded(const Duration(seconds: 1));
    unawaited(c.onPlayerError('some warning'));
    await tester.pump(const Duration(seconds: 1));
    loaded(const Duration(seconds: 3));
    await wait(tester, 60);
    expect(session.opened, [_sharp.uri]);
    expect(message, findsNothing);
  });

  testWidgets('paused just after it loaded: not stuck', (tester) async {
    await play(tester, _sharp);
    loaded(Duration.zero, playing: false);
    await wait(tester, 60);
    expect(session.opened, [_sharp.uri]);
    expect(message, findsNothing);
  });

  testWidgets('a slow network still filling the buffer is given its time', (tester) async {
    await play(tester, _sharp);
    for (var i = 1; i <= 6; i++) {
      loaded(Duration.zero, buffer: Duration(seconds: i));
      await wait(tester, 10);
    }
    plays(); // enough buffered at last
    await wait(tester, 40);
    expect(session.opened, [_sharp.uri]);
    expect(message, findsNothing);
  });

  testWidgets('another video picked before the time is up: the first one is forgotten', (tester) async {
    await play(tester, _simple);
    await wait(tester, 10);
    await c.load(const VideoPlaylist([_sharp], 0));
    plays();
    await wait(tester, 60);
    expect(session.opened, [_simple.uri, _sharp.uri]);
    expect(message, findsNothing);
  });
}
