import 'dart:async';

import 'package:flutter/foundation.dart';

import 'room.dart';

/// What watch together needs of a player (the app's video player, or a stand-in in tests).
abstract class TogetherPlayer {
  bool get playing;
  Duration get position;
  double get rate;

  /// Zero until the video has loaded (a seek before then is lost).
  Duration get duration;

  Stream<bool> get playingChanges;
  Stream<Duration> get positions;
  Stream<double> get rates;

  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration to);

  /// Plays at [rate] (1 = normal speed).
  Future<void> setRate(double rate);

  /// What plays now, as the room shares it ([WatchMedia.youtube], or a file with its [file] path); null for
  /// what can't be shared (nothing open, a browser stream).
  ({WatchMedia media, String? file})? get shareable;

  /// Fires when another video opens, and when the same one opens again in another stream (a quality switch,
  /// the data saver's, a failed stream's replacement).
  Stream<void> get mediaChanges;
}

/// Turns a player's events into what a person did: pressed play or pause, or jumped somewhere (a seek, not
/// playing on). Changes the room made itself are not counted: the play/pause or jump it [expect]ed, and
/// anything while a new video settles ([quiet]) or while the player loads (no duration yet: opening a file,
/// also the same video again at another quality, first reports a pause at 0). A tap right after the room moved
/// the player still counts.
class _Intents {
  _Intents(this.player, {required this.onPlaying, required this.onJump}) {
    _last = player.position;
    _lastAt = DateTime.now();
    _subs = [
      player.playingChanges.listen((p) {
        if (_quiet || _loading) return;
        if (_ours(_expectedPlaying) == p) {
          _expectedPlaying = null;
          return;
        }
        onPlaying(p);
      }),
      player.positions.listen((pos) {
        final now = DateTime.now();
        final jumped = SyncRules.isJump(
          before: _last,
          after: pos,
          elapsed: now.difference(_lastAt),
          playing: player.playing,
          rate: player.rate,
        );
        _last = pos;
        _lastAt = now;
        if (!jumped || _quiet || _loading) return;
        final target = _ours(_expectedPosition);
        if (target != null && (pos - target).abs() < const Duration(seconds: 2)) {
          _expectedPosition = null;
          return;
        }
        onJump(pos);
      }),
      // A stream opening (even the same video in another quality) stops the player for a moment, at 0, then
      // plays on where it was, whether or not the player reports the duration gone meanwhile: nobody's doing.
      player.mediaChanges.listen((_) => quiet(GuestSession.settle)),
    ];
  }

  final TogetherPlayer player;
  final void Function(bool playing) onPlaying;
  final void Function(Duration to) onJump;
  late final List<StreamSubscription<Object?>> _subs;
  late Duration _last;
  late DateTime _lastAt;
  DateTime _quietUntil = DateTime(0);
  (bool, DateTime)? _expectedPlaying;
  (Duration, DateTime)? _expectedPosition;

  bool get _quiet => DateTime.now().isBefore(_quietUntil);

  /// A file is opening (media_kit stopped the last one: paused, at 0): nobody's doing.
  bool get _loading => player.duration == Duration.zero;

  /// What the room set, if it was set in the last few seconds (a player can be slow to report it).
  static T? _ours<T>((T, DateTime)? e) =>
      e != null && DateTime.now().difference(e.$2) < const Duration(seconds: 3) ? e.$1 : null;

  /// The room is about to play or pause / seek: that event isn't someone's doing.
  void expect({bool? playing, Duration? position}) {
    if (playing != null) _expectedPlaying = (playing, DateTime.now());
    if (position != null) _expectedPosition = (position, DateTime.now());
  }

  /// The room is about to change the player: its events for [d] aren't someone's doing.
  void quiet(Duration d) {
    final until = DateTime.now().add(d);
    if (until.isAfter(_quietUntil)) _quietUntil = until;
  }

  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
  }
}

/// The host phone's side: tells the room what plays and where, and plays what friends ask for.
class HostSession {
  HostSession(this.room, this.player) {
    _intents = _Intents(player, onPlaying: (_) => _sendState(), onJump: (_) => _sendState());
    _subs = [
      player.mediaChanges.listen((_) => _sendMedia()),
      player.rates.listen((_) => _sendState()),
      room.commands.listen(_apply),
      // Loaded again after a held heartbeat: where it plays now, at once.
      player.positions.listen((_) {
        if (_held && player.duration != Duration.zero && !_intents._quiet) {
          _held = false;
          _sendState();
        }
      }),
    ];
    // Not while a file opens (the same video at another quality too): its "paused at 0" would stop everyone.
    _heartbeat = Timer.periodic(heartbeat, (_) {
      if (player.duration == Duration.zero || _intents._quiet) {
        _held = true;
      } else {
        _sendState();
      }
    });
    _sendMedia();
  }

  /// How often the host says where it is, so friends who drift are brought back.
  @visibleForTesting
  static Duration heartbeat = const Duration(seconds: 2);

