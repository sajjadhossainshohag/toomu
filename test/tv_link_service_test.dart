import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/core/utils/host_os.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/data/models/yt_info.dart';
import 'package:toomu/app/modules/tv_link/tv_server.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/tv_link_service.dart';
import 'package:toomu/app/services/video_session_service.dart';
import 'package:toomu/app/services/watch_together_service.dart';
import 'package:toomu/app/services/ytdlp_service.dart';

import 'support/temp_storage.dart';

/// TV Link's phone side (TvLinkService) with the video session's list and a real server on this machine; the
/// phone's player is stood in for by [TvLinkService.pausePhone].
void main() {
  late Directory dir;
  var n = 0;
  late VideoSessionService session;
  late _SlowYtDlp ytdlp;
  late TvLinkService tv;
  var phonePauses = 0;
  var awake = false;
  var endedOnTv = 0;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  setUp(() async {
    TvLinkService.debugPort = 0;
    HostOs.override = 'android'; // yt-dlp finds the TV's version of a YouTube video
    Get.put(StorageService(await tempBox('tv_${n++}', dir)));
    session = Get.put(VideoSessionService());
    ytdlp = _SlowYtDlp();
    Get.put<YtDlpService>(ytdlp);
    tv = TvLinkService.to;
    phonePauses = 0;
    tv.pausePhone = () async => phonePauses++;
    awake = false;
    tv.keepAwake = (on) => awake = on;
    endedOnTv = 0;
    tv.videoEnded = () async => endedOnTv++;
  });

  tearDown(() async {
    for (final c in ytdlp.lookups.values) {
      if (!c.isCompleted) c.completeError(StateError('test over'));
    }
    await tv.stop(resume: false);
    HostOs.override = null;
    TvLinkService.debugPort = null;
    Get.reset();
  });

  VideoItem file(String name) {
    final f = File('${dir.path}/$name.mp4')..writeAsBytesSync(List.filled(100, 1));
    return VideoItem.file(f.path, title: name);
  }

  VideoItem youtube(String id) => VideoItem(uri: '', title: 'YouTube $id', remoteKey: 'yt:$id');

  YtInfo muxed(String id) => YtInfo(id: id, title: id, uploader: '', formats: [
        YtFormat(
          formatId: '18',
          ext: 'mp4',
          vcodec: 'avc1.42001E',
          acodec: 'mp4a.40.2',
          height: 360,
          url: 'https://rr1.googlevideo.com/videoplayback?itag=18&id=$id',
        ),
      ]);

  void show(List<VideoItem> items, [int index = 0]) {
    session.items.assignAll(items);
    session.index.value = index;
  }

  String? onTv() => tv.debugServer?.media?.title;

  test('a video picked on the phone while TV Link was starting is the one the TV gets', () async {
    show([youtube('slow'), file('Picked')]);
    final starting = tv.start();
    await until(() => ytdlp.lookups.containsKey('slow'));
    session.index.value = 1; // the person picks another video while YouTube is looked up
    ytdlp.lookups['slow']!.complete(muxed('slow'));
    await starting;
    await until(() => onTv() == 'Picked');
  });

  test("a slow video doesn't replace the one picked after it", () async {
    show([file('First'), youtube('slow'), file('Last')]);
    await tv.start();
    expect(onTv(), 'First');
    session.index.value = 1; // YouTube: looked up for a while
    await until(() => ytdlp.lookups.containsKey('slow'));
    session.index.value = 2; // a file: on the TV at once
    await until(() => onTv() == 'Last');
    ytdlp.lookups['slow']!.complete(muxed('slow'));
    await pumpEventQueue(times: 50);
    expect(onTv(), 'Last', reason: 'the phone shows "Last"');
  });

  test('a TV that opens the page while the phone still gets the video ready takes over from the phone', () async {
    show([youtube('slow')]);
    final starting = tv.start();
    await until(() => ytdlp.lookups.containsKey('slow'));
    final server = tv.debugServer!;
    final ws = await WebSocket.connect('ws://127.0.0.1:${server.port}${TvLinkServer.socketPath}');
    addTearDown(ws.close);
    ws.add(jsonEncode({'t': 'hello', 'k': server.pageToken}));
    await until(() => server.screens.value == 1);
    ytdlp.lookups['slow']!.complete(muxed('slow'));
    await starting;
    await until(() => tv.phase.value == TvLinkPhase.connected);
    expect(phonePauses, 1, reason: 'the TV plays, the phone pauses');
  });

  test("the phone doesn't play along when the next video starts while the TV plays", () async {
    show([file('One'), file('Two')]);
    await tv.start();
    final server = tv.debugServer!;
    final ws = await WebSocket.connect('ws://127.0.0.1:${server.port}${TvLinkServer.socketPath}');
    addTearDown(ws.close);
    ws.add(jsonEncode({'t': 'hello', 'k': server.pageToken}));
    await until(() => tv.phase.value == TvLinkPhase.connected);
    expect(phonePauses, 1);

    session.index.value = 1; // Next on the phone: the player opens it and plays
    session.playing.value = true;
    await until(() => onTv() == 'Two');
    await pumpEventQueue();
    expect(phonePauses, 2, reason: 'the TV plays "Two"; the phone stays the remote');

    session.playing.value = false;
    session.playing.value = true; // the person presses play on the phone themselves
    await pumpEventQueue();
    expect(phonePauses, 2);
  });

  test("a private video opened while the TV plays isn't sent and plays on the phone", () async {
    show([file('One'), file('Secret')]);
    await tv.start();
    final server = tv.debugServer!;
    final ws = await WebSocket.connect('ws://127.0.0.1:${server.port}${TvLinkServer.socketPath}');
    addTearDown(ws.close);
    ws.add(jsonEncode({'t': 'hello', 'k': server.pageToken}));
    await until(() => tv.phase.value == TvLinkPhase.connected);
    final link = server.mediaUrlPath;

    session.private = true; // the private folder's player opens
    session.index.value = 1;
    session.playing.value = true;
    await pumpEventQueue();
    expect(onTv(), 'One');
    expect(server.mediaUrlPath, link);
    expect(tv.error.value, contains('private folder'));
    expect(phonePauses, 1, reason: 'only the first TV paused the phone');
  });

  Future<WebSocket> tvJoins() async {
    final server = tv.debugServer!;
    final ws = await WebSocket.connect('ws://127.0.0.1:${server.port}${TvLinkServer.socketPath}');
    addTearDown(ws.close);
    ws.add(jsonEncode({'t': 'hello', 'k': server.pageToken}));
    await until(() => tv.phase.value == TvLinkPhase.connected);
    return ws;
  }

  test("the phone's screen doesn't lock (and stop serving) while its own player is paused for the TV", () async {
    show([file('Movie')]);
    await tv.start();
    expect(awake, isFalse, reason: 'no TV yet');
    final ws = await tvJoins();
    expect(awake, isTrue);
    await ws.close();
    await until(() => tv.phase.value == TvLinkPhase.waiting);
    expect(awake, isFalse, reason: 'the TV left');
    await tvJoins();
    expect(awake, isTrue);
    await tv.stop(resume: false);
    expect(awake, isFalse, reason: 'TV Link ended');
  });

  test('a video that ends on the TV goes on to the next one, as on the phone (once)', () async {
    show([file('One'), file('Two')]);
    await tv.start();
    final ws = await tvJoins();
    Map<String, Object?> report({required bool ended}) => {
          't': 'status',
          'pos': 60000,
          'dur': 60000,
          'playing': !ended,
          'ended': ended,
          'n': 1 << 30,
        };
    ws.add(jsonEncode(report(ended: false)));
    await until(() => tv.debugServer!.status.value != null);
    expect(endedOnTv, 0);
    ws.add(jsonEncode(report(ended: true)));
    await until(() => endedOnTv == 1);
    ws.add(jsonEncode(report(ended: true))); // the TV says so every second
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(endedOnTv, 1);
  });

  test("TV Link doesn't start in a Watch together room (the TV can't follow the room)", () async {
    show([file('Movie')]);
    WatchTogetherService.to.role.value = TogetherRole.guest;
    await tv.start();
    expect(tv.phase.value, TvLinkPhase.failed);
    expect(tv.error.value, contains('Watch together'));
    expect(tv.debugServer, isNull);
  });

  test('starting a Watch together room takes the video back from the TV, so friends and TV never disagree',
      () async {
    WatchTogetherService.debugPort = 0;
    addTearDown(() => WatchTogetherService.debugPort = null);
    show([file('Movie')]);
    await tv.start();
    expect(tv.active, isTrue);
    final together = WatchTogetherService.to;
    addTearDown(together.leave);
    await together.startHosting();
    expect(together.role.value, TogetherRole.host);
    expect(tv.active, isFalse);
  });

  test("a video the TV can't be given for an unexpected reason says so instead of getting ready forever", () async {
    show([youtube('broken')]);
    final starting = tv.start();
    await until(() => ytdlp.lookups.containsKey('broken'));
    // Not a failed lookup (that is planned for): a link that isn't one.
    ytdlp.lookups['broken']!.complete(YtInfo(id: 'broken', title: 'broken', uploader: '', formats: const [
      YtFormat(formatId: '18', ext: 'mp4', vcodec: 'avc1', acodec: 'mp4a', url: 'https://[broken'),
    ]));
    await starting;
    expect(tv.phase.value, TvLinkPhase.failed);
    expect(tv.debugServer, isNull, reason: 'the server is closed');
  });
}

Future<void> until(bool Function() ok) async {
  final end = DateTime.now().add(const Duration(seconds: 5));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('condition never met');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// yt-dlp whose lookups wait until the test answers them.
class _SlowYtDlp extends YtDlpService {
  final lookups = <String, Completer<YtInfo>>{};

  @override
  Future<YtInfo> info(String url) {
    final id = Uri.parse(url).queryParameters['v']!;
    return (lookups[id] = Completer<YtInfo>()).future;
  }
}
