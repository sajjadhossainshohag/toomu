import 'dart:math' as math;

/// The playing video's own frame rate: for the health line ("video 1920x1080 30 fps"), and, while it plays full
/// screen, as the screen rate Android is asked for (MainActivity → DisplayRate.pick: a 30 fps video on a 120 Hz
/// phone needs a 60 Hz screen, not 120 refreshes a second).
abstract final class VideoFrameRate {
  /// mpv's `container-fps` (what the file says), else `estimated-vf-fps` (measured from the frames' times); null
  /// when neither is a usable rate (an audio file's cover picture says 1 fps or nothing).
  static double? parse(String? containerFps, [String? estimatedFps]) {
    for (final s in [containerFps, estimatedFps]) {
      final v = double.tryParse(s?.trim() ?? '');
      if (v != null && v.isFinite && v >= 5 && v <= 480) return v;
    }
    return null;
  }

  /// "30", "60", "23.98", "29.97": whole rates without decimals.
  static String label(double fps) {
    final whole = fps.roundToDouble();
    if ((fps - whole).abs() < 0.01) return whole.toInt().toString();
    return fps.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');
  }

  /// The health line's "video 1920x1080 30 fps" (what the phone decodes), or null when nothing is known.
  static String? healthPart({int? width, int? height, double? fps}) {
    final size = (width ?? 0) > 0 && (height ?? 0) > 0 ? ' ${width}x$height' : '';
    final rate = fps == null ? '' : ' ${label(fps)} fps';
    if (size.isEmpty && rate.isEmpty) return null;
    return 'video$size$rate';
  }

  /// The frame rate to ask Android's screen for now, or null for the app's usual (fastest) rate: only while a
  /// video with a known rate plays with its picture filling the screen (not on the upright watch page, whose
  /// details scroll; not in picture-in-picture, which leaves the rate to the app in front; not paused).
  static double? wanted({
    required bool android,
    required bool playing,
    required bool fullScreen,
    required bool inPip,
    required bool pictureOn,
    double? fps,
  }) {
    if (!android || !playing || !fullScreen || inPip || !pictureOn || fps == null) return null;
    return math.min(fps, 240);
  }
}
