import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/core/utils/device_profile.dart';
import 'package:toomu/app/services/diagnostics_service.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';

import 'support/temp_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  var n = 0;
  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  // The exit Android reported after a 3 GB movie stopped at 85 min (HONOR ELI-AN00, Android 16).
  final honorCrash = {
    'time': DateTime(2026, 12, 12, 0, 21, 12).millisecondsSinceEpoch,
    'reason': 5,
    'status': 11,
    'description': 'crash',
    'importance': 100,
    'rssKb': 568 * 1024,
    'trace':
        'SIGSEGV in thread MediaCodec_loop: libstagefright.so '
        'android::MediaCodec::handleOutputFormatChangeIfNeeded(android::sp<android::MediaCodecBuffer> const&)+72 ← '
        'libstagefright.so android::MediaCodec::handleDequeueOutputBuffer(android::sp<android::AReplyToken> const&, bool)+528',
  };

  final abortWhilePlayingEarly = [
    {'time': 1000, 'reason': 2, 'status': 6, 'description': null, 'importance': 100, 'rssKb': 0, 'pid': 9},
  ];

  const android16 = 'HONOR/ELI-AN00/HNELI:16/HONORELI-AN00/9.0.0.112:user/release-keys';
  const android17 = 'HONOR/ELI-AN00/HNELI:17/HONORELI-AN00/10.0.0.103:user/release-keys';

  Future<SettingsService> start(
    List<Map<String, Object?>> exits, {
    String build = android16,
    Map<String, Object> saved = const {},
    Map<String, Object> logs = const {},
  }) async {
    DeviceProfile.debugSystemBuild = build;
    addTearDown(() => DeviceProfile.debugSystemBuild = null);
    final box = await tempBox('crash_${n++}', dir);
    for (final e in saved.entries) {
      await box.write(e.key, e.value);
    }
    Get.put(StorageService(box));
    final logBox = await tempBox('crash_${n++}', dir);
    for (final e in logs.entries) {
      await logBox.write(e.key, e.value);
    }
    Get.put(StorageService(logBox), tag: StorageService.logsBox);
    addTearDown(Get.reset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('toomu/diagnostics'),
      (call) async {
        return call.method == 'exitsSince' ? exits : null;
      },
    );
    final settings = Get.put(SettingsService().init());
    await Get.put(DiagnosticsService()).logExits();
    return settings;
  }

  test(
    'after the phone\'s video decoder crashes mid-movie, videos decode in software on that system version',
    () async {
      final settings = await start([honorCrash]);
      expect(settings.hardwareDecoding, isFalse);
      expect(DiagnosticsService.to.lines.last, contains('software decoding'));
    },
  );

  test('a system update brings hardware decoding back by itself (it may have fixed the decoder)', () async {
    await start([honorCrash]);
    Get.delete<SettingsService>(force: true);
    DeviceProfile.debugSystemBuild = android17;
    final settings = Get.put(SettingsService().init());
    expect(settings.hardwareDecoding, isTrue);
  });

  test('a phone turned to software decoding by the earlier switch keeps it until its next system update', () async {
    final settings = await start(const [], build: android17, saved: {'video_hardware_decoding': false});
    expect(settings.hardwareDecoding, isFalse);
  });

  test('a phone moved to software decoding by the old open-files leak gets hardware decoding back once', () async {
    // Switched before the open-files fix: only the build was stored, no reason.
    final settings = await start(const [], build: android17, saved: {'video_decoder_crashed_on': android17});
    expect(settings.hardwareDecoding, isTrue);
    expect(settings.hardwareTriedAgain, isTrue);
    Get.delete<SettingsService>(force: true);
    final again = Get.put(SettingsService().init());
    expect(again.hardwareDecoding, isTrue);
    expect(again.hardwareTriedAgain, isFalse, reason: 'tried once');
  });

  test('a decoder crash after hardware decoding was given back switches that build for good', () async {
    final settings = await start([honorCrash], build: android17, saved: {'video_decoder_crashed_on': android17});
    expect(settings.hardwareTriedAgain, isTrue);
    expect(settings.hardwareDecoding, isFalse);
    expect(settings.decoderSwitch?['reason'], 'decoder crash');
    expect(settings.decoderSwitch?['details'], contains('MediaCodec'));
    Get.delete<SettingsService>(force: true);
    final again = Get.put(SettingsService().init());
    expect(again.hardwareDecoding, isFalse);
    expect(again.hardwareTriedAgain, isFalse);
  });

  test('a switch to software decoding made since the open-files fix is not undone on the next start', () async {
    await start(abortWhilePlayingEarly, build: android17, logs: {DiagnosticsService.hardwareVideoKey: 0});
    final settings = SettingsService.to;
    expect(settings.hardwareDecoding, isFalse);
    expect(settings.decoderSwitch?['reason'], 'crash while hardware video played');
    Get.delete<SettingsService>(force: true);
    expect(Get.put(SettingsService().init()).hardwareDecoding, isFalse);
  });

  test('other crashes leave hardware decoding on', () async {
    final settings = await start([
      {...honorCrash, 'trace': 'SIGSEGV in thread mpv/vo: libmpv.so mp_image_unref+20'},
      {...honorCrash, 'reason': 3, 'trace': null},
    ]);
    expect(settings.hardwareDecoding, isTrue);
  });

  // The first exit of the same movie on Android 17: two records of one run, neither with a readable tombstone.
  final crashedAt = DateTime(2026, 12, 15, 23, 29, 16);
  final abortWhilePlaying = [
    {
      'time': crashedAt.millisecondsSinceEpoch + 40,
      'reason': 2,
      'status': 6,
      'description': null,
      'importance': 100,
      'rssKb': 896 * 1024,
      'pid': 4242,
    },
    {
      'time': crashedAt.millisecondsSinceEpoch,
      'reason': 5,
      'status': 0,
      'description': 'crash',
      'importance': 400,
      'rssKb': 150 * 1024,
      'pid': 4242,
    },
  ];
  // Hardware-decoded video was playing since 23:04 when the run ended.
  final playingSince = {DiagnosticsService.hardwareVideoKey: DateTime(2026, 12, 15, 23, 4).millisecondsSinceEpoch};

  test('a crash with no tombstone while a hardware-decoded movie plays turns hardware decoding off', () async {
    final settings = await start(abortWhilePlaying, build: android17, logs: playingSince);
    expect(settings.hardwareDecoding, isFalse);
    expect(DiagnosticsService.to.lines.last, contains('software decoding'));
  });

  test('the same crash with no video playing leaves hardware decoding on', () async {
    final settings = await start(abortWhilePlaying, build: android17);
    expect(settings.hardwareDecoding, isTrue);
  });

  test('a crash whose tombstone points at the player or Flutter is not blamed on the decoder', () async {
    for (final trace in [
      'SIGABRT in thread mpv/demux: libc.so abort+164 ← libmpv.so ta_dbg_check_header+60 — abort: ta.c:136: canary',
      'SIGSEGV in thread 1.raster: libflutter.so +0x3a1f20',
    ]) {
      final settings = await start(
        [
          {...abortWhilePlaying.last, 'status': 6, 'trace': trace},
        ],
        build: android17,
        logs: playingSince,
      );
      expect(settings.hardwareDecoding, isTrue, reason: trace);
      Get.reset();
    }
  });

  test('the app swiped away or killed for memory while a movie plays is no decoder crash', () async {
    final settings = await start(
      [
        {...abortWhilePlaying.first, 'status': 9},
        {...abortWhilePlaying.last, 'reason': 3, 'pid': 77},
      ],
      build: android17,
      logs: playingSince,
    );
    expect(settings.hardwareDecoding, isTrue);
  });

  test('a movie that played in an earlier run does not blame a later crash', () async {
    final settings = await start(
      abortWhilePlaying,
      build: android17,
      logs: {DiagnosticsService.hardwareVideoKey: crashedAt.add(const Duration(minutes: 5)).millisecondsSinceEpoch},
    );
    expect(settings.hardwareDecoding, isTrue);
  });

  test('the marker of the last run is cleared once read', () async {
    await start(const [], build: android17, logs: playingSince);
    expect(StorageService.logs.read<int>(DiagnosticsService.hardwareVideoKey), isNull);
  });

  test('one run that ended with two exit records is logged as one line', () async {
    await start(abortWhilePlaying, build: android17);
    final exits = DiagnosticsService.to.lines.where((l) => l.contains('[Exit]')).toList();
    expect(exits, hasLength(1));
    expect(exits.single, contains('native crash (signal 6, SIGABRT), in front, 896 MB — crash'));
  });

  test('hardware video marker is kept only while such a video plays', () async {
    await start(const [], build: android17);
    DiagnosticsService.hardwareVideo(true);
    final since = StorageService.logs.read<int>(DiagnosticsService.hardwareVideoKey);
    expect(since, isNotNull);
    DiagnosticsService.hardwareVideo(true);
    expect(StorageService.logs.read<int>(DiagnosticsService.hardwareVideoKey), since);
    DiagnosticsService.hardwareVideo(false);
    expect(StorageService.logs.read<int>(DiagnosticsService.hardwareVideoKey), isNull);
  });

  test('only a playing video with its picture on keeps the hardware decoder marked as at work', () {
    bool on({bool hardware = true, bool playing = true, bool pictureOn = true}) =>
        VideoSessionService.hardwareVideoPlaying(
          android: true,
          hardware: hardware,
          active: true,
          playing: playing,
          pictureOn: pictureOn,
        );
    expect(on(), isTrue);
    expect(on(playing: false), isFalse); // paused
    expect(on(pictureOn: false), isFalse); // audio only, background play
    expect(on(hardware: false), isFalse); // software decoding
  });
}
