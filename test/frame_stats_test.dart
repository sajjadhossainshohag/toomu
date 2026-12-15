import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/frame_stats.dart';

void main() {
  rateChangeTests();
  Duration ms(num v) => Duration(microseconds: (v * 1000).round());

  test('at 120 Hz a 10 ms frame is slow; at 60 Hz it is not', () {
    final fast = FrameStats(hz: 120)
      ..add(ms(4), ms(5))
      ..add(ms(10), ms(3))
      ..add(ms(2), ms(12));
    expect(fast.frames, 3);
    expect(fast.slow, 2);

    final normal = FrameStats()
      ..add(ms(10), ms(3))
      ..add(ms(2), ms(12));
    expect(normal.slow, 0);
    normal.add(ms(20), ms(1));
    expect(normal.slow, 1);
  });

  test('the diagnostics line has the counts, the worst frame and the memory', () {
    final s = FrameStats(hz: 120)
      ..add(ms(4), ms(5))
      ..add(ms(41.2), ms(3))
      ..add(ms(2), ms(22.4))
      ..add(ms(3), ms(4));
    expect(
      s.line('10 min shown', memoryMb: 287),
      '[Perf] 10 min shown: 4 frames at 120 Hz, 2 slow (50.0%, over 8.3 ms), '
      'worst build 41 ms / raster 22 ms; app memory 287 MB',
    );
  });

  test('nothing drawn, no line; a reset starts the next window', () {
    final s = FrameStats(hz: 90);
    expect(s.line('10 min shown', memoryMb: 100), isNull);
    s
      ..add(ms(30), ms(30))
      ..reset();
    expect(s.frames, 0);
    expect(s.slow, 0);
    expect(s.worstBuild, Duration.zero);
    expect(s.line('1 min shown', memoryMb: 100), isNull);
  });

  test('an unknown refresh rate counts against 60 Hz', () {
    final s = FrameStats()..hz = 0;
    expect(s.hz, 60);
    s.hz = double.nan;
    expect(s.budget, const Duration(microseconds: 16667));
    s.hz = 144;
    expect(s.budget, const Duration(microseconds: 6944));
  });

  test('spans read as minutes, or seconds under a minute', () {
    expect(FrameStats.span(const Duration(minutes: 10, seconds: 20)), '10 min');
    expect(FrameStats.span(const Duration(seconds: 45)), '45 s');
  });
}

void rateChangeTests() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('frames after the screen drops to 60 Hz mid-window are judged by 60 Hz, not 120', () async {
    final stats = FrameStats(hz: 120);
    // MainActivity sends the new rate when the display changes (battery saver, heat, another mode).
    await FrameStatsLog.onPlatformCall(stats, const MethodCall('displayRate', 60.0));
    stats.add(const Duration(milliseconds: 12), const Duration(milliseconds: 3));
    expect(stats.hz, 60);
    expect(stats.slow, 0, reason: 'a 12 ms frame is on time at 60 Hz');
  });
}
