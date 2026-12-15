/// Which side of the song a phone in a Jora Speaker room plays.
enum SpeakerChannel {
  both('Both'),
  left('Left'),
  right('Right');

  const SpeakerChannel(this.label);

  final String label;

  static SpeakerChannel parse(Object? name) => values.firstWhere((c) => c.name == name, orElse: () => both);

  /// mpv's audio filter for this channel: the song is first mixed to stereo (`format=channels=stereo`: a mono
  /// file becomes two equal sides, a 5.1 one is folded down), then one side is played on every speaker of the
  /// phone. Every option is named, pan's `args` too: the phone's mpv refused a filter's unnamed first option
  /// ("volume=-3.95dB": "No option name near '-3.95dB'") and played nothing.
  String get mpvFilter => switch (this) {
        both => '',
        left => 'format=channels=stereo,lavfi=[pan=args=stereo|c0=c0|c1=c0]',
        right => 'format=channels=stereo,lavfi=[pan=args=stereo|c0=c1|c1=c1]',
      };
}

/// The rules that keep the phones of a Jora Speaker room within a few tens of milliseconds of each other.
///
/// Every phone (the host too) plays to the room's timeline: "at host time `at` the song is at `position`".
/// A phone measures how far its own sound is from where the timeline says it should be (its *error*: positive
/// when ahead) and closes the gap by playing a little faster or slower ([speedFor]), which nobody hears; only
/// when far off (a hiccup, joining late) it jumps ([needsSeek]).
abstract class SpeakerSync {
  /// Further off than this, a phone jumps instead of catching up slowly.
  static const seekAt = 400.0;

  /// A phone playing at normal speed starts catching up once this far off (ms)...
  static const nudgeFrom = 15.0;

  /// ...and goes back to normal speed once this close.
  static const nudgeUntil = 4.0;

  /// The most a phone speeds up or slows down (3%: with mpv's pitch correction the song sounds the same).
  static const maxNudge = 0.03;

  /// How hard a phone catches up: 100 ms off plays 3% faster or slower, so a gap shrinks by about a third every
  /// second and 50 ms is gone in a few seconds.
  static const gainPerMs = 0.0003;

  /// The speed for a phone [errorMs] off the room (positive: ahead), playing at [current] now. Inside the
  /// dead band it plays at normal speed; a phone already catching up keeps on until it is really close
  /// (no flapping between speeds around the threshold). [catchUp]: the person just fine-tuned the phone by a
  /// few ms, which is inside the dead band but asked for, so it is caught up like a phone already catching up.
  static double speedFor(double errorMs, {required double current, bool catchUp = false}) {
    final off = errorMs.abs();
    if (off <= nudgeUntil) return 1;
    if (current == 1 && !catchUp && off < nudgeFrom) return 1;
    final nudge = (-errorMs * gainPerMs).clamp(-maxNudge, maxNudge);
    // In steps of 0.1%: a new speed is sent to the player only when it changes by that much.
    return ((1 + nudge) * 1000).round() / 1000;
  }

  /// Whether a phone [errorMs] off should jump rather than catch up.
  static bool needsSeek(double errorMs) => errorMs.abs() > seekAt;
}

/// How long a phone's player takes to really start sounding after being told to (to play, or to play from
/// somewhere else), learned from what happened the last times: the next start is asked for that much earlier.
class LatencyLearner {
  LatencyLearner({this.ms = 0, this.max = 1000});

  /// The lead (ms) to start early by.
  double ms;
  final double max;

  /// After a start, the phone was [errorMs] off (negative: late). Most of it is taken into the next lead.
  void learn(double errorMs) {
    if (errorMs.abs() > SpeakerSync.seekAt) return; // a hiccup (the phone busy), not the player's own delay
    ms = (ms - errorMs * 0.8).clamp(0, max).toDouble();
  }
}

/// The last few error measurements: their median ignores one bad reading (the phone busy for a moment).
class ErrorFilter {
  ErrorFilter({this.size = 5});

  final int size;
  final _values = <double>[];

  void add(double v) {
    _values.add(v);
    if (_values.length > size) _values.removeAt(0);
  }

  void clear() => _values.clear();

  int get length => _values.length;

  double? get median {
    if (_values.isEmpty) return null;
    final s = [..._values]..sort();
    final m = s.length ~/ 2;
    return s.length.isOdd ? s[m] : (s[m - 1] + s[m]) / 2;
  }

  /// Whether the last [n] readings were all off by more than [limit] (a real gap, not one odd reading).
  bool allBeyond(double limit, {int n = 2}) =>
      _values.length >= n && _values.skip(_values.length - n).every((v) => v.abs() > limit);
}

/// Formats a sync error for people: "in step" when it's inaudible, else the milliseconds.
String describeSync(int? errorMs) {
  if (errorMs == null) return 'Getting in step…';
  final off = errorMs.abs();
  if (off <= 20) return 'In step';
  return '$off ms ${errorMs > 0 ? 'ahead' : 'behind'}';
}
