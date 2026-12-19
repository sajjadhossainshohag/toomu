// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/modules/video_player/controllers/video_playback_controller.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';

import 'support/temp_storage.dart';

class _FakePlayback extends VideoPlaybackController {
  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  // ignore: must_call_super
  void onClose() {}
}

void main() {
  testWidgets('the zoom and aspect picked on one video are kept for the next video', (tester) async {
    final dir = await tester.runAsync(useTempStorageDir);
    addTearDown(() => deleteTempStorageDir(dir!));
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('zoom_memory', dir!)));
      Get.put(SettingsService().init());
      Get.put(VideoSessionService());
    });
    addTearDown(Get.reset);

    final first = _FakePlayback()..viewSize = const Size(800, 450);
    first.cycleFit(); // Crop
    first.onScaleStart(ScaleStartDetails(pointerCount: 2, focalPoint: const Offset(400, 225)));
    first.onScaleUpdate(ScaleUpdateDetails(pointerCount: 2, scale: 1.5, focalPoint: const Offset(400, 225)));
    first.onScaleEnd(ScaleEndDetails(pointerCount: 0));
    expect(first.zoom.value, 1.5);

    final next = _FakePlayback();
    expect(next.fit.value, VideoFit.crop);
    expect(next.zoom.value, 1.5);

    // Another aspect starts unzoomed, and that is kept too.
    next.cycleFit();
    final third = _FakePlayback();
    expect(third.fit.value, VideoFit.stretch);
    expect(third.zoom.value, 1.0);
    await tester.pump(const Duration(seconds: 10)); // the "150%" / "Crop" flashes and the controls' auto-hide
  });
}
