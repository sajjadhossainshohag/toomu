import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show MediaQuery, TextScaler;
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/core/utils/data_saver.dart';
import 'package:toomu/app/core/utils/device_profile.dart';
import 'package:toomu/app/core/values/app_constants.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/data/models/youtube_stream.dart';
import 'package:toomu/app/modules/settings/views/data_saver_page.dart';
import 'package:toomu/app/services/data_saver_service.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';

import 'support/temp_storage.dart';

/// The data saver on a phone: it follows the network, changes mpv's read-ahead live, sizes the stream to the
/// player's view, turns the picture off in a PiP window nobody sees, and meters what it saved.
void main() {
  late Directory dir;
  var n = 0;
  const channel = MethodChannel('toomu/data_saver');
  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  StreamQuality quality(int q, String codec, int bps, {StreamQuality? plain}) => StreamQuality(
        label: '${q}p',
        quality: q,
        videoUri: 'https://v/$q/$codec',
        width: q * 16 ~/ 9,
        height: q,
        codec: codec,
        bitrate: bps,
        plain: plain,
      );

  final h1080 = quality(1080, 'H.264', 4000000);
  final h720 = quality(720, 'H.264', 1800000);
  final h480 = quality(480, 'H.264', 900000);
  final a1080 = quality(1080, 'AV1', 2000000, plain: h1080);
  final a720 = quality(720, 'AV1', 1000000, plain: h720);
  final a480 = quality(480, 'AV1', 500000, plain: h480);

  VideoItem video(List<StreamQuality> list, StreamQuality start) =>
      VideoItem(uri: '', title: 'Clip', remoteKey: 'yt:abc', qualities: list).withQuality(start);

  late StreamController<Map<String, Object?>> network;
  late List<String> asked;
  late List<MapEntry<String, String>> mpv;
  late List<VideoItem> switched;

  Future<(DataSaverService, VideoSessionService)> start({
    String mode = 'auto',
    Map<String, Object?> decoders = const {'av1': true, 'vp9': true, 'avc': true},
    String build = 'phone/build:16',
    Map<String, Object?>? cachedDecoders,
  }) async {
    DeviceProfile.debugSystemBuild = build;
    final box = await tempBox('saver_${n++}', dir);
    await box.write(AppConstants.kDataSaverMode, mode);
    if (cachedDecoders != null) await box.write(AppConstants.kHardwareDecoders, cachedDecoders);
    Get.put(StorageService(box));
    Get.put(StorageService(await tempBox('saver_${n++}', dir)), tag: StorageService.positionsBox);
    Get.put(StorageService(await tempBox('saver_${n++}', dir)), tag: StorageService.dataMeterBox);
    Get.put(SettingsService().init());
    asked = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      asked.add(call.method);
      return switch (call.method) {
        'network' => {'metered': false, 'kind': 'wifi'},
        'hardwareDecoders' => decoders,
        _ => null,
      };
    });
    final session = Get.put(VideoSessionService())
      ..private = true
      ..debugActive = true;
    network = StreamController<Map<String, Object?>>();
    mpv = [];
    switched = [];
    final saver = DataSaverService(networkEvents: network.stream)
      ..debugMpv = ((k, v) => mpv.add(MapEntry(k, v)))
      ..debugSwitch = switched.add;
    Get.put(saver.init());
    await pumpEventQueue();
    return (saver, session);
  }

  setUp(() {
    DataSaverService.stepUpAfter = const Duration(milliseconds: 30);
    DataSaverService.stepDownAfter = const Duration(milliseconds: 60);
    DataSaverService.settleAfter = const Duration(milliseconds: 300);
  });

  tearDown(() async {
    if (Get.isRegistered<DataSaverService>()) DataSaverService.to.onClose();
    await network.close();
    DeviceProfile.debugSystemBuild = null;
    Get.reset();
  });

  Future<void> wait([int ms = 150]) => Future<void>.delayed(Duration(milliseconds: ms));

  test('Auto turns on with mobile data and off on Wi-Fi, changing read-ahead live', () async {
    final (saver, _) = await start();
    expect(saver.active.value, isFalse);
    expect(YoutubeStream.saverCodecs, isNull);

    network.add({'metered': true, 'kind': 'mobile'});
    await pumpEventQueue();
    expect(saver.active.value, isTrue);
    expect(saver.network.value, NetworkKind.mobile);
    expect(Map.fromEntries(mpv), containsPair('cache-secs', '40'));
    expect(YoutubeStream.saverCodecs, [VideoCodec.av1, VideoCodec.vp9, VideoCodec.h264]);

    mpv.clear();
    network.add({'metered': false, 'kind': 'wifi'});
    await pumpEventQueue();
    expect(saver.active.value, isFalse);
    expect(Map.fromEntries(mpv), containsPair('cache-secs', '3600000'), reason: 'normal read-ahead is back');
    expect(YoutubeStream.saverCodecs, isNull);
  });

  test('Off stays off on mobile data; Always is on on Wi-Fi', () async {
    final (saver, _) = await start(mode: 'off');
    network.add({'metered': true, 'kind': 'mobile'});
    await pumpEventQueue();
    expect(saver.active.value, isFalse);
    SettingsService.to.setDataSaverMode(DataSaverMode.always);
    network.add({'metered': false, 'kind': 'wifi'});
    await pumpEventQueue();
    expect(saver.active.value, isTrue);
  });

  test('the hardware decoders are asked once per system build', () async {
    final (saver, _) = await start(mode: 'always', decoders: {'av1': false, 'vp9': true, 'avc': true});
    expect(asked, contains('hardwareDecoders'));
    expect(YoutubeStream.saverCodecs, [VideoCodec.vp9, VideoCodec.h264]);
    expect(StorageService.to.read<Map<dynamic, dynamic>>(AppConstants.kHardwareDecoders)?['build'], 'phone/build:16');
    saver.onClose();
    Get.reset();
    await network.close();

    final (_, _) = await start(
      mode: 'always',
      cachedDecoders: {'build': 'phone/build:16', 'av1': true, 'vp9': true, 'avc': true},
    );
    expect(asked, isNot(contains('hardwareDecoders')), reason: 'cached for this build');
    expect(YoutubeStream.saverCodecs!.first, VideoCodec.av1);
  });

  test('AV1 is never picked after the phone\'s decoder crashed (software decoding on this build)', () async {
    await start(mode: 'always');
    SettingsService.to.noteDecoderCrash(reason: 'decoder crash');
    SettingsService.to.setDataSaverMode(DataSaverMode.off);
    SettingsService.to.setDataSaverMode(DataSaverMode.always);
    expect(YoutubeStream.saverCodecs, isNot(contains(VideoCodec.av1)));
  });

  test('the stream follows the player\'s size: smaller inline, full quality full screen', () async {
    final (saver, session) = await start(mode: 'always');
    session.items.add(video([a1080, a720, a480], a1080));
    saver.playerView(const Size(392.7, 220.9), 2.75); // upright watch page: 1080 × 607 pixels
    await wait();
    expect(switched.single.currentQuality, a720);

    session.items[0] = switched.single;
    switched.clear();
    saver.playerView(const Size(872.7, 392.7), 2.75); // turned: full screen
    await wait();
    expect(switched.single.currentQuality, a1080);
  });

  test('a brief size change does not switch twice', () async {
    final (saver, session) = await start(mode: 'always');
    session.items.add(video([a1080, a720, a480], a1080));
    saver.playerView(const Size(392.7, 220.9), 2.75);
    await wait(20);
    saver.playerView(const Size(872.7, 392.7), 2.75); // back before the step down
    await wait();
    expect(switched, isEmpty);
  });

  test('a quality the person picked in the player wins', () async {
    final (saver, session) = await start(mode: 'always');
    session.items.add(video([a1080, a720, a480], a1080));
    saver.manualQuality('yt:abc');
    saver.playerView(const Size(392.7, 220.9), 2.75);
    await wait();
    expect(switched, isEmpty);
  });

  test('turning the saver off steps a lowered stream back up', () async {
    final (saver, session) = await start(mode: 'always');
    session.items.add(video([a1080, a720, a480], a720));
    saver.playerView(const Size(392.7, 220.9), 2.75);
    await wait();
    expect(switched, isEmpty, reason: 'already right for the view');
    SettingsService.to.setDataSaverMode(DataSaverMode.off);
    await wait();
    expect(switched.single.currentQuality, a1080);
  });

  test('saved: the smaller codec and the smaller size, measured from what played', () async {
    final (saver, _) = await start(mode: 'always');
    final item = video([a1080, a720, a480], a720);
    saver.account(item, position: const Duration(seconds: 10), playing: true, videoShown: true);
    saver.account(item, position: const Duration(seconds: 20), playing: true, videoShown: true);
    final month = saver.meter.month(DateTime.now());
    expect(month.byReason.codec, (1800000 - 1000000) * 10 ~/ 8);
    expect(month.byReason.resolution, (4000000 - 1800000) * 10 ~/ 8);
    expect(saver.meter.videos.single.title, 'Clip');

    // A seek or a pause saves nothing.
    saver.account(item, position: const Duration(minutes: 5), playing: true, videoShown: true);
    saver.account(item, position: const Duration(minutes: 5, seconds: 5), playing: false, videoShown: true);
    expect(saver.meter.month(DateTime.now()).saved, month.saved);
  });

  test('audio only by choice or by background play is not counted as the saver\'s', () async {
    final (saver, _) = await start(mode: 'always');
    final item = video([h1080, h720], h1080);
    saver.account(item, position: const Duration(seconds: 10), playing: true, videoShown: false);
    saver.account(item, position: const Duration(seconds: 20), playing: true, videoShown: false);
    expect(saver.meter.month(DateTime.now()).saved, 0);
  });

  test('picture-in-picture with the screen off plays without the picture, and that is counted', () async {
    final (saver, session) = await start(mode: 'always');
    final sent = <bool>[];
    session
      ..items.add(video([h1080, h720], h1080))
      ..debugVideoTrack = sent.add;
    DataSaverService.hiddenInPip();
    expect(sent, [false]);
    expect(session.audioOnly.value, isFalse, reason: 'the person\'s own audio-only choice is untouched');
    final item = session.current!;
    saver.account(item, position: const Duration(seconds: 10), playing: true, videoShown: session.videoShown);
    saver.account(item, position: const Duration(seconds: 18), playing: true, videoShown: session.videoShown);
    expect(saver.meter.month(DateTime.now()).byReason.audioOnly, 4000000);

    DataSaverService.shown();
    session.setVideoEnabled(true); // the player, back in sight
    expect(sent, [false, true]);
    expect(saver.videoOffBySaver, isFalse);
  });

  test('without the saver, picture-in-picture keeps its picture with the screen off', () async {
    final (_, session) = await start(mode: 'off');
    final sent = <bool>[];
    session
      ..items.add(video([h1080], h1080))
      ..debugVideoTrack = sent.add;
    DataSaverService.hiddenInPip();
    expect(sent, isEmpty);
  });

  test('AV1 that mpv decodes on the CPU goes back to the usual codec and is not picked again', () async {
    final (saver, session) = await start(mode: 'always');
    final item = video([a1080, a720, h480], a720);
    session.items.add(item);
    saver.debugHwdecCurrent = () async => 'no';
    await saver.checkDecoder(item);
    final back = switched.single;
    expect(back.currentQuality!.codec, 'H.264');
    expect(back.currentQuality!.quality, 720);
    expect(back.qualities.map((q) => q.codec), ['H.264', 'H.264', 'H.264']);
    expect(YoutubeStream.saverCodecs, isNot(contains(VideoCodec.av1)));
    expect(StorageService.to.read<Map<dynamic, dynamic>>(AppConstants.kHardwareDecoders)?['av1'], isFalse);
  });

  test('AV1 decoded in hardware stays', () async {
    final (saver, _) = await start(mode: 'always');
    saver.debugHwdecCurrent = () async => 'mediacodec-copy';
    await saver.checkDecoder(video([a1080, a720], a720));
    expect(switched, isEmpty);
  });

  test('AV1 is not given up while its decoder is still starting (no answer yet)', () async {
    final (saver, session) = await start(mode: 'always');
    final item = video([a1080, a720, h480], a720);
    session.items.add(item);
    saver.debugHwdecCurrent = () async => '';
    await saver.checkDecoder(item);
    expect(switched, isEmpty);
    expect(YoutubeStream.saverCodecs, contains(VideoCodec.av1));
    saver.debugHwdecCurrent = () async => 'mediacodec-copy';
    await saver.checkDecoder(item);
    expect(switched, isEmpty);
    expect(YoutubeStream.saverCodecs, contains(VideoCodec.av1));
  });

  test('AV1 is not judged while the picture is off', () async {
    final (saver, session) = await start(mode: 'always');
    final item = video([a1080, a720, h480], a720);
    session
      ..items.add(item)
      ..debugVideoTrack = (_) {}
      ..setVideoEnabled(false);
    saver.debugHwdecCurrent = () async => 'no'; // nothing decodes: the video track is off
    await saver.checkDecoder(item);
    expect(switched, isEmpty);
    expect(YoutubeStream.saverCodecs, contains(VideoCodec.av1));

    session.setVideoEnabled(true);
    await saver.checkDecoder(item);
    expect(switched.single.currentQuality!.codec, 'H.264', reason: 'judged once the picture is on');
  });

  test('VP9 that mpv decodes on the CPU goes back to H.264 and is not picked again', () async {
    final (saver, session) = await start(mode: 'always', decoders: {'av1': false, 'vp9': true, 'avc': true});
    final v720 = quality(720, 'VP9', 1200000, plain: h720);
    final item = video([h1080, v720, h480], v720);
    session.items.add(item);
    saver.debugHwdecCurrent = () async => 'no';
    await saver.checkDecoder(item);
    expect(switched.single.currentQuality, h720);
    expect(YoutubeStream.saverCodecs, [VideoCodec.h264]);
  });

  test('a quality switch waits while the video loads or the person seeks', () async {
    final (saver, session) = await start(mode: 'always');
    session.items.add(video([a1080, a720, a480], a1080));
    var busy = true;
    saver.debugBusy = () => busy;
    saver.playerView(const Size(392.7, 220.9), 2.75);
    await wait(300);
    expect(switched, isEmpty, reason: 'its position is not known yet');
    busy = false;
    await wait(300);
    expect(switched.single.currentQuality, a720);
  });

  test('the picture comes back when the screen turns on with the PiP window showing', () async {
    final (saver, session) = await start(mode: 'always');
    final sent = <bool>[];
    session
      ..items.add(video([h1080, h720], h1080))
      ..debugVideoTrack = sent.add;
    DataSaverService.hiddenInPip();
    DataSaverService.shown(); // Android starts the PiP activity again; Flutter's lifecycle says nothing
    expect(sent, [false, true]);
    expect(saver.videoOffBySaver, isFalse);
  });

  test('streamed bytes are metered per network and video, and kept', () async {
    final (saver, session) = await start();
    session.items.add(video([h1080], h1080));
    network.add({'metered': true, 'kind': 'mobile'});
    await pumpEventQueue();
    saver.countStreamed('abc', 1000, 1000);
    network.add({'metered': false, 'kind': 'wifi'});
    await pumpEventQueue();
    saver.countStreamed('abc', 500, 400);
    final month = saver.meter.month(DateTime.now());
    expect(month.byKind[NetworkKind.mobile], 1000);
    expect(month.byKind[NetworkKind.wifi], 500, reason: 'what came from YouTube, passed on or not');
    expect(saver.meter.videos.single.title, 'Clip');
    saver.saveMeter();
    final stored = DataMeter.fromJson(StorageService.dataMeter.read<Map<dynamic, dynamic>>(AppConstants.kDataMeter));
    expect(stored.month(DateTime.now()).used, 1500);
  });

  test('streaming does not update the data meter for every network packet', () async {
    final (saver, session) = await start();
    session.items.add(video([h1080], h1080));
    final before = saver.meterVersion.value;
    for (var i = 0; i < 500; i++) {
      saver.countStreamed('abc', 16 << 10, 16 << 10); // a long movie's packets, as the proxy reports them
    }
    expect(saver.meterVersion.value - before, lessThanOrEqualTo(1), reason: 'the Data saver page rebuilt per packet');
    expect(saver.meter.month(DateTime.now()).used, 500 * (16 << 10), reason: 'nothing lost');
  });

  test('Wi-Fi coming and going while watching does not switch the quality back and forth', () async {
    final (saver, session) = await start();
    session.items.add(video([a1080, a720, a480], a1080));
    saver.playerView(const Size(392.7, 220.9), 2.75); // upright watch page: 720p is enough
    network.add({'metered': true, 'kind': 'mobile'});
    await wait();
    expect(switched.single.currentQuality, a720);
    session.items[0] = switched.single;
    switched.clear();
    for (var i = 0; i < 2; i++) {
      network.add({'metered': false, 'kind': 'wifi'});
      await wait();
      network.add({'metered': true, 'kind': 'mobile'});
      await wait();
    }
    expect(switched, isEmpty, reason: 'every flap of the network reopened the video');
    network.add({'metered': false, 'kind': 'wifi'});
    await wait(500);
    expect(switched.single.currentQuality, a1080, reason: 'settled on Wi-Fi: the usual quality again');
  });

  testWidgets('the Data saver page shows the mode, this month and the videos', (tester) async {
    late DataSaverService saver;
    await tester.runAsync(() async {
      (saver, _) = await start();
      network.add({'metered': true, 'kind': 'mobile'});
      await pumpEventQueue();
    });
    saver.meter
      ..addUsed(at: DateTime.now(), kind: NetworkKind.mobile, bytes: 3 << 20, videoId: 'abc', title: 'Holiday clip')
      ..addSaved(at: DateTime.now(), saved: (codec: 1 << 20, resolution: 0, audioOnly: 0), videoId: 'abc');
    await tester.pumpWidget(const GetMaterialApp(home: DataSaverPage()));
    expect(find.text('On now (Mobile data, metered)'), findsOneWidget);
    expect(find.text('Auto'), findsOneWidget);
    expect(find.text('3.0 MB'), findsWidgets);
    expect(find.text('Saved'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Holiday clip'), 200);
    expect(find.text('3.0 MB used · 1.0 MB saved'), findsOneWidget);
  });

  testWidgets("the Data saver page's title and subtitle aren't cut off with a large system font", (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(360, 640);
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await start();
      network.add({'metered': true, 'kind': 'mobile'});
      await pumpEventQueue();
    });
    for (final scale in const [1.3, 2.0]) {
      await tester.pumpWidget(GetMaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const DataSaverPage(),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'font ×$scale');
    }
  });
}
