import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';

import '../core/utils/device_profile.dart';
import '../data/models/video_item.dart';
import '../modules/video_player/controllers/video_playback_controller.dart';
import '../modules/watch_together/room.dart';
import '../modules/watch_together/together_session.dart';
import '../modules/youtube/controllers/youtube_controller.dart';
import '../widgets/app_snackbar.dart';
import 'tv_link_service.dart';
import 'video_session_service.dart';

enum TogetherRole { none, host, guest }

/// Watch together, nearby (see room.dart): hosting the video that plays, or following a friend's room.
class WatchTogetherService extends GetxService {
  static WatchTogetherService get to =>
      Get.isRegistered<WatchTogetherService>() ? Get.find() : Get.put(WatchTogetherService(), permanent: true);

  final role = TogetherRole.none.obs;

  /// Tests: the room's port (0 = any free one) instead of [WatchTogether.ports].
  @visibleForTesting
  static int? debugPort;

  /// Host: this phone's addresses on the network (a friend can type one when searching finds nothing).
  final addresses = <String>[].obs;

  /// Guest: whose room this is.
  final hostName = RxnString();

  /// Everyone else in the room.
  final friends = <String>[].obs;

  HostSession? _host;
  GuestSession? _guest;
  RoomGuest? _link;

  static String get deviceName {
    final a = DeviceProfile.android;
    if (a != null) return '${a.manufacturer[0].toUpperCase()}${a.manufacturer.substring(1)} ${a.model}';
    return Platform.localHostname;
  }

  VideoSessionService get _session => VideoSessionService.to;

  @override
  void onInit() {
    super.onInit();
    _session.onSessionEnd.add(() => unawaited(leave()));
  }

  /// Whether the video now playing can be shared: YouTube, or a file on this phone (not the private folder).
  bool get canHost => !_session.private && _AppPlayer(_session).shareable != null;

  /// A room is being started: a second tap would start a second room (holding the other room port) that
  /// nothing ends.
  bool _starting = false;

  /// Moves on with each [leave]: a start still under way when the player closed gives up.
  int _run = 0;

  Future<void> startHosting() async {
    if (role.value != TogetherRole.none || _starting || !canHost) return;
    _starting = true;
    try {
      await _startHosting();
    } finally {
      _starting = false;
    }
  }

  Future<void> _startHosting() async {
    final run = _run;
    final room = RoomHost(deviceName);
    try {
      await room.start(port: debugPort);
    } catch (e) {
      showSnack('Watch together', "Couldn't start the room: $e");
      return;
    }
    // The video comes back from a TV first (TV Link): the room follows this phone's player.
    await _endTvLink(resume: true);
    final own = await RoomFinder.ownAddresses();
    if (run != _run || !canHost) {
      await room.stop(); // the player closed (or left the room) while the room started
      return;
    }
    room.guestNames.addListener(() => friends.assignAll(room.guestNames.value));
    addresses.assignAll(own);
    _host = HostSession(room, _AppPlayer(_session));
    role.value = TogetherRole.host;
    debugPrint('[Together] hosting on ${addresses.join(', ')}:${room.port}');
  }

  Future<List<FoundRoom>> findRooms() => RoomFinder.scan(kind: RoomKind.watch);

  /// Joins a room found nearby, or one at an [address] the friend read out.
  Future<bool> join(String address, int port) async {
    _run++; // a room still starting gives up: this phone joins a friend's instead
    if (role.value != TogetherRole.none) await leave();
    final RoomGuest link;
    try {
      link = await RoomGuest.join(address, port, name: deviceName);
    } catch (e) {
      debugPrint('[Together] join $address:$port failed: $e');
      return false;
    }
    await _endTvLink(resume: false); // the room says what plays
    _link = link;
    link.hostName.addListener(() => hostName.value = link.hostName.value);
    link.guestNames.addListener(
        () => friends.assignAll([...link.guestNames.value]..remove(deviceName)));
    _guest = GuestSession(link, _AppPlayer(_session), open: _open);
    role.value = TogetherRole.guest;
    unawaited(link.ended.then((_) {
      if (identical(_link, link)) {
        showSnack('Watch together', roomEndedText(link.endReason, hostName.value));
        unawaited(leave());
      }
    }));
    debugPrint('[Together] joined $address:$port');
    return true;
  }

