import 'dart:async';

import 'package:flutter/foundation.dart';

import '../watch_together/room.dart';
import 'speaker_sync.dart';

/// Jora Speaker: several phones on one Wi-Fi (or one phone's hotspot) play the same song at the same moment,
/// as one loud sound system; with two phones, one can play the left side and the other the right.
///
/// It is a room of [RoomKind.speaker] (see room.dart): the host serves its song files to the guests, and its
/// `state` message is the room's *timeline* ([PlayState]: "at host time `at` the song is at `position`"). Every
/// change (play, pause, seek, another song) is a new timeline that starts a little in the future, so every
/// phone (the host too) has time to get ready and starts on the same instant; then each phone keeps its own
/// sound on the timeline ([SpeakerFollower]). On top of the room's messages: `channel` (host → one guest:
/// which side it plays) and `report` (guest → host: how far off it is and the side it really plays).

/// What a Jora Speaker phone needs of its player (an audio-only mpv player in the app, a stand-in in tests).
abstract class SpeakerPlayer {
  /// Opens [url] (a file path or a link) paused at the start; completes once it can play (its length known).
  Future<void> open(String url);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration to);

  /// Plays a little faster or slower (pitch kept) to catch up with the room.
  Future<void> setSpeed(double speed);
  Future<void> setChannel(SpeakerChannel channel);

  /// The side really playing: [SpeakerChannel.both] when the player refused the channel filter.
  SpeakerChannel get channel;

  /// Where the sound coming out of the phone is in the song now, as precisely as the player knows.
  Future<Duration> position();

  /// Zero until a song is open.
  Duration get duration;

  Future<void> stop();
}

bool _same(PlayState? a, PlayState? b) =>
    identical(a, b) ||
    (a != null &&
        b != null &&
        a.playing == b.playing &&
        a.position == b.position &&
        a.at == b.at &&
        a.rate == b.rate);

/// One phone playing along a room's timeline: opens the song, waits at the right spot for a scheduled start
/// and starts on the dot, then measures how far its sound is from the timeline a few times a second and
/// catches up with tiny speed changes ([SpeakerSync]); it jumps only when far off.
class SpeakerFollower {
  SpeakerFollower(this.player, {required this.hostNow, this._clockReady}) {
    _tick = Timer.periodic(checkEvery, (_) {
      if (!_busy && !_disposed) _checking = _check();
    });
  }

  /// How often a phone measures how far off it is.
  @visibleForTesting
  static Duration checkEvery = const Duration(milliseconds: 250);

  /// After a start or a jump, the player's first moments aren't measured (it is still filling its buffer).
  @visibleForTesting
  static Duration settle = const Duration(milliseconds: 600);

  final SpeakerPlayer player;

  /// The host's clock now (ms since epoch).
  final int Function() hostNow;
  final Future<void>? _clockReady;
  late final Timer _tick;

  /// How far this phone's sound is from the room (ms, positive: ahead); null while not playing along.
  final error = ValueNotifier<int?>(null);

  /// Why the song doesn't play here (it couldn't be opened), or null.
  final problem = ValueNotifier<String?>(null);

  /// The player's delay to start sounding after "play", and after a jump: started that much early next time.
  final startLead = LatencyLearner(), seekLead = LatencyLearner();

  final _errors = ErrorFilter();
  String? _url, _opened;
  PlayState? _timeline, _applied;
  int _appliedDelay = 0;
  int _delay = 0;
  double _speed = 1;
  bool _running = false, _busy = false, _again = false, _disposed = false;

  /// The person fine-tuned this phone: the few ms asked for are caught up, though inside the dead band.
  bool _catchUp = false;
  int _settleUntil = 0, _retryAt = 0, _rejumps = 0;
  LatencyLearner? _learning;
  Completer<void>? _wake;

  /// The step and the measurement under way (each calls the player): leaving waits for them before stopping it.
  Future<void>? _stepping, _checking;
  Future<void>? _disposing;