  final RoomHost room;
  final TogetherPlayer player;
  late final _Intents _intents;
  late final List<StreamSubscription<Object?>> _subs;
  late final Timer _heartbeat;
  bool _held = false;
  WatchMedia? _media;
  PlayState? _sent;

  void _sendMedia() {
    final s = player.shareable;
    if (s == null) {
      // Something that can't be shared (a web page's stream): friends wait paused where they are. Sending on
      // would have given them this video's place in the last one.
      final last = _sent;
      if (_media != null && last != null) {
        final now = RoomClock.now();
        room.sendState(_sent = PlayState(playing: false, position: last.positionAt(now), at: now, rate: last.rate));
      }
      _media = null;
      return;
    }
    if (s.media == _media) return;
    _media = s.media;
    room.load(s.media, filePath: s.file);
    _sendState();
  }

  void _sendState() {
    if (_media == null) return;
    room.sendState(_sent = PlayState(
      playing: player.playing,
      position: player.position,
      at: RoomClock.now(),
      rate: player.rate,
    ));
  }

  Future<void> _apply(({bool? playing, Duration? position, double? rate}) c) async {
    _intents.expect(playing: c.playing, position: c.position);
    if (c.rate != null && c.rate != player.rate) await player.setRate(c.rate!);
    if (c.position != null) await player.seek(c.position!);
    if (c.playing == true) await player.play();
    if (c.playing == false) await player.pause();
    _sendState();
  }

  Future<void> end() async {
    _heartbeat.cancel();
    _intents.dispose();
    for (final s in _subs) {
      await s.cancel();
    }
    await room.stop();
  }
}

/// A friend's side: plays what the host plays, where the host is; this phone's own play, pause and seek go to
/// the host, which plays them for everyone.
class GuestSession {
  GuestSession(this.room, this.player, {required this.open}) {
    _subs = [
      room.loads.listen(_load),
      room.states.listen((_) => _follow()),
      player.rates.listen(_rateChanged),
    ];
    _check = Timer.periodic(followEvery, (_) => _follow());
  }

  /// The speed the room set on this phone, or this phone asked the room for (and when).
  (double, DateTime)? _roomRate, _askedRate;

  /// This phone's own speed pick goes to the host, which plays it for everyone.
  void _rateChanged(double rate) {
    if (_opened == null) return;
    if (_Intents._ours(_roomRate) == rate) {
      _roomRate = null;
      return;
    }
    if (room.state?.rate == rate) return;
    _askedRate = (rate, DateTime.now());
    room.request(rate: rate);
  }

  /// How often a guest checks it is still with the host.
  @visibleForTesting
  static Duration followEvery = const Duration(seconds: 2);

  /// After opening a video, its own start (loading, its first play) isn't the person's doing.
  @visibleForTesting
  static Duration settle = const Duration(seconds: 4);

  final RoomGuest room;
  final TogetherPlayer player;

  /// Opens [media] on this phone ([url]: where a file streams from the host).
  final Future<void> Function(WatchMedia media, String? url) open;

  late final List<StreamSubscription<Object?>> _subs;
  late final Timer _check;
  _Intents? _intents;
  WatchMedia? _opened;

  Future<void> _load(WatchMedia media) async {
    if (media == _opened) return;
    _opened = media;
    _intents?.quiet(settle);
    await open(media, media.isYoutube ? null : room.fileUrl(media));
    _intents ??= _Intents(player, onPlaying: _askPlaying, onJump: _askSeek);
    _intents!.quiet(settle);
    await _follow();
  }

  Future<void> _follow() async {
    final state = room.state, at = room.hostPosition;
    if (state == null || at == null || _opened == null || player.duration == Duration.zero) return;
    // The host's speed, so this phone doesn't fall behind or run ahead (not while its own pick is on its way).
    final asked = _Intents._ours(_askedRate);
    if (asked != null && asked == state.rate) _askedRate = null;
    if (asked == null && player.rate != state.rate) {
      _roomRate = (state.rate, DateTime.now());
      await player.setRate(state.rate);
    }
    final seek = SyncRules.correction(player.position, at);
    if (seek == null && player.playing == state.playing) return;
    final playing = player.playing == state.playing ? null : state.playing;
    _intents?.expect(playing: playing, position: seek);
    if (seek != null) await player.seek(seek);
    if (playing == true) await player.play();
    if (playing == false) await player.pause();
  }

  void _askPlaying(bool playing) {
    if (room.state?.playing != playing) room.request(playing: playing);
  }

  void _askSeek(Duration to) {
    final host = room.hostPosition;
    // Only a jump away from the room's time: coming back to it (after loading or a hiccup) is no request.
    if (host == null || (to - host).abs() > SyncRules.maxDrift) room.request(position: to);
  }

  Future<void> leave() async {
    _check.cancel();
    _intents?.dispose();
    for (final s in _subs) {
      await s.cancel();
    }
    await room.leave();
  }
}
