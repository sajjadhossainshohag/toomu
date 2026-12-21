import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:toomu/app/core/utils/data_saver.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';

import 'support/temp_storage.dart';

/// Settings as people use them: every choice is still there after the app is closed and opened again.
void main() {
  late Directory dir;
  late GetStorage box;
  var n = 0;

  setUp(() async {
    dir = await useTempStorageDir();
    Get.testMode = true;
    box = await tempBox('settings_${n++}', dir);
    Get.put(StorageService(box));
  });
  tearDown(() async {
    await flushBox(box);
    Get.reset();
    await deleteTempStorageDir(dir);
  });

  /// The app opened again: a new SettingsService reads what was saved.
  SettingsService reopen() => SettingsService().init();

  test('a fresh install has the recommended choices', () {
    final s = reopen();
    expect(s.themeMode.value, ThemeMode.dark);
    expect(s.videoBackgroundPlay.value, isFalse);
    expect(s.videoAutoPip.value, isTrue);
    expect(s.videoAutoplayNext.value, isTrue);
    expect(s.captureMedia.value, isTrue);
    expect(s.blockAds.value, isTrue);
    expect(s.blockRedirects.value, isTrue);
    expect(s.clipboardLinks.value, isTrue);
    expect(s.dataSaverMode.value, DataSaverMode.auto);
  });

  test('every choice is still there after the app is opened again', () {
    reopen()
      ..setThemeMode(ThemeMode.system)
      ..setMaxConcurrentDownloads(4)
      ..setConnectionsPerDownload(12)
      ..setVideoBackgroundPlay(true)
      ..setVideoAutoPip(false)
      ..setVideoAutoplayNext(false)
      ..setCaptureMedia(false)
      ..setClipboardLinks(false)
      ..setBlockRedirects(false)
      ..setBlockAds(false)
      ..setAdsAllowed('example.com', true)
      ..setDataSaverMode(DataSaverMode.always);
    final s = reopen();
    expect(s.themeMode.value, ThemeMode.system);
    expect(s.maxConcurrentDownloads.value, 4);
    expect(s.connectionsPerDownload.value, 12);
    expect(s.videoBackgroundPlay.value, isTrue);
    expect(s.videoAutoPip.value, isFalse);
    expect(s.videoAutoplayNext.value, isFalse);
    expect(s.captureMedia.value, isFalse);
    expect(s.clipboardLinks.value, isFalse);
    expect(s.blockRedirects.value, isFalse);
    expect(s.blockAds.value, isFalse);
    expect(s.adsAllowedSites, {'example.com'});
    expect(s.dataSaverMode.value, DataSaverMode.always);
  });

  test('a site allowed ads and then blocked again stays blocked', () {
    reopen()
      ..setAdsAllowed('news.example', true)
      ..setAdsAllowed('news.example', false);
    expect(reopen().adsAllowedSites, isEmpty);
  });
}