  /// This phone's own fine-tuning (ms): it plays that much later than the room (earlier when negative), for a
  /// phone whose speaker is slower or quicker than its player knows.
  int get delay => _delay;
  set delay(int ms) {
    if (ms == _delay) return;
    _delay = ms;
    _errors.clear();
    _catchUp = true;
    if (_timeline?.playing == false) _kick();
  }

  /// Plays [timeline] of the song at [url] (null: nothing).
  void update(String? url, PlayState? timeline) {
    if (url == _url && _same(timeline, _timeline)) return;
    _url = url;
    _timeline = timeline;
    _wakeUp();
    _kick();
  }

  Future<void> setChannel(SpeakerChannel channel) async {
    if (!_disposed) await player.setChannel(channel);
  }

  void _wakeUp() {
    final w = _wake;
    _wake = null;
    if (w != null && !w.isCompleted) w.complete();
  }

  void _kick() {
    if (_busy) {
      _again = true;
      return;
    }
    _stepping = _run();
  }

  Future<void> _run() async {
    _busy = true;
    try {
      do {
        _again = false;
        await _step();
      } while (_again && !_disposed);
    } finally {
      _busy = false;
    }
  }

  PlayState _shifted(PlayState t) => PlayState(playing: t.playing, position: t.position, at: t.at + _delay, rate: t.rate);

  Future<void> _step() async {
    final url = _url;
    if (_disposed) return;
    if (url == null) {
      if (_opened != null) await player.stop();
      _opened = null;
      _stopped();
      return;
    }
    if (url != _opened) {
      _stopped();
      _applied = null;
      try {
        if (!await _open(url)) return; // another song (or the room ended) while this one opened
        _opened = url;
        problem.value = null;
      } catch (e) {
        if (_disposed || _url != url) return;
        debugPrint('[Speaker] open failed: $e');
        problem.value = "Couldn't open the song";
        _retryAt = hostNow() + 3000;
        return;
      }
    }
    await _clockReady?.timeout(const Duration(seconds: 3), onTimeout: () {});
    // The player outlives this follower (the next room uses it): once disposed, it is left alone.
    if (_disposed || _url != url) return;
    final tl = _timeline;
    if (tl == null || (_same(tl, _applied) && _appliedDelay == _delay)) return;
    _applied = tl;
    _appliedDelay = _delay;
    final at = _shifted(tl);
    bool changed() => _disposed || _url != url || !_same(_timeline, tl);

    if (!tl.playing) {
      // Paused on the same instant everywhere, then everyone is put on the same spot for the next start.
      if (_running) await _waitUntil(at.at);
      if (changed()) return;
      _stopped();
      await player.pause();
      await _setSpeed(1);
      await player.seek(tl.position);
      return;
    }

    final lead = startLead.ms.round();
    if (at.at - hostNow() > lead + 30) {
      // A start ahead: wait at the right spot, then start so the sound comes out on the instant.
      _stopped();
      await player.pause();
      await _setSpeed(1);
      await player.seek(tl.position);
      await _waitUntil(at.at - lead);
      if (changed()) return;
      await player.play();
      _started(startLead);
    } else {
      // The others already play: jump in where they will be once this phone sounds.
      final target = at.positionAt(hostNow() + seekLead.ms.round());
      final dur = player.duration;
      if (dur > Duration.zero && target >= dur) {
        _stopped();
        await player.pause();
        return;
      }
      _running = false;
      await _setSpeed(1);
      await player.seek(target < Duration.zero ? Duration.zero : target);
      if (changed()) return;
      await player.play();
      _started(seekLead);
    }
  }

  /// Opens [url], or gives up waiting when the room moves on first: a link the host no longer serves (it went
  /// on to the next song) can keep the player waiting for many seconds. False when given up.
  Future<bool> _open(String url) async {
    final opening = player.open(url).then((_) => true);
    while (true) {
      final wake = _wake = Completer<void>();
      final done = await Future.any([opening, wake.future.then((_) => false)]);
      if (identical(_wake, wake)) _wake = null;
      if (done) return !_disposed && _url == url;
      if (_disposed || _url != url) return false;
    }
  }

