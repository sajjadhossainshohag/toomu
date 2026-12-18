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

  /// Written with each switch to software decoding since the open-files fix (Flutter 3.44.7; the app is on
  /// 3.50): a switch stored without it came before, when Flutter's video texture leaked one file per frame and
  /// the app's exits that ended in the decoder (or with no tombstone) may well have been that leak.
  static const decoderSwitchSchema = 2;

  /// Set by [init] when it gave hardware decoding back (once per phone) after such an older switch.
  bool hardwareTriedAgain = false;

  /// Why this system build decodes on the CPU: {build, reason, details, schema, at}; null when none was written.
  Map<String, Object?>? get decoderSwitch => _storage.read<Map>(AppConstants.kDecoderSwitch)?.cast<String, Object?>();

  /// Videos decode on the CPU on this system build from now on: [reason] says why ("decoder crash", "crash
  /// while hardware video played", …) and [details] what was seen (the exit line).
  void noteDecoderCrash({required String reason, String? details}) {
    _decoderCrashedOn = DeviceProfile.systemBuild;
    _storage.write(AppConstants.kDecoderCrashedOn, _decoderCrashedOn);
    _storage.write(AppConstants.kDecoderSwitch, {
      'build': _decoderCrashedOn,
      'reason': reason,
      'details': ?details,
      'schema': decoderSwitchSchema,
      'at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  /// A switch to software decoding made before [decoderSwitchSchema] (no record of why, before the open-files
  /// fix) gets hardware decoding back, once per phone: a HONOR phone on Android 17 was moved by exits of the
  /// fd leak (one of them landing in MediaCodec_loop, one a tombstone-less SIGABRT), and software decoding
  /// drains the battery. A decoder crash after that switches the build again, for good (schema 2 is never
  /// retried, and the retry is marked done).
  void _retryOldDecoderSwitch() {
    if (_decoderCrashedOn == null || _storage.read<bool>(AppConstants.kDecoderRetried) == true) return;
    final schema = decoderSwitch?['schema'] as int? ?? 0;
    if (schema >= decoderSwitchSchema) return;
    _storage.write(AppConstants.kDecoderRetried, true);
    _decoderCrashedOn = null;
    _storage.remove(AppConstants.kDecoderCrashedOn);
    _storage.remove(AppConstants.kDecoderSwitch);
    hardwareTriedAgain = true;
    debugPrint('[Video] hardware decoding tried again: the earlier crash came before the open-files fix');
  }

  /// Settings → Diagnostics → "Zero-copy video (test)" (Android, off by default): YouTube videos are drawn by
  /// the phone's decoder straight into the video surface (mpv's `vo=mediacodec_embed`, `hwdec=mediacodec`)
  /// instead of copied out and drawn again by mpv (`mediacodec-copy`), as YouTube's own player does: less memory
  /// traffic and GPU work per frame. See [zeroCopyAllowed].
  final zeroCopyTrial = false.obs;

  void setZeroCopyTrial(bool on) {
    zeroCopyTrial.value = on;
    _storage.write(AppConstants.kZeroCopyTrial, on);
  }

  /// The system build on which a zero-copy video crashed the app (back to the copy, never to the CPU, for it).
  String? _zeroCopyCrashedOn;

  bool get zeroCopyCrashed => _zeroCopyCrashedOn != null && _zeroCopyCrashedOn == DeviceProfile.systemBuild;

  /// Zero-copy may be tried: the person turned it on, the phone's decoder never crashed the app on this system
  /// build (no switch to the CPU on record), and no zero-copy video crashed on it.
  bool get zeroCopyAllowed => zeroCopyTrial.value && hardwareDecoding && decoderSwitch == null && !zeroCopyCrashed;

  void noteZeroCopyCrash() {
    _zeroCopyCrashedOn = DeviceProfile.systemBuild;
    _storage.write(AppConstants.kZeroCopyCrashedOn, _zeroCopyCrashedOn);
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
      // The earlier switch was off: the person's own choice, kept until the next system update.
      if (_decoderCrashedOn == null) noteDecoderCrash(reason: 'the earlier hardware decoding switch was off');
      _storage.remove(AppConstants.kVideoHardwareDecoding);
    }
    _retryOldDecoderSwitch();
    zeroCopyTrial.value = _storage.read<bool>(AppConstants.kZeroCopyTrial) ?? false;
    _zeroCopyCrashedOn = _storage.read<String>(AppConstants.kZeroCopyCrashedOn);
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
