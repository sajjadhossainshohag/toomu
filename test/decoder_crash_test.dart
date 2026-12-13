import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/core/utils/device_profile.dart';
import 'package:toomu/app/services/diagnostics_service.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';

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
    'trace': 'SIGSEGV in thread MediaCodec_loop: libstagefright.so '
        'android::MediaCodec::handleOutputFormatChangeIfNeeded(android::sp<android::MediaCodecBuffer> const&)+72 ← '
        'libstagefright.so android::MediaCodec::handleDequeueOutputBuffer(android::sp<android::AReplyToken> const&, bool)+528',
  };

  const android16 = 'HONOR/ELI-AN00/HNELI:16/HONORELI-AN00/9.0.0.112:user/release-keys';
  const android17 = 'HONOR/ELI-AN00/HNELI:17/HONORELI-AN00/10.0.0.103:user/release-keys';

  Future<SettingsService> start(List<Map<String, Object?>> exits,
      {String build = android16, Map<String, Object> saved = const {}}) async {
    DeviceProfile.debugSystemBuild = build;
    addTearDown(() => DeviceProfile.debugSystemBuild = null);
    final box = await tempBox('crash_${n++}', dir);
    for (final e in saved.entries) {
      await box.write(e.key, e.value);
    }
    Get.put(StorageService(box));
    Get.put(StorageService(await tempBox('crash_${n++}', dir)), tag: StorageService.logsBox);
    addTearDown(Get.reset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('toomu/diagnostics'), (call) async {
      return call.method == 'exitsSince' ? exits : null;
    });
    final settings = Get.put(SettingsService().init());
    await Get.put(DiagnosticsService()).logExits();
    return settings;
  }

  test('after the phone\'s video decoder crashes mid-movie, videos decode in software on that system version', () async {
    final settings = await start([honorCrash]);
    expect(settings.hardwareDecoding, isFalse);
    expect(DiagnosticsService.to.lines.last, contains('software decoding'));
  });

  test('a system update brings hardware decoding back by itself (it may have fixed the decoder)', () async {
    await start([honorCrash]);
    Get.delete<SettingsService>();
    DeviceProfile.debugSystemBuild = android17;
    final settings = Get.put(SettingsService().init());
    expect(settings.hardwareDecoding, isTrue);
  });

  test('a phone turned to software decoding by the earlier switch keeps it until its next system update', () async {
    final settings = await start(const [], build: android17, saved: {'video_hardware_decoding': false});
    expect(settings.hardwareDecoding, isFalse);
  });

  test('other crashes leave hardware decoding on', () async {
    final settings = await start([
      {...honorCrash, 'trace': 'SIGSEGV in thread mpv/vo: libmpv.so mp_image_unref+20'},
      {...honorCrash, 'reason': 3, 'trace': null},
    ]);
    expect(settings.hardwareDecoding, isTrue);
  });
}