  void _stopped() {
    _running = false;
    _learning = null;
    error.value = null;
  }

  void _started(LatencyLearner lead, {bool again = false}) {
    _running = true;
    _errors.clear();
    _learning = lead;
    if (!again) _rejumps = 0;
    _settleUntil = hostNow() + settle.inMilliseconds;
  }

  /// After a jump, a phone still this far off jumps once more with what it just learned about its player,
  /// rather than catching up slowly: right after joining (or a hiccup) a second jump goes unnoticed.
  static const _rejumpFrom = 40.0;

  /// Waits until host time [hostAt]: a timer to just before it, then the last few ms on the event loop (timers
  /// can be ~15 ms late on Windows). Returns early when the timeline changes.
  Future<void> _waitUntil(int hostAt) async {
    while (!_disposed) {
      final left = hostAt - hostNow();
      if (left <= 0) return;
      if (left > 25) {
        final wake = _wake = Completer<void>();
        final timer = Timer(Duration(milliseconds: left - 20), () {
          if (!wake.isCompleted) wake.complete();
        });
        await wake.future;
        timer.cancel();
        if (!identical(_wake, wake)) return; // woken: the timeline changed
        _wake = null;
      } else {
        await Future<void>.delayed(Duration.zero);
      }
    }
  }

  Future<void> _setSpeed(double s) async {
    if ((s - _speed).abs() < 0.0005) return;
    _speed = s;
    await player.setSpeed(s);
  }

  Future<void> _check() async {
    if (_busy || _disposed) return;
    if (_url != null && _url != _opened) {
      if (hostNow() >= _retryAt) _kick();
      return;
    }
    final tl = _timeline;
    if (!_running || tl == null || !tl.playing || hostNow() < _settleUntil) return;
    _busy = true;
    try {
      final before = hostNow();
      final pos = await player.position();
      final now = (before + hostNow()) ~/ 2;
      if (_disposed || !_running || !_same(_timeline, tl)) return;
      final at = _shifted(tl);
      final expected = at.positionAt(now);
      final dur = player.duration;
      // The song's last moments: the player stops at its end, the room moves on to the next song.
      if (expected < Duration.zero || (dur > Duration.zero && expected > dur - const Duration(milliseconds: 300))) {
        return;
      }
      final err = (pos - expected).inMicroseconds / 1000;
      final learning = _learning;
      _learning = null;
      learning?.learn(err);
      if (identical(learning, seekLead) && err.abs() > _rejumpFrom && _rejumps < 1) {
        _rejumps++;
        await player.seek(at.positionAt(hostNow() + seekLead.ms.round()));
        _started(seekLead, again: true);
        return;
      }
      _errors.add(err);
      final median = _errors.median!;
      error.value = median.round();
      if (_errors.allBeyond(SpeakerSync.seekAt)) {
        await _setSpeed(1);
        await player.seek(at.positionAt(hostNow() + seekLead.ms.round()));
        _started(seekLead);
        return;
      }
      final speed = SpeakerSync.speedFor(median, current: _speed, catchUp: _catchUp);
      if (speed == 1) _catchUp = false;
      await _setSpeed(speed);
    } catch (e) {
      debugPrint('[Speaker] check: $e');
    } finally {
      _busy = false;
      if (_again) _kick();
    }
  }

  /// Leaves the player stopped, once what this follower was doing with it is done: a stop racing a read of the
  /// song's place or a seek made mpv abort. Only the first call stops it.
  Future<void> dispose() => _disposing ??= _dispose();

  Future<void> _dispose() async {
    _disposed = true;
    _tick.cancel();
    _wakeUp();
    for (final busy in [_stepping, _checking]) {
      // Each returns soon once disposed; bounded anyway (the clock wait at a join can take 3 s).
      await busy?.timeout(const Duration(seconds: 2), onTimeout: () {}).catchError((Object _) {});
    }
    await player.stop();
  }
}

/// A song of the host's that the room plays: a file on the host phone.
@immutable
class SpeakerTrack {
  const SpeakerTrack({required this.title, required this.path, this.subtitle});

