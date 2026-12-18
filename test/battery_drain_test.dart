import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/battery_drain.dart';
import 'package:toomu/app/core/utils/frame_stats.dart';
import 'package:toomu/app/services/video_session_service.dart';

void main() {
  final t0 = DateTime(2026, 12, 18, 21);
  BatterySample at(int sec, {int? current, int? counter, int? level = 50, bool plugged = false}) => BatterySample(
        at: t0.add(Duration(seconds: sec)),
        currentNow: current,
        chargeCounter: counter,
        level: level,
        plugged: plugged,
      );

  test('the battery drain while a video plays reads the same in mA whatever unit and sign the phone reports', () {
    // Pixel: negative µA while discharging; Samsung: positive mA; others: positive µA.
    expect(at(0, current: -412000).currentMa, 412);
    expect(at(0, current: 412).currentMa, 412);
    expect(at(0, current: -412).currentMa, 412);
    expect(at(0, current: 412000).currentMa, 412);
    // Unsupported: 0 or Long.MIN_VALUE / Integer.MIN_VALUE.
    expect(at(0, current: 0).currentMa, isNull);
    expect(at(0, current: -9223372036854775808).currentMa, isNull);
    expect(at(0, current: -2147483648).currentMa, isNull);
  });

  test('the health line shows the average current and % of the battery used per hour while playing', () {
    final d = BatteryDrain()
      // 5000 mAh battery at 50 %: 2 500 000 µAh left.
      ..add(at(0, current: -400000, counter: 2500000))
      ..add(at(30, current: -500000, counter: 2496250))
      ..add(at(60, current: -600000, counter: 2491250));
    expect(d.averageMa, 500);
    expect(d.line(), 'battery 500 mA (10.0%/h)');
    d.reset();
    expect(d.line(), isNull);
  });

  test('a phone without a current reading gets the drain from its charge counter', () {
    final d = BatteryDrain()
      ..add(at(0, counter: 2500000))
      ..add(at(30, counter: 2496000))
      ..add(at(60, counter: 2492000))
      ..add(at(600, counter: 2000000)) // after a pause: the gap isn't counted
      ..add(at(630, counter: 1996000));
    // 12 mAh over 90 s = 480 mA.
    expect(d.averageMa!.round(), 480);
    expect(d.line(), startsWith('battery 480 mA ('));
  });

  test('a video played on the charger says charging, not a drain', () {
    final d = BatteryDrain()
      ..add(at(0, current: -400000, counter: 2500000))
      ..add(at(30, current: 900000, counter: 2510000, plugged: true));
    expect(d.line(), 'battery charging');
  });

  test('the health line shows the screen rate and what Flutter drew a second during playback', () {
    var now = t0;
    final w = FrameWindow(clock: () => now)..noteRate(120);
    for (var i = 0; i < 1200; i++) {
      w.add(const Duration(microseconds: 2400));
    }
    now = now.add(const Duration(seconds: 10));
    expect(w.line(), 'screen 120 Hz, 120 frames/s drawn, raster 2.4 ms avg');
    w
      ..reset(hz: 120)
      ..noteRate(60);
    now = now.add(const Duration(seconds: 20));
    expect(w.line(), 'screen 60–120 Hz, 0.0 frames/s drawn');
  });

  test('the health line ends with the battery drain and the frame cost', () {
    expect(
      VideoSessionService.healthLine(
        after: '30 min',
        hwdec: 'mediacodec-copy',
        dropped: '0',
        decoderDropped: '0',
        memoryMb: 400,
        heat: 'normal',
        battery: 'battery 500 mA (10.0%/h)',
        frames: 'screen 120 Hz, 120 frames/s drawn, raster 2.4 ms avg',
      ),
      endsWith('phone normal; battery 500 mA (10.0%/h); screen 120 Hz, 120 frames/s drawn, raster 2.4 ms avg'),
    );
  });
}
