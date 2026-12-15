import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
// media_kit_video's screen lock counts who needs the screen on (its videos, and this room): turning it off
// directly would let the screen lock under a playing video, or a paused video would let it lock mid-room.
// ignore: implementation_imports
import 'package:media_kit_video/src/utils/wakelock.dart';

import '../modules/jora_speaker/mpv_speaker_player.dart';
import '../modules/jora_speaker/speaker_session.dart';
import '../modules/jora_speaker/speaker_sync.dart';
import '../modules/watch_together/room.dart';
import '../widgets/app_snackbar.dart';
import 'audio_player_service.dart';
import 'video_session_service.dart';
import 'watch_together_service.dart';

enum SpeakerRole { none, host, guest }

/// Jora Speaker (see speaker_session.dart): hosting a room with the songs of the music player's queue, or
/// playing along in a friend's room. The app's own music and video are paused meanwhile; starting them again
/// pauses the room (host) or leaves it (friend), so two songs never play at once.
class JoraSpeakerService extends GetxService {
  static JoraSpeakerService get to =>
      Get.isRegistered<JoraSpeakerService>() ? Get.find() : Get.put(JoraSpeakerService(), permanent: true);

  final role = SpeakerRole.none.obs;

  /// Host: this phone's addresses on the network (a friend can type one when searching finds nothing).
  final addresses = <String>[].obs;

  /// Host: every phone in the room, this one first.
  final members = <SpeakerMember>[].obs;

  /// Guest: whose room this is, and the other friends in it.
  final hostName = RxnString();
  final friends = <String>[].obs;

  /// The song the room plays, its place in the host's list, and the room's timeline.
  final title = RxnString();
  final index = 0.obs;
  final count = 0.obs;
  final timeline = Rxn<PlayState>();

  /// This phone: its side, how far off the room it is (ms), why it can't play.
  final channel = SpeakerChannel.both.obs;
  final errorMs = RxnInt();
  final problem = RxnString();

  /// This phone's fine-tuning: it plays this many ms later than the room (earlier when negative).
  final delayMs = 0.obs;

  final _screenOn = Wakelock();
  SpeakerHost? _host;
  SpeakerGuest? _guest;
  RoomGuest? _link;
  final _cleanups = <void Function()>[];
  SpeakerPlayer? _speaker;

  /// The player a room plays through (kept for the app's life once made); a stand-in in tests.
  @visibleForTesting
  static SpeakerPlayer Function() newPlayer = MpvSpeakerPlayer.new;

  SpeakerPlayer get _player => _speaker ??= newPlayer();

  /// A room is being started or joined: a second one would drive the same player (two taps, or Join tapped
  /// while hosting starts).
  bool _starting = false;

  /// Moves on with each [leave]: a start or join still under way when the person left gives up.
  int _session = 0;

  @override
  void onInit() {
    super.onInit();
    // A phone that locks goes to the background, where Android may slow or freeze the app mid-song: the
    // screen stays on while this phone is in a room.
    ever<SpeakerRole>(role, (r) => r == SpeakerRole.none ? _screenOn.disable() : _screenOn.enable());
  }

  SpeakerFollower? get _follower => _host?.follower ?? _guest?.follower;

  String get deviceName => WatchTogetherService.deviceName;

  /// Whether the music player's song can be shared: a file on this phone (YouTube songs can't: their links
  /// only work on the phone that looked them up).
  bool get canHost {
    if (!Get.isRegistered<AudioPlayerService>()) return false;
    final t = AudioPlayerService.to.current;
    return t != null && t.sourceBuilder == null && t.path != null;
  }

  /// Host: the room's song now, and where it is (for the seek bar).
  Duration get position => _host?.position ?? Duration.zero;
  Duration get duration => _host?.duration ?? _guest?.follower.player.duration ?? Duration.zero;

  // ------------------------------------------------------------------ host

