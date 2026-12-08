import 'dart:io';

import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/utils/device_profile.dart';

class PermissionService extends GetxService {
  static PermissionService get to => Get.find();

  Future<PermissionService> init() async => this;

  int get _sdkInt => DeviceProfile.androidSdk;

  /// Bumped each time read access to the device's videos or music is granted.
  final mediaGrants = 0.obs;

  /// Whether the device's videos or music can be read now (nothing is asked); with [all], both of them
  /// (Android 13+ asks for each separately).
  Future<bool> canReadMedia({bool all = false}) async {
    if (!Platform.isAndroid) return true;
    if (_sdkInt < 33) return Permission.storage.isGranted;
    final videos = await Permission.videos.isGranted, audio = await Permission.audio.isGranted;
    return all ? videos && audio : videos || audio;
  }

  /// Read access to the device music library.
  Future<bool> requestAudio() async {
    if (!Platform.isAndroid) return true;
    final permission = _sdkInt >= 33 ? Permission.audio : Permission.storage;
    final granted = (await permission.request()).isGranted;
    if (granted) mediaGrants.value++;
    return granted;
  }

  /// Read access to the device's videos.
  Future<bool> requestVideo() async {
    if (!Platform.isAndroid) return true;
    final permission = _sdkInt >= 33 ? Permission.videos : Permission.storage;
    final status = await permission.request();
    final granted = status.isGranted || status.isLimited; // limited: Android 14+ "Select videos"
    if (granted) mediaGrants.value++;
    return granted;
  }

  /// Write access to the public Download folder. Android 10+ (scoped
  /// storage) lets apps create files there without a runtime permission.
  Future<bool> requestStorageWrite() async {
    if (!Platform.isAndroid || _sdkInt >= 29) return true;
    return (await Permission.storage.request()).isGranted;
  }

  Future<void> requestNotifications() async {
    if (Platform.isAndroid && _sdkInt >= 33) {
      await Permission.notification.request();
    }
  }
}