  final String title;
  final String path;
  final String? subtitle;
}

/// A phone in the room as the host sees it. [id] 0 is the host phone itself.
@immutable
class SpeakerMember {
  const SpeakerMember({
    required this.id,
    required this.name,
    required this.channel,
    required this.plays,
    this.errorMs,
  });

  final int id;
  final String name;

  /// The side the host gave it, and the side it really plays (both when its player refused the filter).
  final SpeakerChannel channel, plays;

  /// How far off it last said it was (ms, positive: ahead).
  final int? errorMs;

  bool get isHost => id == 0;
}

/// The host phone's side: the room's songs and timeline, who plays which side, and its own playing along.
class SpeakerHost {
  SpeakerHost(
    this.room,
    SpeakerPlayer player, {
    required List<SpeakerTrack> tracks,
    required this.hostName,
    int index = 0,
    Duration start = Duration.zero,
  })  : assert(tracks.isNotEmpty),
        queue = List.unmodifiable(tracks),
        follower = SpeakerFollower(player, hostNow: RoomClock.now) {
    _subs = [room.messages.listen(_onMessage)];
    _present.addAll(room.members.value.map((m) => m.id));
    room.members.addListener(_membersChanged);
    follower.error.addListener(_publish);
    follower.problem.addListener(_cantPlay);
    _tick = Timer.periodic(SpeakerFollower.checkEvery, (_) => _checkEnd());
    _load(index.clamp(0, queue.length - 1), start);
    _publish();
  }

  /// A new song starts this far ahead: the friends' phones open it from the host meanwhile.
  @visibleForTesting
  static Duration trackLead = const Duration(milliseconds: 1500);

  /// Play and seek happen this far ahead, so the message reaches every phone first.
  @visibleForTesting
  static Duration playLead = const Duration(milliseconds: 700);

  /// Pause happens this far ahead.
  @visibleForTesting
  static Duration pauseLead = const Duration(milliseconds: 400);

  /// A phone gone this long (longer than a friend's Wi-Fi blip, `RoomGuest.reconnectDelays`) has left: its
  /// side is given up, and the phones left on one side play both again.
  @visibleForTesting
  static Duration sideGrace = const Duration(seconds: 20);
  final _gone = <int, Timer>{};

  final RoomHost room;
  final String hostName;
  final List<SpeakerTrack> queue;
  final SpeakerFollower follower;
  late final List<StreamSubscription<Object?>> _subs;
  late final Timer _tick;

  /// The song playing (in [queue]).
  final index = ValueNotifier<int>(0);

  /// The room's timeline: what every phone plays.
  final timeline = ValueNotifier<PlayState?>(null);

  /// Every phone in the room, this one first.
  final members = ValueNotifier<List<SpeakerMember>>(const []);

  // Kept for friends who dropped out too: one back from a Wi-Fi blip gets its side again.
  final _channels = <int, SpeakerChannel>{0: SpeakerChannel.both};
  final _present = <int>{};
  final _plays = <int, SpeakerChannel>{};
  final _errors = <int, int?>{};

  SpeakerTrack get track => queue[index.value];

  /// The song's length (zero until this phone opened it).
  Duration get duration => follower.player.duration;

  /// Playing, or about to start.
  bool get playing => timeline.value?.playing ?? false;

  /// Where the room is in the song now.
  Duration get position {
    final t = timeline.value;
    if (t == null) return Duration.zero;
    final p = _positionAt(t, RoomClock.now());
    final d = duration;
    return d > Duration.zero && p > d ? d : p;
  }

  static Duration _positionAt(PlayState t, int at) => !t.playing || at <= t.at ? t.position : t.positionAt(at);

  void _load(int i, Duration from) {
    index.value = i;
    room.load(WatchMedia.file('', track.title), filePath: track.path);
    _set(PlayState(playing: true, position: from, at: RoomClock.now() + trackLead.inMilliseconds));
  }

  void _set(PlayState t) {
    timeline.value = t;
    room.sendState(t);
    follower.update(track.path, t);
  }

