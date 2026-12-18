import 'dart:async';
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Frame times while the app is shown, summed up for the diagnostics log: how many frames missed the screen's
/// refresh (built or drawn in more than one refresh: 8.3 ms at 120 Hz, 16.7 ms at 60 Hz) and the worst ones.
class FrameStats {
  FrameStats({this._hz = 60});

  double _hz;
  int frames = 0;
  int slow = 0;
  Duration worstBuild = Duration.zero;
  Duration worstRaster = Duration.zero;

  /// The screen's refresh rate (60 when unknown); the budget of the frames counted from now on.
  double get hz => _hz;
  set hz(double v) => _hz = v.isFinite && v >= 20 ? v : 60;

  Duration get budget => Duration(microseconds: (1e6 / _hz).round());

  void add(Duration build, Duration raster) {
    frames++;
    final limit = budget;
    if (build > limit || raster > limit) slow++;
    if (build > worstBuild) worstBuild = build;
    if (raster > worstRaster) worstRaster = raster;
  }

  void reset() {
    frames = 0;
    slow = 0;
    worstBuild = Duration.zero;
    worstRaster = Duration.zero;
  }

  /// "[Perf] 10 min shown: 70312 frames at 120 Hz, 312 slow (0.4%, over 8.3 ms), worst build 41 ms / raster
  /// 22 ms; app memory 287 MB", or null without frames (nothing moved on the screen).
  String? line(String span, {required int memoryMb}) {
    if (frames == 0) return null;
    String ms(Duration d) => (d.inMicroseconds / 1000).toStringAsFixed(d < const Duration(milliseconds: 10) ? 1 : 0);
    final share = (slow * 100 / frames).toStringAsFixed(1);
    return '[Perf] $span: $frames frames at ${_hz.round()} Hz, $slow slow ($share%, over ${ms(budget)} ms), '
        'worst build ${ms(worstBuild)} ms / raster ${ms(worstRaster)} ms; app memory $memoryMb MB';
  }

  /// "10 min" / "45 s".
  static String span(Duration d) => d >= const Duration(minutes: 1) ? '${d.inMinutes} min' : '${d.inSeconds} s';
}

/// Flutter's frames while a video plays, for its health line: how many a second were drawn, their average
/// raster time, and the screen rates seen meanwhile (a 120 Hz screen redrawing 120 times a second for a 24 fps
/// movie costs battery that YouTube's own player doesn't spend).
class FrameWindow {
  FrameWindow({DateTime Function()? clock}) : _clock = clock ?? DateTime.now {
    _since = _clock();
  }

  final DateTime Function() _clock;
  late DateTime _since;
  int frames = 0;
  Duration _raster = Duration.zero;
  final _rates = <int>{};

  void add(Duration raster) {
    frames++;
    _raster += raster;
  }

  /// The screen's rate now (also when it changes mid-interval).
  void noteRate(double hz) {
    if (hz.isFinite && hz >= 20) _rates.add(hz.round());
  }

  /// "screen 120 Hz, 61 frames/s drawn, raster 2.4 ms avg" ("screen 60–120 Hz" when it changed; "0 frames/s"
  /// while the app was hidden, as in background play), or null for an interval under a second.
  String? line() {
    final secs = _clock().difference(_since).inMilliseconds / 1000;
    if (secs < 1) return null;
    final rates = _rates.toList()..sort();
    final screen = rates.isEmpty ? '' : 'screen ${rates.first}${rates.length > 1 ? '–${rates.last}' : ''} Hz, ';
    final perSec = frames / secs;
    final raster = frames == 0 ? '' : ', raster ${(_raster.inMicroseconds / frames / 1000).toStringAsFixed(1)} ms avg';
    return '$screen${perSec.toStringAsFixed(perSec < 10 ? 1 : 0)} frames/s drawn$raster';
  }

  /// Starts a new interval at the rate the screen has now.
  void reset({double? hz}) {
    _since = _clock();
    frames = 0;
    _raster = Duration.zero;
    _rates.clear();
    if (hz != null) noteRate(hz);
  }
}

/// Writes [FrameStats] to the diagnostics log every [every] while the app is shown, and when it is hidden
/// (a short visit under [minShown] is added to the next line instead). Started once by DiagnosticsService;
/// the engine hands over frame times in batches (about once a second), so it costs a few additions per frame.
class FrameStatsLog with WidgetsBindingObserver {
  FrameStatsLog._();

  static FrameStatsLog? _running;

  @visibleForTesting
  static Duration every = const Duration(minutes: 10);
  static const minShown = Duration(minutes: 1);

  static const _channel = MethodChannel('toomu/diagnostics');

  final stats = FrameStats();
  final _shown = Stopwatch();
  Timer? _timer;

  static void start() {
    if (_running != null) return;
    final log = _running = FrameStatsLog._();
    SchedulerBinding.instance.addTimingsCallback(log._onTimings);
    if (Platform.isAndroid) _channel.setMethodCallHandler((call) => onPlatformCall(log.stats, call));
    WidgetsBinding.instance.addObserver(log);
    unawaited(log._readRate(logLine: true));
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed || state == AppLifecycleState.inactive) log._shownAgain();
  }

  /// MainActivity's calls: `displayRate` when the screen's rate changes (battery saver, heat, another mode),
  /// so the frames from then on are judged by the new refresh, not the one read when the window began.
  @visibleForTesting
  static Future<void> onPlatformCall(FrameStats stats, MethodCall call) async {
    if (call.method == 'displayRate') {
      stats.hz = (call.arguments as num?)?.toDouble() ?? 60;
      video.noteRate(stats.hz);
    }
  }

  /// The frames since the playing video's last health line (VideoSessionService resets it).
  static final video = FrameWindow();

  /// The screen's rate as last read (60 when unknown or not started).
  static double get hz => _running?.stats.hz ?? 60;

  void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      stats.add(t.buildDuration, t.rasterDuration);
      video.add(t.rasterDuration);
    }
  }

  /// The screen's rate now: on Android from the window (MainActivity asks for the fastest mode and logs
  /// "[Display] 120 Hz" once), elsewhere from Flutter's display.
  Future<void> _readRate({bool logLine = false}) async {
    double? hz;
    if (Platform.isAndroid) {
      try {
        final d = await _channel.invokeMapMethod<String, Object?>('display');
        hz = (d?['hz'] as num?)?.toDouble();
        final line = d?['line'] as String?;
        if (logLine && line != null) debugPrint(line);
      } catch (_) {}
    }
    if (hz == null) {
      // FlutterView.display throws when the embedder hasn't told Flutter about its screens.
      try {
        final views = WidgetsBinding.instance.platformDispatcher.views;
        hz = views.isEmpty ? null : views.first.display.refreshRate;
      } catch (_) {}
    }
    stats.hz = hz ?? 60;
    video.noteRate(stats.hz);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
      case AppLifecycleState.inactive:
        _shownAgain();
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        if (_shown.isRunning) _write(hidden: true);
        _timer?.cancel();
        _timer = null;
        _shown.stop();
    }
  }

  void _shownAgain() {
    if (_timer != null) return;
    _shown.start();
    unawaited(_readRate());
    _timer = Timer.periodic(every, (_) => _write());
  }

  void _write({bool hidden = false}) {
    final shown = _shown.elapsed;
    if (hidden && shown < minShown) return; // kept for the next line
    final line = stats.line('${FrameStats.span(shown)} shown${hidden ? ', now hidden' : ''}',
        memoryMb: ProcessInfo.currentRss >> 20);
    if (line != null) debugPrint(line);
    stats.reset();
    _shown.reset();
    if (!hidden) unawaited(_readRate());
  }
}
