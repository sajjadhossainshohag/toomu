import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../../services/video_session_service.dart';
import 'speaker_session.dart';
import 'speaker_sync.dart';

/// Jora Speaker's own player: an audio-only mpv (media_kit) player, apart from the music and video players.
///
/// Why mpv and not just_audio (the music player): keeping phones within a few tens of ms needs a player whose
/// position is what comes out of the speaker *now*, whose speed can move by 0.1% without changing the pitch,
/// and that can play one side of a song. mpv does all three the same way on Android and Windows: `audio-pts`
/// is the sound playing now (mpv subtracts what still waits in the audio output's buffer, which on Android
/// AudioTrack reports), `speed` with its pitch correction (scaletempo2) catches up unheard, and an `af` filter
/// picks the side ([SideFilter]). just_audio is ExoPlayer on Android and media_kit on Windows, with neither a side
/// filter nor a position that includes the output delay, and it is the app's music player with its own queue,
/// notification and audio focus, which a room must not disturb. A separate player also means the music
/// player's song and place are kept for after the room.
class MpvSpeakerPlayer implements SpeakerPlayer {
  Player? _p;
  late final SideFilter _side = SideFilter(
    (af) async => _mpv?.setProperty('af', af).catchError((Object e) => debugPrint('[Speaker] af: $e')),
  );

  // Kept for the app's life once made: media_kit destroys mpv on the UI thread, which froze the app (see
  // VideoSessionService._ensurePlayer).
  Player get _player => _p ??= _create();

  NativePlayer? get _mpv {
    final p = _player.platform;
    return p is NativePlayer ? p : null;
  }

  Player _create() {
    MediaKit.ensureInitialized();
    final p = Player(
      configuration: const PlayerConfiguration(
        title: 'Toomu Jora Speaker',
        // See VideoSessionService: media_kit's libmpv has no on-screen controller, osc=no only logs errors.
        osc: true,
        logLevel: MPVLogLevel.warn,
        bufferSize: 8 << 20,
      ),
    );
    final mpv = p.platform;
    if (mpv is NativePlayer) {
      void set(String name, String value) =>
          mpv.setProperty(name, value).catchError((Object e) => debugPrint('[Speaker] mpv option $name: $e'));
      // Android's AudioTrack output: it says how much sound still waits to come out, so the position is what
      // people hear (and it is the video player's output too).
      if (Platform.isAndroid) VideoSessionService.androidAudioOptions.forEach(set);
      set('vid', 'no'); // a song's cover picture isn't decoded
      set('audio-display', 'no');
      set('cache-on-disk', 'no');
      set('network-timeout', '15');
      set('audio-pitch-correction', 'yes');
      set('osd-level', '0');
    }
    p.stream.log.listen((l) {
      final line = l.text.trim();
      // The line the video player saw on the phone, or mpv dropping one of the side filter's parts.
      if (line.contains('Audio filter initialized failed') ||
          (line.contains('Disabling filter') && (line.contains('lavfi') || line.contains('format')))) {
        unawaited(_dropFilter(line));
      }
    });
    return p;
  }

  /// A side filter this phone's mpv can't start would leave it silent: the next way of playing that side is
  /// tried, and once none is left it plays both sides instead, and says so.
  Future<void> _dropFilter(String why) async {
    if (_side.current.isEmpty) return;
    await _side.failed();
    debugPrint(
      _side.current.isEmpty
          ? '[Speaker] channel filter failed ($why): playing both sides so the sound stays on'
          : '[Speaker] channel filter failed ($why): trying ${_side.current}',
    );
  }

  @override
  SpeakerChannel get channel => _side.channel;

  @override
  Future<void> open(String url) async {
    final p = _player;
    await p.open(Media(url), play: false);
    if (p.state.duration > Duration.zero) return;
    await p.stream.duration.firstWhere((d) => d > Duration.zero).timeout(const Duration(seconds: 15));
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration to) => _player.seek(to);

  @override
  Future<void> setSpeed(double speed) => _player.setRate(speed);

  @override
  Future<void> setChannel(SpeakerChannel channel) {
    _player; // made first, so the filter goes on this player's mpv
    return _side.set(channel);
  }

  @override
  Future<Duration> position() async {
    final mpv = _mpv;
    if (mpv != null) {
      // audio-pts: the sound coming out now (time-pos only moves once per chunk of sound written).
      for (final name in const ['audio-pts', 'time-pos']) {
        final v = double.tryParse(await mpv.getProperty(name));
        if (v != null) return Duration(microseconds: (v * 1e6).round());
      }
    }
    return _player.state.position;
  }

  @override
  Duration get duration => _p?.state.duration ?? Duration.zero;

  @override
  Future<void> stop() async {
    final p = _p;
    if (p == null) return;
    await p.stop();
    await p.setRate(1);
  }
}
