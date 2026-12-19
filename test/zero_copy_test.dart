import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/core/utils/device_profile.dart';
import 'package:toomu/app/core/utils/zero_copy.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/modules/settings/views/widgets/diagnostics_sheet.dart';
import 'package:toomu/app/services/diagnostics_service.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';

import 'support/temp_storage.dart';

StreamQuality _q(String codec, {StreamQuality? plain}) => StreamQuality(
    label: '1080p', quality: 1080, videoUri: 'https://v/$codec.mp4', width: 1920, height: 1080, codec: codec, plain: plain);

VideoItem _youtube(StreamQuality q) =>
    VideoItem(uri: q.videoUri, title: 'A talk', remoteKey: 'yt:aaaaaaaaaaa', qualities: [q], audioUri: 'https://a/x');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  var n = 0;
  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  const build = 'HONOR/ELI-AN00/HNELI:17/HONORELI-AN00/10.0.0.103:user/release-keys';
  final h264 = _youtube(_q('H.264'));

  test('zero-copy is tried only on YouTube streams in standard range, never in the private folder or PiP', () {
    bool use(VideoItem item, {bool allowed = true, bool private = false, bool inPip = false, bool android = true}) =>
        ZeroCopy.use(android: android, allowed: allowed, private: private, inPip: inPip, item: item);
    expect(use(h264), isTrue);
    expect(use(h264, allowed: false), isFalse, reason: 'off unless turned on in Diagnostics');
    expect(use(h264, private: true), isFalse);
    expect(use(h264, inPip: true), isFalse);
    expect(use(h264, android: false), isFalse);
    expect(use(VideoItem.file('/storage/emulated/0/DCIM/clip.mp4')), isFalse, reason: "a phone's clip may be rotated");
    expect(use(_youtube(_q('VP9'))), isFalse, reason: 'the usual VP9 may be HDR');
    expect(use(_youtube(_q('VP9', plain: _q('H.264')))), isTrue, reason: "the data saver's VP9 is standard range");
    expect(use(_youtube(_q('AV1', plain: _q('H.264')))), isFalse, reason: 'AV1 may still be decoded on the CPU');
  });

  Future<SettingsService> settings({Map<String, Object> saved = const {}}) async {
    DeviceProfile.debugSystemBuild = build;
    addTearDown(() => DeviceProfile.debugSystemBuild = null);
    final box = await tempBox('zc_${n++}', dir);
    for (final e in saved.entries) {
      await box.write(e.key, e.value);
    }
    Get.put(StorageService(box));
    Get.put(StorageService(await tempBox('zc_${n++}', dir)), tag: StorageService.logsBox);
    Get.put(StorageService(await tempBox('zc_${n++}', dir)), tag: StorageService.positionsBox);
    addTearDown(Get.reset);
    return Get.put<SettingsService>(SettingsService().init());
  }

  test('zero-copy needs the Diagnostics switch and a build whose decoder never crashed the app', () async {
    final s = await settings();
    expect(s.zeroCopyAllowed, isFalse, reason: 'off by default');
    s.setZeroCopyTrial(true);
    expect(s.zeroCopyAllowed, isTrue);
    s.noteDecoderCrash(reason: 'decoder crash');
    expect(s.zeroCopyAllowed, isFalse);
  });

  Future<SettingsService> restart(List<Map<String, Object?>> exits, {required bool zeroCopy}) async {
    final s = await settings(saved: {'video_zero_copy_trial': true});
    StorageService.logs.write(DiagnosticsService.hardwareVideoKey, 0);
    if (zeroCopy) StorageService.logs.write(DiagnosticsService.hardwareVideoModeKey, DiagnosticsService.zeroCopyMode);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('toomu/diagnostics'),
      (call) async => call.method == 'exitsSince' ? exits : null,
    );
    await Get.put(DiagnosticsService()).logExits();
    return s;
  }

  final abort = {'time': 1000, 'reason': 2, 'status': 6, 'importance': 100, 'rssKb': 0, 'pid': 9};
  final mpvCrash = {...abort, 'reason': 5, 'status': 11, 'trace': 'SIGSEGV in thread mpv/vd: libmpv.so x+1'};
  final decoderCrash = {...abort, 'reason': 5, 'status': 11, 'trace': 'SIGSEGV in thread MediaCodec_loop: libstagefright.so'};

  test('a crash during a zero-copy video goes back to copy mode on that build, not to the CPU', () async {
    for (final exit in [abort, mpvCrash, decoderCrash]) {
      final s = await restart([exit], zeroCopy: true);
      expect(s.zeroCopyAllowed, isFalse, reason: '$exit');
      expect(s.hardwareDecoding, isTrue, reason: 'the copy ran fine before: $exit');
      expect(DiagnosticsService.to.lines.last, contains('zero-copy picture crashed: back to copy mode on this Android version'));
      expect(StorageService.logs.read<String>(DiagnosticsService.hardwareVideoModeKey), isNull);
      Get.reset();
    }
  });

  test('the same crash with the copy playing keeps the decoder rules: an abort moves to the CPU, mpv is not blamed',
      () async {
    var s = await restart([abort], zeroCopy: false);
    expect(s.hardwareDecoding, isFalse);
    expect(s.zeroCopyCrashed, isFalse);
    Get.reset();
    s = await restart([mpvCrash], zeroCopy: false);
    expect(s.hardwareDecoding, isTrue);
    expect(s.zeroCopyAllowed, isTrue);
  });

  test('the zero-copy marker is kept only while such a video plays', () async {
    await settings();
    DiagnosticsService.hardwareVideo(true, zeroCopy: true);
    expect(StorageService.logs.read<String>(DiagnosticsService.hardwareVideoModeKey), DiagnosticsService.zeroCopyMode);
    DiagnosticsService.hardwareVideo(true);
    expect(StorageService.logs.read<String>(DiagnosticsService.hardwareVideoModeKey), isNull);
    DiagnosticsService.hardwareVideo(true, zeroCopy: true);
    DiagnosticsService.hardwareVideo(false, zeroCopy: true);
    expect(StorageService.logs.read<String>(DiagnosticsService.hardwareVideoModeKey), isNull);
    expect(StorageService.logs.read<int>(DiagnosticsService.hardwareVideoKey), isNull);
  });

  testWidgets('a zero-copy video that falls back to the CPU goes back to mpv\'s own output first', (tester) async {
    await tester.runAsync(() async {
      final s = await settings(saved: {'video_zero_copy_trial': true});
      expect(s.zeroCopyAllowed, isTrue);
    });
    final outputs = <String>[];
    final session = Get.put(VideoSessionService())
      ..items.add(h264)
      ..debugActive = true
      ..debugOutput = ((vo, hwdec) => outputs.add('$vo $hwdec'));
    expect(session.zeroCopyFor(h264), isTrue);
    expect(session.zeroCopyFor(VideoItem.file('/storage/emulated/0/Movies/Long.mp4')), isFalse);
    session.inPip = true;
    expect(session.zeroCopyFor(h264), isFalse, reason: 'opened in picture-in-picture');
    session.inPip = false;

    // As openItem picks it for this video, then mpv's broken timestamps ask for the CPU.
    await tester.runAsync(() => session.debugUseOutputFor(h264));
    expect(session.zeroCopyNow, isTrue);
    expect(outputs, ['mediacodec_embed mediacodec']);
    final print = debugPrint;
    debugPrint = (m, {wrapWidth}) {};
    try {
      for (var i = 0; i < 30; i++) {
        session.mpvLog('[mpv] warn cplayer: Invalid video timestamp: ${i * 0.1} -> ${i * 0.1}');
      }
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    } finally {
      debugPrint = print;
    }
    expect(outputs.last, 'gpu no', reason: 'a zero-copy output shows no frame decoded on the CPU');
    expect(session.zeroCopyNow, isFalse);
  });

  testWidgets('a zero-copy video whose decoder starts on the CPU goes back to copy mode, still in hardware', (
    tester,
  ) async {
    // 1080p decoded on the CPU played late: mpv's direct decoder didn't start and it fell back without a word.
    await tester.runAsync(() async => settings(saved: {'video_zero_copy_trial': true}));
    final outputs = <String>[];
    final session = Get.put(VideoSessionService())
      ..items.add(h264)
      ..debugActive = true
      ..debugOutput = ((vo, hwdec) => outputs.add('$vo $hwdec'));
    await tester.runAsync(() => session.debugUseOutputFor(h264));
    expect(session.zeroCopyNow, isTrue);
    await tester.runAsync(() => session.decoderStarted('no'));
    expect(outputs.last, 'gpu mediacodec-copy');
    expect(session.zeroCopyNow, isFalse);

    outputs.clear();
    await tester.runAsync(() => session.decoderStarted('no'));
    expect(outputs, isEmpty, reason: 'copy mode on the CPU is left as it is (a codec the phone has no decoder for)');
    await tester.runAsync(() => session.debugUseOutputFor(h264));
    await tester.runAsync(() => session.decoderStarted('mediacodec'));
    expect(session.zeroCopyNow, isTrue, reason: 'a zero-copy start in hardware is kept');
  });

  test('the log says when a video is drawn zero-copy', () {
    expect(VideoSessionService.zeroCopyLabel('mediacodec', zeroCopy: true), 'mediacodec, zero-copy');
    expect(VideoSessionService.zeroCopyLabel('no', zeroCopy: true), 'no');
    expect(VideoSessionService.zeroCopyLabel('mediacodec-copy', zeroCopy: false), 'mediacodec-copy');
  });

  testWidgets('Diagnostics has the zero-copy test switch, off at first, greyed out once it crashed here',
      (tester) async {
    late SettingsService s;
    await tester.runAsync(() async => s = await settings());
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ZeroCopySwitch())));
    expect(find.text('Zero-copy video (test)'), findsOneWidget);
    expect(s.zeroCopyTrial.value, isFalse);
    await tester.tap(find.byType(ZeroCopySwitch));
    await tester.pump();
    expect(s.zeroCopyTrial.value, isTrue);
    expect(StorageService.to.read<bool>('video_zero_copy_trial'), isTrue);

    s.noteZeroCopyCrash();
    s
      ..setZeroCopyTrial(false)
      ..setZeroCopyTrial(true); // the row is built again
    await tester.pump();
    expect(find.textContaining('crashed on this Android version'), findsOneWidget);
    await tester.tap(find.byType(ZeroCopySwitch));
    await tester.pump();
    expect(s.zeroCopyTrial.value, isTrue, reason: 'blocked: the tap does nothing');
    expect(s.zeroCopyAllowed, isFalse);
  });
}
