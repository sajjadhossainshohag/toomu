import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';

abstract class DeviceProfile {
  static AndroidDeviceInfo? android;
  static bool lowEnd = false;

  static int get androidSdk => android?.version.sdkInt ?? 0;

  /// The phone's system build (Android's fingerprint): changes with every system update.
  static String get systemBuild => debugSystemBuild ?? android?.fingerprint ?? '';

  @visibleForTesting
  static String? debugSystemBuild;

  static bool get reduceMotion =>
      debugReduceMotion ?? PlatformDispatcher.instance.accessibilityFeatures.disableAnimations;

  @visibleForTesting
  static bool? debugReduceMotion;

  static Future<void> init() async {
    if (!Platform.isAndroid) return;
    final info = android = await DeviceInfoPlugin().androidInfo;
    lowEnd = isLowEnd(
      ramMb: info.physicalRamSize,
      lowRamFlag: info.isLowRamDevice,
      sdk: info.version.sdkInt,
    );
  }

  static bool isLowEnd({required int ramMb, required bool lowRamFlag, required int sdk}) =>
      lowRamFlag || (ramMb > 0 && ramMb <= 3072) || sdk <= 27;
}
