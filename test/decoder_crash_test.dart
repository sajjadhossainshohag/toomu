import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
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

  Future<SettingsService> start(List<Map<String, Object?>> exits) async {
    Get.put(StorageService(await tempBox('crash_${n++}', dir)));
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

  test('after the phone\'s video decoder crashes mid-movie, videos decode in software from then on', () async {
    final settings = await start([honorCrash]);
    expect(settings.videoHardwareDecoding.value, isFalse);
    expect(DiagnosticsService.to.lines.last, contains('software decoding'));
  });

  test('other crashes leave hardware decoding on', () async {
    final settings = await start([
      {...honorCrash, 'trace': 'SIGSEGV in thread mpv/vo: libmpv.so mp_image_unref+20'},
      {...honorCrash, 'reason': 3, 'trace': null},
    ]);
    expect(settings.videoHardwareDecoding.value, isTrue);
  });
}