  Future<void> startHosting() async {
    if (role.value != SpeakerRole.none || _starting || !canHost) return;
    _starting = true;
    try {
      await _startHosting();
    } finally {
      _starting = false;
    }
  }

  Future<void> _startHosting() async {
    final session = _session;
    final audio = AudioPlayerService.to;
    final tracks = <SpeakerTrack>[];
    int? start;
    final current = audio.currentIndex.value;
    for (var i = 0; i < audio.queue.length; i++) {
      final t = audio.queue[i], path = t.path;
      if (t.sourceBuilder != null || path == null || !await File(path).exists()) continue;
      if (i == current) start = tracks.length;
      tracks.add(SpeakerTrack(title: t.title, path: path, subtitle: t.subtitle));
    }
    if (start == null) {
      showSnack('Jora Speaker', "This song isn't saved on this phone, so it can't be shared.");
      return;
    }
    final room = RoomHost(deviceName, kind: RoomKind.speaker);
    try {
      await room.start();
    } catch (e) {
      showSnack('Jora Speaker', "Couldn't start the room: $e");
      return;
    }
    await _quietOthers();
    await _player.setChannel(SpeakerChannel.both);
    final own = await RoomFinder.ownAddresses();
    if (session != _session) {
      await room.stop(); // left before the room was ready
      return;
    }
    addresses.assignAll(own);
    final host = _host = SpeakerHost(
      room,
      _player,
      tracks: tracks,
      hostName: deviceName,
      index: start,
      start: audio.position.value,
    );
    count.value = tracks.length;
    _listen(host.members, () => members.assignAll(host.members.value));
    _listen(host.index, () {
      index.value = host.index.value;
      title.value = host.track.title;
    });
    _listen(host.timeline, () => timeline.value = host.timeline.value);
    _listenFollower(host.follower);
    channel.value = SpeakerChannel.both;
    role.value = SpeakerRole.host;
    _watchOthers();
    debugPrint('[Speaker] hosting on ${addresses.join(', ')}:${room.port}');
  }

  void togglePlay() => _host?.togglePlay();
  void next() => _host?.next();
  void previous() => _host?.previous();
  void seek(Duration to) => _host?.seek(to);
  void setChannel(int id, SpeakerChannel c) {
    _host?.setChannel(id, c);
    if (id == 0) channel.value = c;
  }

  bool get canStereo => _host?.canStereo ?? false;

  void stereo() {
    _host?.stereo();
    channel.value = SpeakerChannel.left;
  }

  void allBoth() {
    _host?.allBoth();
    channel.value = SpeakerChannel.both;
  }

  // ----------------------------------------------------------------- guest

  Future<List<FoundRoom>> findRooms() => RoomFinder.scan(kind: RoomKind.speaker);

  /// Joins a speaker room found nearby, or one at an [address] the friend read out.
  Future<bool> join(String address, int port) async {
    if (_starting) return false;
    _starting = true;
    try {
      return await _join(address, port);
    } finally {
      _starting = false;
    }
  }

  Future<bool> _join(String address, int port) async {
    if (role.value != SpeakerRole.none) await leave();
    final session = _session;
    final RoomGuest link;
    try {
      link = await RoomGuest.join(address, port,
          name: deviceName, kind: RoomKind.speaker, pingEvery: const Duration(seconds: 1));
    } catch (e) {
      debugPrint('[Speaker] join $address:$port failed: $e');
      return false;
    }
    await _quietOthers();
    await _player.setChannel(SpeakerChannel.both);
    if (session != _session) {
      await link.leave(); // left before the room was joined
      return false;
    }
    _link = link;
    final guest = _guest = SpeakerGuest(link, _player);
    _listen(link.hostName, () => hostName.value = link.hostName.value);
    _listen(link.guestNames, () => friends.assignAll([...link.guestNames.value]..remove(deviceName)));
    _listen(guest.channel, () => channel.value = guest.channel.value);
    final loads = link.loads.listen((m) => title.value = m.title);
    final states = link.states.listen((s) => timeline.value = s);
    _cleanups.addAll([loads.cancel, states.cancel]);
    _listenFollower(guest.follower);
    channel.value = SpeakerChannel.both;
    role.value = SpeakerRole.guest;
    _watchOthers();
    unawaited(link.ended.then((_) {
      if (identical(_link, link)) {
        showSnack('Jora Speaker', '${hostName.value ?? 'Your friend'} ended the room.');
        unawaited(leave());
      }
    }));
    debugPrint('[Speaker] joined $address:$port');
    return true;
  }

