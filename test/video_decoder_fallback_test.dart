import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/services/diagnostics_service.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';

import 'support/temp_storage.dart';

void main() {
  late Directory dir;
  var n = 0;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  Future<(VideoSessionService, List<String>)> session(WidgetTester tester) async {
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('decoder_${n++}', dir)));
      Get.put(StorageService(await tempBox('decoder_${n++}', dir)), tag: StorageService.positionsBox);
      Get.put(SettingsService().init());
    });
    addTearDown(Get.reset);
    final hwdec = <String>[];
    final s = Get.put(VideoSessionService())
      ..items.add(VideoItem.file('/storage/emulated/0/Movies/Long.mp4'))
      ..debugActive = true
      ..debugHwdec = hwdec.add;
    return (s, hwdec);
  }

  // The test framework requires debugPrint restored before the test body ends.
  List<String> logged(void Function() body) {
    final lines = <String>[];
    final print = debugPrint;
    debugPrint = (message, {wrapWidth}) => lines.add(message ?? '');
    try {
      body();
    } finally {
      debugPrint = print;
    }
    return lines;
  }

  void warnings(VideoSessionService s, int count) {
    for (var i = 0; i < count; i++) {
      final pts = 7648.523 + i * 0.16;
      s.mpvLog('[mpv] warn cplayer: Invalid video timestamp: $pts -> $pts');
    }
  }

  testWidgets('a long video that lags with repeated frame timestamps switches to software decoding', (tester) async {
    final (s, hwdec) = await session(tester);
    logged(() => warnings(s, 60));
    expect(hwdec, ['no'], reason: 'the hardware decoder keeps sending broken frames: video lags while audio plays');
  });

  testWidgets('repeated frame timestamp warnings do not push everything else out of the log', (tester) async {
    final (s, _) = await session(tester);
    final lines = logged(() => warnings(s, 300));
    expect(lines.where((l) => l.contains('Invalid video timestamp')).length, lessThanOrEqualTo(3));
  });

  testWidgets('a video whose audio filter fails to start gets its sound back', (tester) async {
    final (s, _) = await session(tester);
    final set = <String>[];
    s.debugSet = (name, value) => set.add('$name=$value');
    logged(() => s.mpvLog('[mpv] error cplayer: Audio filter initialized failed!'));
    expect(set, ['af=', 'aid=auto'], reason: 'mpv turns the audio track off when its filter fails: clearing the filter '
        'alone left the video silent, the track has to be picked again');
  });

  testWidgets('one timestamp warning after a seek keeps hardware decoding', (tester) async {
    final (s, hwdec) = await session(tester);
    logged(() => warnings(s, 1));
    expect(hwdec, isEmpty);
  });

  test('long playback leaves a health line: where it is, the decoder, dropped frames, memory and heat', () {
    expect(
      VideoSessionService.healthLine(
        after: '40 min',
        hwdec: 'mediacodec-copy',
        dropped: '3',
        decoderDropped: '0',
        memoryMb: 512,
        heat: 'warm (light)',
      ),
      '[Video] after 40 min: hardware decoding (mediacodec-copy); frames dropped 3 (late to the screen), '
      '0 (decoder too slow); app memory 512 MB; phone warm (light)',
    );
    expect(
      VideoSessionService.healthLine(after: '20 s', hwdec: 'no', dropped: '0', decoderDropped: '12', memoryMb: 300, heat: 'normal'),
      contains('software decoding (CPU)'),
    );
    final parts = DiagnosticsService.memoryLine(const {
      'summary.java-heap': '41984',
      'summary.native-heap': '184320',
      'summary.graphics': '98304',
      'summary.code': '71680',
      'summary.stack': '1024',
      'summary.private-other': '30720',
      'summary.system': '20480',
      'summary.total-pss': '448512',
    });
    expect(parts, 'java 41, native 180, graphics 96, code 70, other 51 MB');
    expect(
      VideoSessionService.healthLine(
          after: '10 min', hwdec: 'no', dropped: '0', decoderDropped: '0', memoryMb: 460, memory: parts, heat: 'normal'),
      contains('app memory 460 MB (java 41, native 180, graphics 96, code 70, other 51 MB); phone normal'),
    );
    expect(DiagnosticsService.memoryLine(null), isNull);
  });

  test('the health line shows the open files, so a movie running out of them shows in Diagnostics', () {
    expect(
      VideoSessionService.healthLine(
        after: '20 min',
        hwdec: 'no',
        dropped: '0',
        decoderDropped: '0',
        memoryMb: 400,
        heat: 'normal',
        files: 'open files 28800/32768 (sync_file 28400, dmabuf 150, socket 60)',
      ),
      endsWith('phone normal; open files 28800/32768 (sync_file 28400, dmabuf 150, socket 60)'),
    );
  });

  test('Android decodes in hardware without drawing straight into the video surface', () {
    // mpv's direct path (hwdec=mediacodec) starts before Toomu's surface exists ("Both surface and native_window
    // are NULL", "Failed to flush codec") and was running when long videos crashed after 20-50 minutes.
    expect(VideoSessionService.androidHwdec, 'mediacodec-copy');
  });
}

