import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../core/utils/mpv_players.dart';
import '../core/utils/startup_timing.dart';
import '../core/values/app_constants.dart';
import '../data/repositories/video_resume_repository.dart';
import 'audio_player_service.dart';
import 'browser_store.dart';
import 'crash_report_service.dart';
import 'data_saver_service.dart';
import 'diagnostics_service.dart';
import 'download_service.dart';
import 'floating_button_service.dart';
import 'media_scanner_service.dart';
import 'permission_service.dart';
import 'remote_config_service.dart';
import 'settings_service.dart';
import 'storage_service.dart';
import 'stream_proxy.dart';
import 'update_service.dart';
import 'video_session_service.dart';
import 'youtube_account_service.dart';
import 'ytdlp_service.dart';

/// Registers app-lifetime services in dependency order.
/// Feature-scoped controllers live in each module's Binding instead.
abstract class AppServices {
  static Future<void> _silenceLeftoverPlayers() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final players = MpvPlayers.instance = MpvPlayers(File('${dir.path}/mpv_players'));
      final left = players.silenceLeftovers();
      if (left > 0) debugPrint('[Player] silenced $left player(s) left from before the app was closed');
    } catch (e) {
      debugPrint('[Player] players left from before could not be silenced: $e');
    }
  }

  static Future<void> init() async {
    final storage = Get.put(StorageService(), permanent: true);
    for (final (box, key) in [
      (StorageService.logsBox, DiagnosticsService.key),
      (StorageService.positionsBox, VideoResumeRepository.storageKey),
      (StorageService.dataMeterBox, AppConstants.kDataMeter),
    ]) {
      Get.put(storage.split(GetStorage(box), key), tag: box, permanent: true);
    }
    for (final box in [StorageService.positionNowBox, StorageService.queueBox]) {
      Get.put(StorageService(GetStorage(box)), tag: box, permanent: true);
    }
    Get.put(StorageService(GetStorage(StorageService.browserBox)), tag: StorageService.browserBox, permanent: true);
    Get.put(DiagnosticsService().init(), permanent: true); // before anything logs
    if (Platform.isAndroid) await _silenceLeftoverPlayers(); // before any player is made
    Get.put(SettingsService().init(), permanent: true);
    Get.put(BrowserStore(), permanent: true); // reads lazily, on first use
    await StartupTiming.time('crash', () => Get.putAsync(() => CrashReportService().init(), permanent: true)); // error hooks, early
    await StartupTiming.time('account+proxy', () => Future.wait([
      Get.putAsync(() => YoutubeAccountService().init(), permanent: true),
      Get.putAsync(() => StreamProxy().init(), permanent: true), // 127.0.0.1, instant
      Get.putAsync(() => PermissionService().init(), permanent: true),
    ]));
    await StartupTiming.time('services', () {
      Get.put(AudioPlayerService().init(), permanent: true);
      Get.put(YtDlpService().init(), permanent: true); // unpacks in background
      Get.put(RemoteConfigService().init(), permanent: true);
      Get.put(MediaScannerService(), permanent: true);
      // The list and the folders load after the first frame (DownloadService.ready).
      Get.put(
        DownloadService(openStore: () => _openDownloads(storage)).init(after: StartupTiming.firstFrame()),
        permanent: true,
      );
      Get.put(FloatingButtonService().init(), permanent: true);
      Get.put(VideoSessionService().init(), permanent: true);
      Get.put(DataSaverService().init(), permanent: true); // after the proxy and the video session
      Get.put(UpdateService().init(), permanent: true);
    });
  }

  static Future<StorageService> _openDownloads(StorageService storage) => openDownloads(storage);

  /// The downloads list's own box: read (and its JSON decoded) only once the first frame is up.
  /// [box] stands in for the real box in tests.
  @visibleForTesting
  static Future<StorageService> openDownloads(StorageService storage, {Future<GetStorage> Function()? box}) async {
    final GetStorage target;
    if (box != null) {
      target = await box();
    } else {
      await GetStorage.init(StorageService.downloadsBox);
      target = GetStorage(StorageService.downloadsBox);
    }
    // <StorageService> spelled out: inside an async function the return's context (FutureOr<StorageService>)
    // would otherwise be inferred as the type, and StorageService.downloads would never find it.
    return Get.put<StorageService>(
      storage.split(target, AppConstants.kDownloadTasks),
      tag: StorageService.downloadsBox,
      permanent: true,
    );
  }
}
