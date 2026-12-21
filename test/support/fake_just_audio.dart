import 'dart:async';

import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

/// just_audio's native side for tests, behaving like ExoPlayer where the music player relies on it: the
/// playlist and its play order (shuffle order) live here too, the current song follows inserts, moves and
/// removals, and a song that ends goes on to the next in play order (repeat one: the same; repeat all: wraps).
///
/// `JustAudioPlatform.instance = FakeJustAudio()`; the last player made is [player].
class FakeJustAudio extends JustAudioPlatform {
  FakeAudioPlayer? player;

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async => player = FakeAudioPlayer(request.id);

  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest request) async => DisposePlayerResponse();

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(DisposeAllPlayersRequest request) async =>
      DisposeAllPlayersResponse();
}

class FakeAudioPlayer extends AudioPlayerPlatform {
  FakeAudioPlayer(super.id);

  static const songLength = Duration(minutes: 3);

  final _events = StreamController<PlaybackEventMessage>.broadcast();
  final _data = StreamController<PlayerDataMessage>.broadcast();

  /// The songs' links, in list order.
  final uris = <String>[];

  /// Play order: indexes into [uris].
  var order = <int>[];
  var shuffle = false;
  var loop = LoopModeMessage.off;
  int? index;
  var position = Duration.zero;
  var playing = false;
  var state = ProcessingStateMessage.idle;

  /// The song playing now, by its link.
  String? get nowPlaying => index == null || index! >= uris.length ? null : uris[index!];

  List<int> get _playOrder => shuffle ? order : [for (var i = 0; i < uris.length; i++) i];

  /// The current song plays to its end, as the phone would go on.
  void finishSong() {
    final i = index;
    if (i == null) return;
    position = Duration.zero;
    if (loop == LoopModeMessage.one) {
      _send();
      return;
    }
    final playOrder = _playOrder;
    final at = playOrder.indexOf(i);
    if (at + 1 < playOrder.length) {
      index = playOrder[at + 1];
    } else if (loop == LoopModeMessage.all) {
      index = playOrder.first;
    } else {
      state = ProcessingStateMessage.completed;
      playing = false;
    }
    _send();
  }

  /// [at] into the song.
  void playedTo(Duration at) {
    position = at;
    _send();
  }

  // Later, as from the phone's own thread: a reply sent while just_audio is handing out the last event fails.
  void _send() => scheduleMicrotask(() => _sendNow());

  void _sendNow() => _events.add(PlaybackEventMessage(
        processingState: state,
        updateTime: DateTime.now(),
        updatePosition: position,
        bufferedPosition: position,
        duration: songLength,
        icyMetadata: null,
        currentIndex: index,
        androidAudioSessionId: null,
      ));

  List<String> _links(List<AudioSourceMessage> sources) => [
        for (final s in sources)
          if (s is UriAudioSourceMessage) s.uri else if (s is ConcatenatingAudioSourceMessage) ..._links(s.children),
      ];

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  @override
  Stream<PlayerDataMessage> get playerDataMessageStream => _data.stream;

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    final list = request.audioSourceMessage;
    uris
      ..clear()
      ..addAll(_links([list]));
    order = list is ConcatenatingAudioSourceMessage ? [...list.shuffleOrder] : [0];
    index = uris.isEmpty ? null : (request.initialIndex ?? 0);
    position = request.initialPosition ?? Duration.zero;
    state = ProcessingStateMessage.ready;
    _send();
    return LoadResponse(duration: songLength);
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    playing = true;
    _send();
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    playing = false;
    _send();
    return PauseResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    position = request.position ?? Duration.zero;
    if (request.index != null) index = request.index;
    if (state == ProcessingStateMessage.completed) state = ProcessingStateMessage.ready;
    // Before the seek returns, as the phone reports it: just_audio tells a seek from a song ending by it.
    _sendNow();
    return SeekResponse();
  }

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async {
    loop = request.loopMode;
    return SetLoopModeResponse();
  }

  @override
  Future<SetShuffleModeResponse> setShuffleMode(SetShuffleModeRequest request) async {
    shuffle = request.shuffleMode == ShuffleModeMessage.all;
    return SetShuffleModeResponse();
  }

  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(SetShuffleOrderRequest request) async {
    final list = request.audioSourceMessage;
    if (list is ConcatenatingAudioSourceMessage) order = [...list.shuffleOrder];
    return SetShuffleOrderResponse();
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(ConcatenatingInsertAllRequest request) async {
    uris.insertAll(request.index, _links(request.children));
    if (index != null && request.index <= index!) index = index! + request.children.length;
    order = [...request.shuffleOrder];
    _send();
    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(ConcatenatingRemoveRangeRequest request) async {
    final start = request.startIndex, end = request.endIndex;
    uris.removeRange(start, end);
    final i = index;
    if (i != null) {
      if (i >= end) {
        index = i - (end - start);
      } else if (i >= start) {
        // The playing song went: the one after it plays (ExoPlayer), or nothing is left.
        index = uris.isEmpty ? null : (start < uris.length ? start : 0);
        position = Duration.zero;
      }
    }
    order = [...request.shuffleOrder];
    _send();
    return ConcatenatingRemoveRangeResponse();
  }

  @override
  Future<ConcatenatingMoveResponse> concatenatingMove(ConcatenatingMoveRequest request) async {
    final from = request.currentIndex, to = request.newIndex;
    uris.insert(to, uris.removeAt(from));
    final i = index;
    if (i != null) {
      if (i == from) {
        index = to;
      } else if (from < i && to >= i) {
        index = i - 1;
      } else if (from > i && to <= i) {
        index = i + 1;
      }
    }
    order = [...request.shuffleOrder];
    _send();
    return ConcatenatingMoveResponse();
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async => SetSpeedResponse();

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async => SetPitchResponse();

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async => SetVolumeResponse();

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(SetSkipSilenceRequest request) async => SetSkipSilenceResponse();

  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
          SetAndroidAudioAttributesRequest request) async =>
      SetAndroidAudioAttributesResponse();

  @override
  Future<SetAutomaticallyWaitsToMinimizeStallingResponse> setAutomaticallyWaitsToMinimizeStalling(
          SetAutomaticallyWaitsToMinimizeStallingRequest request) async =>
      SetAutomaticallyWaitsToMinimizeStallingResponse();

  @override
  Future<SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse>
      setCanUseNetworkResourcesForLiveStreamingWhilePaused(
              SetCanUseNetworkResourcesForLiveStreamingWhilePausedRequest request) async =>
          SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse();

  @override
  Future<SetPreferredPeakBitRateResponse> setPreferredPeakBitRate(SetPreferredPeakBitRateRequest request) async =>
      SetPreferredPeakBitRateResponse();

  @override
  Future<SetAllowsExternalPlaybackResponse> setAllowsExternalPlayback(
          SetAllowsExternalPlaybackRequest request) async =>
      SetAllowsExternalPlaybackResponse();

  @override
  Future<AudioEffectSetEnabledResponse> audioEffectSetEnabled(AudioEffectSetEnabledRequest request) async =>
      AudioEffectSetEnabledResponse();

  @override
  Future<DisposeResponse> dispose(DisposeRequest request) async {
    playing = false;
    state = ProcessingStateMessage.idle;
    _send();
    return DisposeResponse();
  }
}
