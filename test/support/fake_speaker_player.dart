import 'dart:async';
import 'dart:math';

import 'package:toomu/app/modules/jora_speaker/speaker_session.dart';
import 'package:toomu/app/modules/jora_speaker/speaker_sync.dart';
import 'package:toomu/app/modules/watch_together/room.dart';

/// A phone's audio player, simulated on the room clock: its sound starts [latency] ms after it is told to
/// play or jump, and its song runs [drift] times as fast as it should (a phone's audio clock is never exact).
class FakeSpeakerPlayer implements SpeakerPlayer {
  FakeSpeakerPlayer({
    this.latency = 0,
    this.drift = 1,
    this.length = const Duration(minutes: 3),
    this.refusesFilter = false,
    this.openTime,
    this.cantOpen,
  });

  /// Links this player can't open (a deleted file, say).
  final bool Function(String url)? cantOpen;

  final int latency;

  /// How long opening a link takes (20 ms when null). A newer open replaces one still going, as mpv's does.
  final Duration Function(String url)? openTime;
  int _opening = 0;
  final double drift;
  final Duration length;
  final bool refusesFilter;

  final opens = <String>[];
  final plays = <int>[];
  final pauses = <int>[];
  final seeks = <Duration>[];
  final speeds = <double>[];
  bool playing = false;
  double speed = 1;
  Duration _base = Duration.zero;
  int _since = 0;
  bool _open = false;

  /// Simulates the player stalling (the phone busy): its song stands still until [stallUntil].
  int stallUntil = 0;

  @override
  SpeakerChannel channel = SpeakerChannel.both;

  static int now() => RoomClock.now();

  Duration _pos(int t) {
    if (!playing || t <= _since) return _base;
    final from = max(_since, stallUntil);
    if (t <= from) return _base;
    final p = _base + Duration(microseconds: ((t - from) * 1000 * speed * drift).round());
    return p > length ? length : p;
  }

  void _rebase() {
    final t = now();
    if (playing && t > _since) {
      _base = _pos(t);
      _since = t;
    }
  }

  @override
  Future<void> open(String url) async {
    opens.add(url);
    final mine = ++_opening;
    await Future<void>.delayed(openTime?.call(url) ?? const Duration(milliseconds: 20));
    if (mine != _opening) throw StateError('replaced by a newer song');
    if (cantOpen?.call(url) ?? false) throw StateError("can't open $url");
    _open = true;
    playing = false;
    _base = Duration.zero;
  }

  @override
  Duration get duration => _open ? length : Duration.zero;

  @override
  Future<void> play() async {
    if (playing) return;
    plays.add(now());
    playing = true;
    _since = now() + latency;
  }

  @override
  Future<void> pause() async {
    if (!playing) return;
    pauses.add(now());
    _base = _pos(now());
    playing = false;
  }

  @override
  Future<void> seek(Duration to) async {
    seeks.add(to);
    _base = to;
    if (playing) _since = now() + latency;
  }

  @override
  Future<void> setSpeed(double s) async {
    _rebase();
    speeds.add(s);
    speed = s;
  }

  @override
  Future<void> setChannel(SpeakerChannel c) async => channel = refusesFilter ? SpeakerChannel.both : c;

  @override
  Future<Duration> position() async => _pos(now());

  /// Where the song is now, read without the follower.
  Duration get at => _pos(now());

  @override
  Future<void> stop() async {
    playing = false;
    _open = false;
  }
}