  /// Tries the room ports at an address typed by hand.
  Future<bool> joinAddress(String address) async {
    final found = await RoomFinder.scan(hosts: [address.trim()], kind: RoomKind.watch);
    return found.isNotEmpty && await join(found.first.address, found.first.port);
  }

  /// A TV playing this phone's video (TV Link) couldn't follow the room, and a paused phone would hold the
  /// room's friends paused: the room takes over.
  static Future<void> _endTvLink({required bool resume}) async {
    if (Get.isRegistered<TvLinkService>() && TvLinkService.to.active) await TvLinkService.to.stop(resume: resume);
  }

  Future<void> leave() async {
    _run++;
    final host = _host, guest = _guest;
    _host = null;
    _guest = null;
    _link = null;
    role.value = TogetherRole.none;
    friends.clear();
    hostName.value = null;
    await host?.end();
    await guest?.leave();
  }

  /// A guest opens the room's video: YouTube through the app's watch flow, a host's file from its link. The
  /// player route is opened without waiting for it to close; this waits until it plays the video.
  Future<void> _open(WatchMedia media, String? url) async {
    bool playing() {
      if (!_session.hasPlayer) return false;
      final c = _session.current;
      return c != null && (media.isYoutube ? c.youtubeId == media.id : c.uri == url);
    }

    if (media.isYoutube) {
      if (!Get.isRegistered<YoutubeController>()) return;
      Get.find<YoutubeController>().watchById(media.id!, media.title);
    } else {
      final args = VideoPlaylist([VideoItem(uri: url!, title: media.title)]);
      if (Get.isRegistered<VideoPlaybackController>()) {
        await VideoPlaybackController.open(args);
      } else {
        unawaited(VideoPlaybackController.open(args)); // waits until the player closes
      }
    }
    final end = DateTime.now().add(const Duration(seconds: 30));
    while (!playing() && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }
}

/// The app's video player, as watch together sees it.
class _AppPlayer implements TogetherPlayer {
  _AppPlayer(this.session) {
    _media = everAll([session.items, session.index], (_) => _mediaChanged.add(null));
  }

  final VideoSessionService session;
  final _mediaChanged = StreamController<void>.broadcast();
  // ignore: unused_field
  late final Worker _media;

  Player? get _p => session.hasPlayer ? session.player : null;

  @override
  bool get playing => _p?.state.playing ?? false;
  @override
  Duration get position => _p?.state.position ?? Duration.zero;
  @override
  double get rate => _p?.state.rate ?? 1;
  @override
  Duration get duration => _p?.state.duration ?? Duration.zero;

  @override
  Stream<bool> get playingChanges => _p?.stream.playing ?? const Stream.empty();
  @override
  Stream<Duration> get positions => _p?.stream.position ?? const Stream.empty();
  @override
  Stream<double> get rates => _p?.stream.rate ?? const Stream.empty();
  @override
  Stream<void> get mediaChanges => _mediaChanged.stream;

  @override
  Future<void> play() async => _p?.play();
  @override
  Future<void> pause() async => _p?.pause();
  @override
  Future<void> seek(Duration to) async => _p?.seek(to);
  @override
  Future<void> setRate(double rate) async => _p?.setRate(rate);

  @override
  ({WatchMedia media, String? file})? get shareable {
    final c = session.current;
    if (c == null || session.private) return null;
    final id = c.youtubeId;
    if (id != null) return (media: WatchMedia.youtube(id, c.title), file: null);
    final path = c.path ?? (c.uri.startsWith('/') ? c.uri : null);
    if (!c.isStream && path != null && File(path).existsSync()) {
      return (media: WatchMedia.file('', c.title), file: path);
    }
    return null;
  }
}