  void play() {
    final t = timeline.value;
    if (t == null || t.playing) return;
    final d = duration;
    final from = d > Duration.zero && t.position >= d - const Duration(milliseconds: 500) ? Duration.zero : t.position;
    _set(PlayState(playing: true, position: from, at: RoomClock.now() + playLead.inMilliseconds));
  }

  void pause() {
    final t = timeline.value;
    if (t == null || !t.playing) return;
    final at = RoomClock.now() + pauseLead.inMilliseconds;
    _set(PlayState(playing: false, position: _positionAt(t, at), at: at));
  }

  void togglePlay() => playing ? pause() : play();

  void seek(Duration to) {
    final d = duration;
    final clamped = to < Duration.zero ? Duration.zero : (d > Duration.zero && to > d ? d : to);
    _set(PlayState(
      playing: playing,
      position: clamped,
      at: RoomClock.now() + (playing ? playLead.inMilliseconds : 0),
    ));
  }

  void next() {
    if (index.value + 1 < queue.length) _load(index.value + 1, Duration.zero);
  }

  /// As in the music player: back to the start when more than 3 s in, else the song before.
  void previous() {
    if (position > const Duration(seconds: 3) || index.value == 0) {
      seek(Duration.zero);
    } else {
      _load(index.value - 1, Duration.zero);
    }
  }

  void skipTo(int i) {
    if (i >= 0 && i < queue.length) _load(i, Duration.zero);
  }

  /// At the end of a song the room goes on to the next one; after the last, it stops.
  void _checkEnd() {
    final t = timeline.value, d = duration;
    if (t == null || !t.playing || d <= Duration.zero || _positionAt(t, RoomClock.now()) < d) return;
    if (index.value + 1 < queue.length) {
      _load(index.value + 1, Duration.zero);
    } else {
      _set(PlayState(playing: false, position: d, at: RoomClock.now()));
    }
  }

  /// This phone can't open the song (deleted since the room started, or a file its player can't read): the
  /// room would wait on it forever (its length never known), so it goes on to the next one, or stops.
  void _cantPlay() {
    if (follower.problem.value == null || !playing) return;
    debugPrint('[Speaker] skipping ${track.title}: ${follower.problem.value}');
    if (index.value + 1 < queue.length) {
      _load(index.value + 1, Duration.zero);
    } else {
      _set(PlayState(playing: false, position: Duration.zero, at: RoomClock.now()));
    }
  }

  /// Gives phone [id] (0: this one) a side of the song.
  void setChannel(int id, SpeakerChannel channel) {
    _channels[id] = channel;
    if (id == 0) {
      unawaited(follower.setChannel(channel).then((_) => _publish()));
    } else {
      room.send({'t': 'channel', 'ch': channel.name}, to: id);
    }
    _publish();
  }

  /// Exactly one friend: real stereo in one tap.
  bool get canStereo => room.members.value.length == 1;

  /// This phone plays the left side, the friend's the right.
  void stereo() {
    if (!canStereo) return;
    setChannel(0, SpeakerChannel.left);
    setChannel(room.members.value.single.id, SpeakerChannel.right);
  }

  /// Everyone back to both sides.
  void allBoth() {
    for (final id in [0, ...room.members.value.map((m) => m.id)]) {
      setChannel(id, SpeakerChannel.both);
    }
  }

  void _onMessage(({int from, Map message}) m) {
    if (m.message['t'] != 'report') return;
    final err = m.message['err'];
    _errors[m.from] = err is num ? err.round() : null;
    _plays[m.from] = SpeakerChannel.parse(m.message['ch']);
    _publish();
  }

  void _membersChanged() {
    final ids = room.members.value.map((m) => m.id).toSet();
    for (final id in _present.difference(ids)) {
      _gone[id]?.cancel();
      _gone[id] = Timer(sideGrace, () => _forget(id));
    }
    final arrived = ids.difference(_present);
    _present
      ..clear()
      ..addAll(ids);
    for (final id in arrived) {
      _gone.remove(id)?.cancel();
      final c = _channels[id];
      if (c != null) {
        // Back from a blip: told its side again (the host is the truth, the phone may have missed a change).
        room.send({'t': 'channel', 'ch': c.name}, to: id);
      } else {
        // A new phone: the side nobody plays (a stereo friend that left and came back), else both.
        final missing = _missingSide(except: id);
        if (missing != null) setChannel(id, missing);
      }
    }
    _plays.removeWhere((id, _) => !ids.contains(id));
    _errors.removeWhere((id, _) => !ids.contains(id));
    _publish();
  }

