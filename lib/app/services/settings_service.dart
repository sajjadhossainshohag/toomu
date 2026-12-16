// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../core/utils/data_saver.dart';
import '../core/utils/device_profile.dart';
import '../core/values/app_constants.dart';
import 'storage_service.dart';

class SettingsService extends GetxService {
  static SettingsService get to => Get.find();

  final _storage = StorageService.to;

  final themeMode = ThemeMode.dark.obs;
  final maxConcurrentDownloads = AppConstants.defaultMaxConcurrentDownloads.obs;

  /// Video player: keep audio playing when the app is left / screen is off.
  final videoBackgroundPlay = false.obs;

  /// Video player: shrink into picture-in-picture when pressing Home.
  final videoAutoPip = true.obs;

  /// Video player: a YouTube video that ends plays the first Up next video, like YouTube's Autoplay.
  final videoAutoplayNext = true.obs;

  /// The system build (DeviceProfile.systemBuild) on which the phone's own video decoder crashed the app.
  String? _decoderCrashedOn;

  /// Video player (Android), chosen by itself: the phone's video decoder (MediaCodec), unless it crashed the app
  /// on this system version; then the CPU, as MX Player's SW decoder, until a system update (which may fix it).
  bool get hardwareDecoding => _decoderCrashedOn != DeviceProfile.systemBuild;

  void noteDecoderCrash() {
    _decoderCrashedOn = DeviceProfile.systemBuild;
    _storage.write(AppConstants.kDecoderCrashedOn, _decoderCrashedOn);
  }

  /// Smart data saver (DataSaverService): Auto (on while the network is metered), Always or Off.
  final dataSaverMode = DataSaverMode.auto.obs;

  void setDataSaverMode(DataSaverMode mode) {
    dataSaverMode.value = mode;
    _storage.write(AppConstants.kDataSaverMode, mode.name);
  }

  final captureMedia = true.obs;
  final clipboardLinks = true.obs;

  final blockRedirects = true.obs;

  /// Browser: block ads (ad hosts' requests, common ad boxes hidden).
  final blockAds = true.obs;

  /// Sites ("example.com") the user allowed ads on (a site that breaks).
  final adsAllowedSites = <String>{}.obs;

  /// Parallel connections per file (1DM-style segmented download).
  final connectionsPerDownload = AppConstants.defaultConnectionsPerDownload.obs;

  SettingsService init() {
    final savedTheme = _storage.read<String>(AppConstants.kThemeMode);
    if (savedTheme != null) themeMode.value = ThemeMode.values.byName(savedTheme);
    maxConcurrentDownloads.value =
        _storage.read<int>(AppConstants.kMaxConcurrent) ??
            AppConstants.defaultMaxConcurrentDownloads;
    connectionsPerDownload.value = _storage.read<int>(AppConstants.kConnections) ??
        AppConstants.defaultConnectionsPerDownload;
    videoBackgroundPlay.value = _storage.read<bool>(AppConstants.kVideoBackgroundPlay) ?? false;
    videoAutoPip.value = _storage.read<bool>(AppConstants.kVideoAutoPip) ?? true;
    videoAutoplayNext.value = _storage.read<bool>(AppConstants.kVideoAutoplayNext) ?? true;
    _decoderCrashedOn = _storage.read<String>(AppConstants.kDecoderCrashedOn);
    if (_storage.read<bool>(AppConstants.kVideoHardwareDecoding) == false) {
      if (_decoderCrashedOn == null) noteDecoderCrash(); // the earlier switch was off: keep it so for now
      _storage.remove(AppConstants.kVideoHardwareDecoding);
    }
    dataSaverMode.value = DataSaverMode.parse(_storage.read<String>(AppConstants.kDataSaverMode));
    captureMedia.value = _storage.read<bool>(AppConstants.kCaptureMedia) ?? true;
    clipboardLinks.value = _storage.read<bool>(AppConstants.kClipboardLinks) ?? true;
    blockRedirects.value = _storage.read<bool>(AppConstants.kBlockRedirects) ?? true;
    blockAds.value = _storage.read<bool>(AppConstants.kBlockAds) ?? true;
    adsAllowedSites.assignAll(
      (_storage.read<List<dynamic>>(AppConstants.kAdsAllowedSites) ?? const []).whereType<String>(),
    );
    return this;
  }

  void setBlockRedirects(bool v) {
    blockRedirects.value = v;
    _storage.write(AppConstants.kBlockRedirects, v);
  }

  void setBlockAds(bool v) {
    blockAds.value = v;
    _storage.write(AppConstants.kBlockAds, v);
  }

  void setAdsAllowed(String site, bool allowed) {
    allowed ? adsAllowedSites.add(site) : adsAllowedSites.remove(site);
    _storage.write(AppConstants.kAdsAllowedSites, adsAllowedSites.toList());
  }

  void setCaptureMedia(bool v) {
    captureMedia.value = v;
    _storage.write(AppConstants.kCaptureMedia, v);
  }



  void setClipboardLinks(bool v) {
    clipboardLinks.value = v;
    _storage.write(AppConstants.kClipboardLinks, v);
  }

  void setVideoBackgroundPlay(bool v) {
    videoBackgroundPlay.value = v;
    _storage.write(AppConstants.kVideoBackgroundPlay, v);
  }

  void setVideoAutoPip(bool v) {
    videoAutoPip.value = v;
    _storage.write(AppConstants.kVideoAutoPip, v);
  }

  void setVideoAutoplayNext(bool v) {
    videoAutoplayNext.value = v;
    _storage.write(AppConstants.kVideoAutoplayNext, v);
  }

  void setThemeMode(ThemeMode mode) {
    themeMode.value = mode;
    _storage.write(AppConstants.kThemeMode, mode.name);
  }

  void setConnectionsPerDownload(int value) {
    connectionsPerDownload.value = value;
    _storage.write(AppConstants.kConnections, value);
  }

  void setMaxConcurrentDownloads(int value) {
    maxConcurrentDownloads.value = value;
    _storage.write(AppConstants.kMaxConcurrent, value);
  }
}
