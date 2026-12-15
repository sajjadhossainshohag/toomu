/// Which side of the song a phone in a Jora Speaker room plays.
enum SpeakerChannel {
  both('Both'),
  left('Left'),
  right('Right');

  const SpeakerChannel(this.label);

  final String label;

  static SpeakerChannel parse(Object? name) => values.firstWhere((c) => c.name == name, orElse: () => both);

  /// mpv's audio filters for this channel, in the order they are tried (see [SideFilter]). Both first mix the
  /// song to stereo (`format=channels=stereo`: a mono file becomes two equal sides, a 5.1 one is folded down)
  /// and then play one side on every speaker of the phone.
  ///
  /// First choice: mpv's own `format` filter and libswresample, which every libmpv has. The phone's (media_kit's
  /// Android build) has FFmpeg's filters off except equalizer and overlay, so pan said "No such filter" and
  /// Left/Right played both sides. `out-channels` only renames the two channels, the wanted side as front centre
  /// and the other as LFE; mixing that back to stereo puts the centre on both speakers (at -3 dB) and drops the
  /// LFE (libswresample's lfe_mix_level is 0). The output stays stereo, so the audio output never reopens.
  /// Then pan (Windows' libmpv has the full FFmpeg). Every option is named, pan's `args` too: the phone's mpv
  /// refused a filter's unnamed first option ("volume=-3.95dB": "No option name near '-3.95dB'").
  List<String> get mpvFilters => switch (this) {
    both => const [],
    left => const [
      'format=channels=stereo,format=out-channels=fc-lfe,format=channels=stereo',
      'format=channels=stereo,lavfi=[pan=args=stereo|c0=c0|c1=c0]',
    ],
    right => const [
      'format=channels=stereo,format=out-channels=lfe-fc,format=channels=stereo',
      'format=channels=stereo,lavfi=[pan=args=stereo|c0=c1|c1=c1]',
    ],
  };
}

/// Puts a side's filter on mpv, trying [SpeakerChannel.mpvFilters] in order: mpv says a filter failed only in
/// its log, once the filter meets the song ([failed]), and drops it, which plays both sides. A filter that
/// failed is not tried again on this phone; once none is left the phone plays both sides (and says so through
/// [channel], which the room shows).
class SideFilter {
  SideFilter(this._apply);

  final Future<void> Function(String af) _apply;

  /// Filters this phone's mpv couldn't start.
  final Set<String> _broken = {};

  SpeakerChannel _wanted = SpeakerChannel.both;
  String _current = '';

  /// The side really played: [SpeakerChannel.both] once none of the wanted side's filters works.
  SpeakerChannel get channel => _current.isEmpty ? SpeakerChannel.both : _wanted;

  /// The filter mpv has now ('' for both sides).
  String get current => _current;

  Future<void> set(SpeakerChannel side) {
    _wanted = side;
    return _applyNext();
  }

  /// mpv's log said the side filter failed (one line per failure: "Audio filter initialized failed!" when it
  /// couldn't be made, mpv keeping the filters it had, or "Disabling filter …" when it failed on the song).
  Future<void> failed() async {
    if (_current.isEmpty) return;
    _broken.add(_current);
    await _applyNext();
  }

  Future<void> _applyNext() {
    _current = _wanted.mpvFilters.firstWhere((f) => !_broken.contains(f), orElse: () => '');
    return _apply(_current);
  }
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
