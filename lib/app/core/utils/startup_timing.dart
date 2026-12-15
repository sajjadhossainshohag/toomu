import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

/// How long start-up took, for Settings → Diagnostics: one `[Startup]` line once the first frame is on screen
/// (process start → main → first frame, and what each service's set-up cost), and one per piece of work done
/// after it (the downloads list).
abstract final class StartupTiming {
  static final _sinceMain = Stopwatch();
  static final _steps = <(String, Duration)>[];
  static bool _framed = false;

  /// Called first thing in main().
  static void mainStarted() => _sinceMain.start();

  /// Time since main() started.
  static Duration get sinceMain => _sinceMain.elapsed;

  /// [name] took [took]: in the first-frame line, or a line of its own when done after it.
  static void step(String name, Duration took) {
    if (_framed) {
      debugPrint('[Startup] $name: ${took.inMilliseconds} ms, done ${_sinceMain.elapsedMilliseconds} ms after main');
    } else {
      _steps.add((name, took));
    }
  }

  /// Runs [work], recorded as [name].
  static Future<T> time<T>(String name, FutureOr<T> Function() work) async {
    final sw = Stopwatch()..start();
    try {
      return await work();
    } finally {
      step(name, sw.elapsed);
    }
  }

  /// Logs the first-frame line once the first frame is drawn.
  static void logFirstFrame() {
    unawaited(WidgetsBinding.instance.waitUntilFirstFrameRasterized.then((_) {
      final steps = List.of(_steps);
      _steps.clear();
      _framed = true;
      final sinceMain = _sinceMain.elapsed;
      final age = processAge();
      debugPrint(firstFrameLine(sinceMain: sinceMain, beforeMain: age == null ? null : age - sinceMain, steps: steps));
    }));
  }

  /// The first frame, after the process started or (no /proc, e.g. Windows) after main.
  static Future<void> firstFrame({Duration limit = const Duration(seconds: 3)}) =>
      WidgetsBinding.instance.waitUntilFirstFrameRasterized.timeout(limit, onTimeout: () {});

  @visibleForTesting
  static String firstFrameLine({
    required Duration sinceMain,
    Duration? beforeMain,
    required List<(String, Duration)> steps,
  }) {
    final total = beforeMain == null ? null : beforeMain + sinceMain;
    final head = total == null
        ? '[Startup] first frame ${sinceMain.inMilliseconds} ms after main'
        : '[Startup] first frame ${total.inMilliseconds} ms after process start '
            '(${beforeMain!.inMilliseconds} ms before main, ${sinceMain.inMilliseconds} ms in Dart)';
    if (steps.isEmpty) return head;
    return '$head; ${[for (final (n, d) in steps) '$n ${d.inMilliseconds}'].join(', ')} ms';
  }

  /// How long ago the process started (Linux/Android /proc), or null.
  static Duration? processAge() {
    try {
      if (!Platform.isAndroid && !Platform.isLinux) return null;
      return processAgeFrom(
        File('/proc/self/stat').readAsStringSync(),
        File('/proc/uptime').readAsStringSync(),
      );
    } catch (_) {
      return null;
    }
  }

  /// From `/proc/self/stat` (start time in clock ticks since boot, field 22) and `/proc/uptime` (seconds since
  /// boot). Android's clock tick is 100 Hz.
  @visibleForTesting
  static Duration? processAgeFrom(String stat, String uptime, {int ticksPerSecond = 100}) {
    // The name (field 2) is in parentheses and may hold spaces: count fields after the last ')'.
    final close = stat.lastIndexOf(')');
    if (close < 0) return null;
    final rest = stat.substring(close + 1).trim().split(RegExp(r'\s+'));
    if (rest.length < 20) return null;
    final ticks = int.tryParse(rest[19]); // field 22 = index 19 after fields 1-2
    final up = double.tryParse(uptime.trim().split(RegExp(r'\s+')).first);
    if (ticks == null || up == null) return null;
    final ms = (up * 1000).round() - ticks * 1000 ~/ ticksPerSecond;
    return ms < 0 ? null : Duration(milliseconds: ms);
  }
}