  /// Tries the room ports at an address typed by hand.
  Future<bool> joinAddress(String address) async {
    final found = await RoomFinder.scan(hosts: [address.trim()], kind: RoomKind.speaker);
    return found.isNotEmpty && await join(found.first.address, found.first.port);
  }

  // ------------------------------------------------------------------ both

  /// This phone sounds [ms] later (earlier when negative) than it does now.
  void nudge(int ms) {
    delayMs.value = (delayMs.value + ms).clamp(-300, 300);
    _follower?.delay = delayMs.value;
  }

  Future<void> leave() async {
    _session++;
    final host = _host, guest = _guest;
    _host = null;
    _guest = null;
    _link = null;
    for (final c in _cleanups) {
      c();
    }
    _cleanups.clear();
    role.value = SpeakerRole.none;
    members.clear();
    friends.clear();
    hostName.value = null;
    title.value = null;
    timeline.value = null;
    errorMs.value = null;
    problem.value = null;
    if (host != null) {
      final path = host.track.path, at = host.position;
      await host.end();
      unawaited(_handBack(path, at));
    }
    await guest?.leave();
  }

  /// After hosting, the music player is left (paused) on the song and place the room got to.
  Future<void> _handBack(String path, Duration at) async {
    if (!Get.isRegistered<AudioPlayerService>()) return;
    final audio = AudioPlayerService.to;
    final i = audio.queue.indexWhere((t) => t.path == path);
    if (i < 0 || !audio.hasPlayer) return;
    try {
      await audio.player.seek(at, index: i);
    } catch (e) {
      debugPrint('[Speaker] hand back: $e');
    }
  }

  void _listen(ValueListenable<Object?> v, VoidCallback f) {
    v.addListener(f);
    f();
    _cleanups.add(() => v.removeListener(f));
  }

  void _listenFollower(SpeakerFollower f) {
    f.delay = delayMs.value;
    _listen(f.error, () => errorMs.value = f.error.value);
    _listen(f.problem, () => problem.value = f.problem.value);
  }

  // ------------------------------------------------- the app's own playback

  Future<void> _quietOthers() async {
    if (Get.isRegistered<AudioPlayerService>()) await AudioPlayerService.to.pause();
    if (Get.isRegistered<VideoSessionService>()) {
      final v = VideoSessionService.to;
      if (v.hasPlayer && v.player.state.playing) await v.player.pause();
    }
  }

  /// Music or a video started on this phone while in a room: the host's room pauses (for everyone), a
  /// friend's phone leaves the room.
  void _watchOthers() {
    void started(bool playing) {
      if (!playing) return;
      if (role.value == SpeakerRole.host) {
        if (_host?.playing ?? false) {
          _host!.pause();
          showSnack('Jora Speaker', 'Paused for everyone while this phone plays something else.');
        }
      } else if (role.value == SpeakerRole.guest) {
        showSnack('Jora Speaker', 'Left the room: this phone plays something else.');
        unawaited(leave());
      }
    }

    for (final rx in [
      if (Get.isRegistered<AudioPlayerService>()) AudioPlayerService.to.playing,
      if (Get.isRegistered<VideoSessionService>()) VideoSessionService.to.playing,
    ]) {
      final w = ever<bool>(rx, started);
      _cleanups.add(w.dispose);
    }
  }
}
