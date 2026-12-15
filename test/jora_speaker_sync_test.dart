import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/modules/jora_speaker/speaker_sync.dart';
import 'package:toomu/app/modules/watch_together/room.dart';

/// Jora Speaker's sync rules: how a phone catches up with the room without anyone hearing it.
void main() {
  group('catching up', () {
    test('a phone a hair off the room is left alone (no constant speed changes)', () {
      expect(SpeakerSync.speedFor(8, current: 1), 1);
      expect(SpeakerSync.speedFor(-12, current: 1), 1);
    });

    test('a phone ahead plays a little slower, one behind a little faster', () {
      expect(SpeakerSync.speedFor(50, current: 1), lessThan(1));
      expect(SpeakerSync.speedFor(-50, current: 1), greaterThan(1));
      // The further off, the harder it catches up.
      expect(SpeakerSync.speedFor(-80, current: 1), greaterThan(SpeakerSync.speedFor(-30, current: 1)));
    });

    test('catching up never changes the speed by more than 3% (the song sounds the same)', () {
      expect(SpeakerSync.speedFor(390, current: 1), closeTo(0.97, 1e-9));
      expect(SpeakerSync.speedFor(-390, current: 1), closeTo(1.03, 1e-9));
    });

    test('a phone catching up keeps on until it is really close, then plays at normal speed', () {
      final catching = SpeakerSync.speedFor(-10, current: 1.01);
      expect(catching, greaterThan(1));
      expect(SpeakerSync.speedFor(-3, current: catching), 1);
    });

    test('a phone fine-tuned by a few ms is caught up, though that is inside the dead band', () {
      expect(SpeakerSync.speedFor(10, current: 1, catchUp: true), lessThan(1));
      expect(SpeakerSync.speedFor(-10, current: 1, catchUp: true), greaterThan(1));
      expect(SpeakerSync.speedFor(3, current: 1, catchUp: true), 1);
    });

    test('only a phone far off jumps; a small gap is caught up smoothly', () {
      expect(SpeakerSync.needsSeek(450), isTrue);
      expect(SpeakerSync.needsSeek(-1200), isTrue);
      expect(SpeakerSync.needsSeek(300), isFalse);
    });

    test("a player slow to start is asked to start that much earlier next time", () {
      final lead = LatencyLearner();
      lead.learn(-80); // sounded 80 ms late
      expect(lead.ms, closeTo(64, 0.01));
      lead.learn(-20);
      expect(lead.ms, closeTo(80, 0.01));
      lead.learn(5000); // a hiccup says nothing about the player
      expect(lead.ms, closeTo(80, 0.01));
      lead.learn(400);
      expect(lead.ms, 0); // never asked to start late
    });

    test('one odd reading (the phone busy for a moment) does not move the phone', () {
      final f = ErrorFilter()
        ..add(3)
        ..add(-2)
        ..add(250)
        ..add(4)
        ..add(1);
      expect(f.median, 3);
      expect(f.allBeyond(SpeakerSync.seekAt), isFalse);
      f
        ..add(900)
        ..add(950);
      expect(f.allBeyond(SpeakerSync.seekAt), isTrue);
    });
  });

  group('channels', () {
    test('left and right play one side of the song on all the phone speakers, every option named', () {
      expect(SpeakerChannel.both.mpvFilter, '');
      expect(SpeakerChannel.left.mpvFilter, 'format=channels=stereo,lavfi=[pan=args=stereo|c0=c0|c1=c0]');
      expect(SpeakerChannel.right.mpvFilter, 'format=channels=stereo,lavfi=[pan=args=stereo|c0=c1|c1=c1]');
      // pan's first option is named too: the phone's mpv found no name for an unnamed first option.
      for (final c in SpeakerChannel.values) {
        expect(c.mpvFilter, isNot(contains('pan=stereo')));
      }
      // The short forms the phone's mpv refused ("volume=-3.95dB") never come back.
      for (final c in SpeakerChannel.values) {
        expect(c.mpvFilter, isNot(matches(RegExp(r'(^|[,\[])\w+=-?\d'))));
      }
    });

    test('an unknown side from another version plays both', () {
      expect(SpeakerChannel.parse('left'), SpeakerChannel.left);
      expect(SpeakerChannel.parse('centre'), SpeakerChannel.both);
      expect(SpeakerChannel.parse(null), SpeakerChannel.both);
    });

    test('people read how far off a phone is', () {
      expect(describeSync(null), 'Getting in step…');
      expect(describeSync(-12), 'In step');
      expect(describeSync(45), '45 ms ahead');
      expect(describeSync(-130), '130 ms behind');
    });
  });

  group("the host's clock", () {
    test('the quickest recent ping sets the clock (the slow ones waited on the Wi-Fi)', () {
      final c = ClockSync();
      c.add(sent: 1000, hostTime: 5300, received: 1400); // 400 ms round trip: ~4100
      c.add(sent: 2000, hostTime: 6010, received: 2020); // 20 ms: 4000
      c.add(sent: 3000, hostTime: 7200, received: 3300);
      expect(c.offset, 4000);
      expect(c.roundTrip, 20);
    });

    test('an old quick ping is forgotten, so clocks drifting apart over a long party are followed', () {
      final c = ClockSync(window: 3);
      c.add(sent: 0, hostTime: 4000, received: 0);
      for (var i = 1; i <= 3; i++) {
        c.add(sent: i * 1000, hostTime: i * 1000 + 4050 + 5, received: i * 1000 + 10);
      }
      expect(c.offset, 4050);
    });

    test('an answer from before its question (a clock set back) is ignored', () {
      final c = ClockSync()..add(sent: 1000, hostTime: 9999, received: 900);
      expect(c.count, 0);
      expect(c.offset, 0);
    });
  });
}