  /// The side no phone in the room plays while another plays the other one (null: both are heard).
  SpeakerChannel? _missingSide({int? except}) {
    final sides = {
      for (final id in [0, ..._present])
        if (id != except) _channels[id] ?? SpeakerChannel.both,
    };
    if (sides.contains(SpeakerChannel.both)) return null;
    if (sides.contains(SpeakerChannel.left) && !sides.contains(SpeakerChannel.right)) return SpeakerChannel.right;
    if (sides.contains(SpeakerChannel.right) && !sides.contains(SpeakerChannel.left)) return SpeakerChannel.left;
    return null;
  }

  /// Phone [id] left for good: without its side, the phones left on the other one play both (no half song).
  void _forget(int id) {
    _gone.remove(id);
    if (_present.contains(id)) return;
    _channels.remove(id);
    if (_missingSide() == null) return;
    for (final other in [0, ..._present]) {
      if ((_channels[other] ?? SpeakerChannel.both) != SpeakerChannel.both) setChannel(other, SpeakerChannel.both);
    }
  }

  void _publish() {
    members.value = List.unmodifiable([
      SpeakerMember(
        id: 0,
        name: hostName,
        channel: _channels[0] ?? SpeakerChannel.both,
        plays: follower.player.channel,
        errorMs: follower.error.value,
      ),
      for (final m in room.members.value)
        SpeakerMember(
          id: m.id,
          name: m.name,
          channel: _channels[m.id] ?? SpeakerChannel.both,
          plays: _plays[m.id] ?? _channels[m.id] ?? SpeakerChannel.both,
          errorMs: _errors[m.id],
        ),
    ]);
  }

  Future<void> end() async {
    _tick.cancel();
    for (final t in _gone.values) {
      t.cancel();
    }
    _gone.clear();
    room.members.removeListener(_membersChanged);
    follower.error.removeListener(_publish);
    follower.problem.removeListener(_cantPlay);
    for (final s in _subs) {
      await s.cancel();
    }
    await follower.dispose();
    await room.stop();
  }
}

/// A friend's phone in the room: plays along the host's timeline, on the side the host gave it.
class SpeakerGuest {
  SpeakerGuest(this.room, SpeakerPlayer player)
      : follower = SpeakerFollower(player, hostNow: room.hostNow, clockReady: room.clockReady) {
    _subs = [
      room.loads.listen((_) => _follow()),
      room.states.listen((_) => _follow()),
      room.messages.listen(_onMessage),
    ];
    _report = Timer.periodic(reportEvery, (_) => _sendReport());
  }

  /// How often a friend's phone tells the host how far off it is.
  @visibleForTesting
  static Duration reportEvery = const Duration(seconds: 1);

  final RoomGuest room;
  final SpeakerFollower follower;
  late final List<StreamSubscription<Object?>> _subs;
  late final Timer _report;

  /// The side the host gave this phone.
  final channel = ValueNotifier<SpeakerChannel>(SpeakerChannel.both);

  /// The song playing (null until the host sent one).
  String? get title => room.media?.title;

  void _follow() {
    final m = room.media;
    follower.update(m == null ? null : room.fileUrl(m), room.state);
  }

  Future<void> _onMessage(Map m) async {
    if (m['t'] != 'channel') return;
    final c = SpeakerChannel.parse(m['ch']);
    channel.value = c;
    await follower.setChannel(c);
    _sendReport();
  }

  void _sendReport() => room.send({'t': 'report', 'err': follower.error.value, 'ch': follower.player.channel.name});

  Future<void> leave() async {
    _report.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    await follower.dispose();
    await room.leave();
  }
}
