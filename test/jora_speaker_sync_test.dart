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
    test('Left/Right still works when the phone\'s mpv has no pan filter', () async {
      // media_kit's Android libmpv (libmpv-android-video-build v1.1.7) builds FFmpeg with --disable-filters
      // and only equalizer and overlay turned back on: no pan, no volume.
      for (final side in [SpeakerChannel.left, SpeakerChannel.right]) {
        final mpv = _FakeMpv(ffmpegFilters: const {'equalizer', 'overlay'});
        final filter = SideFilter(mpv.apply);
        await filter.set(side);
        while (mpv.failures > 0) {
          mpv.failures--;
          await filter.failed();
        }
        expect(filter.channel, side, reason: '${side.name} fell back to both sides');
        final heard = mpv.speakers();
        final from = side == SpeakerChannel.left ? 0 : 1;
        for (final speaker in heard) {
          expect(speaker[1 - from], 0, reason: '${side.name}: the other side is heard (${mpv.af})');
          expect(speaker[from], greaterThan(0.5), reason: '${side.name}: its side is too quiet (${mpv.af})');
        }
      }
    });

    test('a side whose every filter fails plays both and says so', () async {
      final mpv = _FakeMpv(ffmpegFilters: const {}, failAll: true);
      final filter = SideFilter(mpv.apply);
      await filter.set(SpeakerChannel.left);
      while (mpv.failures > 0) {
        mpv.failures--;
        await filter.failed();
      }
      expect(filter.channel, SpeakerChannel.both);
      expect(mpv.af, '');
      // The other side fails the same way; asking for the left again tries nothing that already failed.
      await filter.set(SpeakerChannel.right);
      while (mpv.failures > 0) {
        mpv.failures--;
        await filter.failed();
      }
      expect(filter.channel, SpeakerChannel.both);
      await filter.set(SpeakerChannel.left);
      expect(mpv.failures, 0);
      expect(filter.channel, SpeakerChannel.both);
    });

    test('the side filters name every option (the phone\'s mpv refused unnamed ones)', () {
      expect(SpeakerChannel.both.mpvFilters, isEmpty);
      for (final c in SpeakerChannel.values) {
        for (final f in c.mpvFilters) {
          expect(f, isNot(contains('pan=stereo')));
          // The short forms the phone's mpv refused ("volume=-3.95dB") never come back.
          expect(f, isNot(matches(RegExp(r'(^|[,\[])\w+=-?\d'))));
        }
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

/// mpv as far as Jora Speaker's side filters go: its own `format` filter (`channels=` converts the way
/// libswresample mixes, `out-channels=` relabels) and `lavfi=[…]` with only the FFmpeg filters of the build.
/// A filter it can't make is refused ([failures], as mpv's log says) and the old one kept.
class _FakeMpv {
  _FakeMpv({required this.ffmpegFilters, this.failAll = false});

  final Set<String> ffmpegFilters;
  final bool failAll;
  String af = '';
  int failures = 0;

  Future<void> apply(String filter) async {
    if (filter.isEmpty || (!failAll && _run(filter) != null)) {
      af = filter;
    } else {
      failures++;
    }
  }

  /// What each speaker of the phone plays, as (left, right) parts of the song.
  List<List<double>> speakers() {
    final out = _convert(_run(af)!, const ['fl', 'fr']);
    return [for (final c in out) c.$2];
  }

  /// The song's channels after [chain] (label, (left, right) parts), or null when mpv can't make it.
  List<(String, List<double>)>? _run(String chain) {
    var ch = <(String, List<double>)>[
      ('fl', [1, 0]),
      ('fr', [0, 1]),
    ];
    if (chain.isEmpty) return ch;
    for (final f in chain.split(RegExp(r',(?![^\[]*\])'))) {
      if (f.startsWith('lavfi=[')) {
        final graph = f.substring(7, f.length - 1);
        final name = graph.split('=').first;
        if (!ffmpegFilters.contains(name)) return null;
        if (name != 'pan') return null; // not needed here
        final m = RegExp(r'c0=c(\d)\|c1=c(\d)').firstMatch(graph)!;
        ch = [('fl', ch[int.parse(m[1]!)].$2), ('fr', ch[int.parse(m[2]!)].$2)];
      } else if (f.startsWith('format=')) {
        for (final opt in f.substring(7).split(':')) {
          final [key, value] = opt.split('=');
          final layout = switch (value) {
            'stereo' => ['fl', 'fr'],
            'mono' => ['fc'],
            _ => value.split('-'),
          };
          if (key == 'channels') {
            ch = _convert(ch, layout);
          } else if (key == 'out-channels') {
            if (layout.length != ch.length) return null;
            ch = [for (var i = 0; i < ch.length; i++) (layout[i], ch[i].$2)];
          } else {
            return null;
          }
        }
      } else {
        return null;
      }
    }
    return ch;
  }

  /// libswresample's mixing (rematrix.c) for front left/right, centre and LFE: a centre missing from the output
  /// goes into both sides at -3 dB, the sides into a lone centre at -3 dB each, and LFE is dropped
  /// (lfe_mix_level 0).
  static List<(String, List<double>)> _convert(List<(String, List<double>)> ch, List<String> to) {
    List<double> of(String l) => ch.firstWhere((c) => c.$1 == l, orElse: () => (l, const [0.0, 0.0])).$2;
    List<double> mix(List<(List<double>, double)> parts) => [
      for (var i = 0; i < 2; i++) parts.fold(0.0, (s, p) => s + p.$1[i] * p.$2),
    ];
    final has = {for (final c in ch) c.$1};
    final out = <(String, List<double>)>[];
    for (final l in to) {
      if (has.contains(l)) {
        out.add((l, of(l)));
      } else if ((l == 'fl' || l == 'fr') && has.contains('fc')) {
        out.add((l, mix([(of('fc'), 0.7071)])));
      } else if (l == 'fc') {
        out.add((l, mix([(of('fl'), 0.7071), (of('fr'), 0.7071)])));
      } else {
        out.add((l, const [0.0, 0.0]));
      }
    }
    return out;
  }
}
