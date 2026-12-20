import 'dart:async';
import 'dart:io';
import 'dart:math';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/core/utils/chapters.dart';
import 'package:toomu/app/core/utils/device_profile.dart';
import 'package:toomu/app/data/models/video_item.dart';
import 'package:toomu/app/data/providers/youtube_provider.dart';
import 'package:toomu/app/modules/home/controllers/home_controller.dart';
import 'package:toomu/app/modules/video_player/controllers/video_playback_controller.dart';
import 'package:toomu/app/modules/video_player/controllers/watch_details_controller.dart';
import 'package:toomu/app/modules/video_player/views/player_menu_sheet.dart';
import 'package:toomu/app/modules/video_player/views/video_player_view.dart';
import 'package:toomu/app/modules/video_player/views/watch_details.dart';
import 'package:toomu/app/modules/youtube/controllers/youtube_controller.dart';
import 'package:toomu/app/routes/app_pages.dart';
import 'package:toomu/app/services/download_service.dart';
import 'package:toomu/app/services/remote_config_service.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/video_session_service.dart';
import 'package:toomu/app/services/youtube_account_service.dart';
import 'package:toomu/app/widgets/floating_video.dart';
import 'package:toomu/app/modules/video_player/views/player_tap_area.dart';
import 'package:toomu/app/modules/video_player/views/watch_panel.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'support/temp_storage.dart';

Video _video(String id, String title) => Video(VideoId(id), title, 'Cabin Builders', ChannelId('UC${'b' * 22}'), null,
    '2 days ago', null, 'About it', const Duration(minutes: 18), ThumbnailSet(id), null, const Engagement(123456, 4500, null), false);

class _Source implements WatchSource {
  var videoLoads = 0;
  DateTime? uploaded;

  @override
  Future<Video> video(String id) async {
    videoLoads++;
    final v = _video(id, 'Building a tiny house');
    final at = uploaded;
    if (at == null) return v;
    // A video's own page gives the date and, as "raw", the same date as an ISO string.
    return Video(v.id, v.title, v.author, v.channelId, at, at.toIso8601String(), null, v.description, v.duration,
        v.thumbnails, null, v.engagement, false);
  }
  @override
  Future<Channel> channel(ChannelId id) async => Channel(id, 'Cabin Builders', '', '', 1200000);
  @override
  Future<List<Video>> related(Video v) async => [_video('bbbbbbbbbbb', 'Street food tour')];
  @override
  Future<CommentsPage?> comments(Video v) async =>
      CommentsPage([Comment('@fan', ChannelId('UC${'c' * 22}'), 'Great video', 3, '1 day ago', 2, false, null)], 1);
  @override
  Future<List<Comment>> replies(Comment c) async =>
      [Comment('@author', ChannelId('UC${'b' * 22}'), 'Thanks!', 0, '12 hours ago', 0, false, null)];

  @override
  Future<List<Chapter>> chapters(Video video) async => const [];
}

var _source = _Source();
Rect Function()? handedAtForTest;
final _uiModes = <Object?>[];

class _Yt extends YoutubeController {
  final skips = <String>[];
  var back = false;
  var realWatch = false;

  @override
  WatchSource get watchSource => _source;

  @override
  Future<void> watchInPlace(Video video, {Video? from}) async =>
      realWatch ? super.watchInPlace(video, from: from) : skips.add('${video.id} from ${from?.id}');

  @override
  bool get canWatchBack => back;

  @override
  Future<void> watchBack() async => skips.add('back');
}

class _Home extends HomeController {
  @override
  // ignore: must_call_super
  void onReady() {}
}

class _Playback extends VideoPlaybackController {
  final left = <String>[];
  final loaded = <String?>[];

  @override
  Future<void> load(VideoPlaylist args) async => loaded.add(args.items[args.index].remoteKey);

  /// The real minimize (the animation into the corner) instead of only noting it.
  var realMinimize = false;

  @override
  void minimize({bool animate = true}) => realMinimize ? super.minimize(animate: animate) : left.add('minimize');

  /// Where the player was when it was handed to the corner box.
  Rect? handedAt;

  /// The real hand-over (the player screen closes) after noting it.
  var realHandOver = false;

  @override
  void handOver({Route<dynamic>? route}) {
    left.add('handOver');
    handedAt = handedAtForTest?.call();
    if (!realHandOver) return;
    exiting.value = false; // set only to draw no video surface in a test; a closing player hands nothing over
    super.handOver(route: route);
  }

  @override
  Future<void> exit() async => left.add('exit');

  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  // ignore: must_call_super
  void onClose() {}
}

void main() {
  late Directory dir;
  var n = 0;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  Future<List<Object?>> open(WidgetTester tester, Size screen,
      {DateTime? uploaded, bool fromCorner = false, PanelGesture? gesture, bool inApp = false}) async {
    _source = _Source()..uploaded = uploaded;
    _uiModes.clear();
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('watch_${n++}', dir)));
      for (final tag in [StorageService.downloadsBox, StorageService.logsBox, StorageService.positionsBox]) {
        Get.put(StorageService(await tempBox('watch_${n++}', dir)), tag: tag);
      }
      Get.put(SettingsService().init());
      Get.put(YoutubeAccountService());
      Get.put(RemoteConfigService());
      Get.put(DownloadService());
      Get.put(VideoSessionService()).items.add(const VideoItem(uri: 'x', title: 'Building a tiny house', remoteKey: 'yt:aaaaaaaaaaa'));
    });
    VideoSessionService.to
      ..expandFromCorner = fromCorner
      ..expandGesture = gesture;
    addTearDown(Get.reset);
    Get.put<HomeController>(_Home());
    Get.put<YoutubeController>(_Yt());
    // No video surface in a test: the "closing" state draws none.
    Get.put<VideoPlaybackController>(_Playback())
      ..exiting.value = true
      ..duration.value = const Duration(minutes: 18);
    final asked = <List<Object?>>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') asked.add(call.arguments as List<Object?>);
      if (call.method == 'SystemChrome.setEnabledSystemUIMode') _uiModes.add(call.arguments);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = screen;
    addTearDown(tester.view.reset);
    if (!inApp) {
      await tester.pumpWidget(const GetMaterialApp(home: VideoPlayerView()));
      await tester.pump();
      return asked;
    }
    // The app with its real player route (non-opaque, no transition) over a home screen.
    await tester.pumpWidget(GetMaterialApp(
      home: const Scaffold(body: Text('Home screen')),
      getPages: [
        AppPages.routes.firstWhere((p) => p.name == Routes.videoPlayer),
        GetPage(name: Routes.channel, page: () => const Scaffold(body: Text('Channel page'))),
      ],
    ));
    unawaited(Get.toNamed<void>(Routes.videoPlayer, arguments: VideoPlaylist(VideoSessionService.to.items.toList(), 0)));
    await tester.pump();
    await tester.pump();
    return asked;
  }

  testWidgets('upright on a narrow phone: the top bar fits (no "right overflowed by 7.6 pixels"), at the top, 1080p',
      (tester) async {
    await open(tester, const Size(337, 760));
    VideoSessionService.to.items[0] = const VideoItem(
      uri: 'https://v/1080.mp4',
      title: 'Building a tiny house',
      remoteKey: 'yt:aaaaaaaaaaa',
      qualities: [StreamQuality(label: '1080p60', quality: 1080, videoUri: 'https://v/1080.mp4', width: 1920, height: 1080)],
    );
    Get.find<VideoPlaybackController>()
      ..pipSupported.value = true
      ..controlsVisible.value = true;
    await tester.pump();
    expect(tester.takeException(), isNull);
    final more = tester.getRect(find.byTooltip('More'));
    expect(more.right, lessThanOrEqualTo(337));
    expect(more.top, lessThan(90), reason: 'at the top of the video, not over the play button');
    expect(more.top, closeTo(tester.getRect(find.byTooltip('Minimize')).top, 12), reason: 'in line with the chevron');
    // Picture-in-picture is on the watch page's top bar too, where Play on TV was.
    final pip = tester.getRect(find.byTooltip('Picture-in-picture'));
    expect(pip.top, closeTo(more.top, 12), reason: 'in the top bar');
    expect(pip.right, lessThanOrEqualTo(more.left + 1), reason: 'just before ⋮');
    expect(find.byTooltip('Play on TV'), findsNothing, reason: 'Play on TV is in the ⋮ sheet');
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(PlayerMenuSheet), matching: find.text('1080p')), findsOneWidget,
        reason: 'the quality in the ⋮ sheet says 1080p, not 1080p60');
    Get.back<void>();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 10)); // the controls hide by themselves
  });

  testWidgets('upright: the video on top, its seek bar at the bottom of it, the watch page underneath', (tester) async {
    final asked = await open(tester, const Size(390, 844));
    const box = 390 * 9 / 16;

    expect(find.byType(WatchDetails), findsOneWidget);
    expect(find.text('Building a tiny house'), findsOneWidget);
    expect(find.text('Street food tour'), findsOneWidget, reason: 'Up next');
    final fullScreen = tester.getRect(find.byIcon(Icons.fullscreen_rounded));
    expect(fullScreen.center.dy, greaterThan(box * 0.8), reason: 'along the bottom edge, not across the middle of the video');
    expect(tester.getRect(find.byType(Slider)).height, lessThan(60), reason: 'the slider must not take the whole player');
    expect(tester.getCenter(find.byIcon(Icons.play_arrow_rounded)).dy, closeTo(box / 2, 4));

    await tester.tap(find.byIcon(Icons.fullscreen_rounded));
    expect(asked.last, ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight']);
    await tester.pump(const Duration(seconds: 5)); // let the hide timers run out
  });

  testWidgets('the status bar shows on the watch page and hides only when the player fills the screen', (tester) async {
    await open(tester, const Size(390, 844));
    expect(_uiModes.last, 'SystemUiMode.edgeToEdge');

    tester.view.physicalSize = const Size(844, 390);
    await tester.pump();
    expect(_uiModes.last, 'SystemUiMode.immersiveSticky');

    tester.view.physicalSize = const Size(390, 844);
    await tester.pump();
    expect(_uiModes.last, 'SystemUiMode.edgeToEdge');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('swiping the small player down moves the watch page without building it again every frame', (tester) async {
    await open(tester, const Size(390, 844));
    await tester.pump(const Duration(seconds: 1));
    final before = tester.widget(find.byType(WatchDetails));
    final g = await tester.startGesture(const Offset(60, 150));
    for (var i = 0; i < 6; i++) {
      await g.moveBy(const Offset(0, 12));
      await tester.pump();
    }
    expect(identical(tester.widget(find.byType(WatchDetails)), before), isTrue,
        reason: 'the same widget each frame: Flutter skips building the page again');
    await g.up();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('the upload date reads "3 days ago", not as a timestamp', (tester) async {
    await open(tester, const Size(390, 844), uploaded: DateTime.now().subtract(const Duration(days: 3, hours: 1)));
    await tester.pump();
    expect(find.textContaining('3 days ago'), findsOneWidget);
    expect(find.textContaining(RegExp(r'\d{4}-\d\d-\d\d')), findsNothing);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('upright on a phone with a camera cutout: the top bar stays at the top of the video', (tester) async {
    tester.view.padding = const FakeViewPadding(top: 48);
    await open(tester, const Size(360, 800));
    Get.find<VideoPlaybackController>().controlsVisible.value = true;
    await tester.pump();

    // The video starts under the cutout (48); the back button belongs 16 below that.
    expect(tester.getTopLeft(find.byIcon(Icons.keyboard_arrow_down_rounded).first).dy, lessThan(48 + 20),
        reason: 'the cutout moves the video down once, not the top bar again inside it');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('upright, the player takes the video\'s shape like YouTube: 16:9 at most wide, 4:5 at most tall',
      (tester) async {
    await open(tester, const Size(400, 844));
    final c = Get.find<VideoPlaybackController>();
    expect(c.viewSize, const Size(400, 225), reason: 'shape not known yet: 16:9');

    for (final (aspect, height) in [(4 / 3, 300.0), (9 / 16, 500.0), (1.0, 400.0), (21 / 9, 225.0)]) {
      c.videoAspect.value = aspect;
      await tester.pump();
      expect(c.viewSize.height, closeTo(height, 0.5), reason: 'video $aspect');
    }
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a new shape slides the player to its height instead of jumping', (tester) async {
    await open(tester, const Size(400, 844));
    final box = find.byType(PlayerTapArea);
    expect(tester.getSize(box).height, 225);
    Get.find<VideoPlaybackController>().videoAspect.value = 4 / 3;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getSize(box).height, allOf(greaterThan(225), lessThan(300)), reason: 'on its way');
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.getSize(box).height, 300);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('the watch page minimizes like YouTube: the top-left chevron and back; full screen back leaves',
      (tester) async {
    await open(tester, const Size(390, 844));
    final c = Get.find<VideoPlaybackController>() as _Playback;
    c.controlsVisible.value = true;
    await tester.pump();
    expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);
    await tester.tap(find.byTooltip('Minimize'));
    await tester.binding.handlePopRoute();
    expect(c.left, ['minimize', 'minimize']);

    tester.view.physicalSize = const Size(844, 390);
    await tester.pump();
    await tester.binding.handlePopRoute();
    expect(c.left.last, 'exit');
    await tester.pump(const Duration(seconds: 5));
  });

  test('captions read like YouTube\'s: about 15 px in the small player, about 20 px in full screen', () {
    // media_kit shrinks captions by sqrt(box area / 1920×1080) unless the config gives its own text scaler.
    double drawn(Size box) {
      final config = VideoPlayerView.captions(box, TextScaler.noScaling);
      final size = config.style.fontSize!;
      return config.textScaler?.scale(size) ?? size * sqrt(box.width * box.height / (1920 * 1080));
    }

    expect(drawn(const Size(390, 219)), inInclusiveRange(14, 17));
    expect(drawn(const Size(844, 390)), inInclusiveRange(19, 23));
    expect(drawn(const Size(1600, 900)), lessThanOrEqualTo(30), reason: 'tablets: big, not huge');
    expect(VideoPlayerView.captions(const Size(390, 219), const TextScaler.linear(1.5)).textScaler!.scale(10), 15,
        reason: 'the phone\'s text size setting still counts');
  });

  testWidgets('turned sideways: the whole screen is the player', (tester) async {
    await open(tester, const Size(844, 390));
    expect(find.byType(WatchDetails), findsNothing);
    expect(find.byIcon(Icons.lock_open_rounded), findsOneWidget, reason: 'the full controls, with lock and aspect');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('turning the phone sideways and back keeps the watch page, without loading it again', (tester) async {
    await open(tester, const Size(390, 844));
    await tester.pump();
    expect(_source.videoLoads, 1);
    tester.view.physicalSize = const Size(844, 390);
    await tester.pump();
    tester.view.physicalSize = const Size(390, 844);
    await tester.pump();
    await tester.pump();
    expect(find.text('Building a tiny house'), findsOneWidget);
    expect(_source.videoLoads, 1, reason: 'full screen and back is the most common gesture here');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('maximizing the minimized video does not load its details, Up next and comments again', (tester) async {
    await open(tester, const Size(390, 844));
    await tester.pump();
    // The player as its own screen, like the app opens it: GetX ties what the screen creates to it.
    Get.delete<WatchDetailsController>(tag: 'aaaaaaaaaaa', force: true);
    _source.videoLoads = 0;
    unawaited(Get.to<void>(() => const VideoPlayerView()));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(_source.videoLoads, 1);

    final session = VideoSessionService.to..debugActive = true;
    Get.back<void>();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await session.detach(keepPlaying: true, minimize: true);
    unawaited(Get.to<void>(() => const VideoPlayerView()));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Building a tiny house'), findsWidgets);
    expect(_source.videoLoads, 1, reason: 'each maximize loading it again got YouTube to rate-limit the app');

    session.debugActive = false;
    await session.stop();
    expect(Get.isRegistered<WatchDetailsController>(tag: 'aaaaaaaaaaa'), isFalse,
        reason: 'closing the video frees its watch page');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Up next: the old and new player screens can be on screen together while one replaces the other',
      (tester) async {
    await open(tester, const Size(390, 844));
    await tester.pumpWidget(
      const MaterialApp(home: Column(children: [Expanded(child: VideoPlayerView()), Expanded(child: VideoPlayerView())])),
    );
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Up next: the replaced player screen closing does not end the new video or drop its watch page',
      (tester) async {
    await open(tester, const Size(390, 844));
    await tester.pump();
    final session = VideoSessionService.to;
    await session.detach(keepPlaying: false, screen: (_) {});
    expect(Get.isRegistered<WatchDetailsController>(tag: 'aaaaaaaaaaa'), isTrue);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('swiping the small player down shrinks it into the corner like YouTube; a short pull springs back',
      (tester) async {
    await open(tester, const Size(390, 844));
    final c = Get.find<VideoPlaybackController>() as _Playback;
    await tester.dragFrom(const Offset(60, 150), const Offset(0, 60));
    await tester.pumpAndSettle();
    expect(c.left, isEmpty, reason: 'a short pull springs back');
    expect(tester.getRect(find.byType(PlayerTapArea)).width, 390, reason: 'back to full width');

    await tester.dragFrom(const Offset(60, 150), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(c.left, ['handOver']);
    await tester.pump(const Duration(seconds: 5));
  });

  Rect corner(Size screen) => FloatingVideo.restRect(screen, EdgeInsets.zero, left: false);
  Rect playerRect(WidgetTester tester) => tester.getRect(find.byType(PlayerTapArea));

  testWidgets('dragging the player down shrinks it with the finger instead of only moving it', (tester) async {
    await open(tester, const Size(390, 844));
    final drag = await tester.startGesture(const Offset(60, 150));
    for (var i = 0; i < 5; i++) {
      await drag.moveBy(const Offset(0, 30));
      await tester.pump();
    }
    final before = playerRect(tester).top;
    for (var i = 0; i < 5; i++) {
      await drag.moveBy(const Offset(0, 30));
      await tester.pump();
    }
    final r = playerRect(tester);
    expect(r.width, lessThan(390 * 0.8), reason: 'smaller, not the full width moved down');
    expect(r.width / r.height, closeTo(16 / 9, 0.05));
    expect(r.right, greaterThan(370), reason: 'it shrinks toward the corner on the right');
    expect(r.top - before, closeTo(150, 1), reason: 'its top follows the finger');
    final details = tester.widget<Opacity>(find.ancestor(of: find.byType(WatchDetails), matching: find.byType(Opacity)).first);
    expect(details.opacity, lessThan(0.5), reason: 'the watch page fades out');
    final scrim = tester.widget<ColoredBox>(find.byKey(WatchPanel.scrimKey));
    expect(scrim.color.a, inExclusiveRange(0.0, 0.7), reason: 'the app behind shows through');
    bool routeOpaque() => ModalRoute.of(tester.element(find.byType(PlayerTapArea)))!.overlayEntries.first.opaque;
    expect(routeOpaque(), isFalse, reason: 'the screens below are drawn');
    await drag.moveBy(const Offset(0, -280));
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    expect(playerRect(tester).width, 390, reason: 'pushed back up: full again');
    expect(routeOpaque(), isTrue, reason: 'settled at full, the app below is not drawn any more');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('released, the dragged video ends exactly on the corner box (no jump)', (tester) async {
    await open(tester, const Size(390, 844));
    final c = Get.find<VideoPlaybackController>() as _Playback;
    handedAtForTest = () => playerRect(tester);
    addTearDown(() => handedAtForTest = null);
    final drag = await tester.startGesture(const Offset(60, 150));
    await drag.moveBy(const Offset(0, 20));
    await drag.moveBy(const Offset(0, 380));
    await tester.pump();
    await drag.up();
    await tester.pump();
    expect(c.left, isEmpty, reason: 'it finishes the way there first');
    await tester.pumpAndSettle();
    expect(c.left, ['handOver']);
    final want = corner(const Size(390, 844));
    expect(c.handedAt!.left, closeTo(want.left, 0.5));
    expect(c.handedAt!.top, closeTo(want.top, 0.5));
    expect(c.handedAt!.size.width, closeTo(want.width, 0.5));
    expect(c.handedAt!.size.height, closeTo(want.height, 0.5));
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('back on the watch page animates into the corner instead of jumping there', (tester) async {
    await open(tester, const Size(390, 844));
    final c = Get.find<VideoPlaybackController>() as _Playback..realMinimize = true;
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(c.left, isEmpty);
    final mid = playerRect(tester);
    expect(mid.width, allOf(lessThan(390), greaterThan(corner(const Size(390, 844)).width)), reason: 'on its way');
    expect(ModalRoute.of(tester.element(find.byType(PlayerTapArea)))!.overlayEntries.first.opaque, isFalse,
        reason: 'the app shows behind it on the way');
    await tester.pumpAndSettle();
    expect(c.left, ['handOver']);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('tapping the corner video grows the player back from the corner', (tester) async {
    await open(tester, const Size(390, 844), fromCorner: true);
    final first = playerRect(tester);
    final want = corner(const Size(390, 844));
    expect(first.width, closeTo(want.width, 1), reason: 'starts where the corner box is');
    expect(first.top, closeTo(want.top, 1));
    await tester.pump(const Duration(milliseconds: 120));
    expect(playerRect(tester).width, allOf(greaterThan(want.width + 1), lessThan(390)));
    await tester.pumpAndSettle();
    expect(playerRect(tester), const Rect.fromLTWH(0, 0, 390, 390 * 9 / 16));
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('dragging the corner video up grows the player with the finger', (tester) async {
    final gesture = PanelGesture();
    await open(tester, const Size(390, 844), fromCorner: true, gesture: gesture);
    final want = corner(const Size(390, 844));
    gesture.move(-(want.top / 2));
    await tester.pump();
    final half = playerRect(tester);
    expect(half.top, closeTo(want.top / 2, 2), reason: 'it follows the finger');
    gesture.release(-1200);
    await tester.pumpAndSettle();
    expect(playerRect(tester).width, 390);
    final c = Get.find<VideoPlaybackController>() as _Playback;
    expect(c.left, isEmpty);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a corner video dragged up a little and let go goes back to the corner', (tester) async {
    final gesture = PanelGesture();
    await open(tester, const Size(390, 844), fromCorner: true, gesture: gesture);
    gesture.move(-60);
    await tester.pump();
    gesture.release(0);
    await tester.pumpAndSettle();
    final c = Get.find<VideoPlaybackController>() as _Playback;
    expect(c.left, ['handOver']);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Go to channel from the watch page: the channel page stays open, the player goes to the corner',
      (tester) async {
    await open(tester, const Size(390, 844), inApp: true);
    final c = Get.find<VideoPlaybackController>() as _Playback
      ..realMinimize = true
      ..realHandOver = true;
    expect(find.byType(VideoPlayerView), findsOneWidget);
    unawaited(Get.find<YoutubeController>().openChannel(_video('aaaaaaaaaaa', 'Building a tiny house'), fromPlayer: true));
    await tester.pumpAndSettle();
    expect(c.left, ['handOver']);
    expect(find.text('Channel page'), findsOneWidget, reason: 'the hand-over closed the channel page instead of the player');
    expect(find.byType(VideoPlayerView, skipOffstage: false), findsNothing);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a dialog that opens while the player shrinks stays open; the player goes to the corner', (tester) async {
    await open(tester, const Size(390, 844), inApp: true);
    final c = Get.find<VideoPlaybackController>() as _Playback
      ..realMinimize = true
      ..realHandOver = true;
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    unawaited(Get.dialog<void>(const AlertDialog(content: Text('The room ended'))));
    await tester.pumpAndSettle();
    expect(c.left, ['handOver']);
    expect(find.text('The room ended'), findsOneWidget, reason: 'the hand-over closed the dialog instead of the player');
    expect(find.byType(VideoPlayerView, skipOffstage: false), findsNothing);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('catching the shrinking player mid-way does not throw it back to full width', (tester) async {
    await open(tester, const Size(390, 844));
    (Get.find<VideoPlaybackController>() as _Playback).realMinimize = true;
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final mid = playerRect(tester);
    expect(mid.width, lessThan(330));
    final drag = await tester.startGesture(mid.center);
    for (var i = 0; i < 4; i++) {
      await drag.moveBy(const Offset(0, 10));
      await tester.pump();
    }
    expect(playerRect(tester).width, lessThanOrEqualTo(mid.width), reason: 'pulled on down from where it was');
    await drag.up();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('turning the phone mid-swipe: the full-screen controls are not left hidden', (tester) async {
    await open(tester, const Size(390, 844));
    final c = Get.find<VideoPlaybackController>();
    final drag = await tester.startGesture(const Offset(60, 150));
    for (var i = 0; i < 4; i++) {
      await drag.moveBy(const Offset(0, 30));
      await tester.pump();
    }
    expect(c.panelMoving.value, isTrue);
    tester.view.physicalSize = const Size(844, 390);
    await tester.pump();
    await tester.pump();
    expect(c.panelMoving.value, isFalse, reason: 'full screen: nothing is moving, the controls can show');
    await drag.up();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('with the corner box moved to the top, a small pull does not throw the player into the corner',
      (tester) async {
    await open(tester, const Size(390, 844));
    VideoSessionService.to.cornerTop = 0; // as high as it goes
    tester.view.physicalSize = const Size(390, 845); // measured again
    await tester.pump();
    final drag = await tester.startGesture(const Offset(60, 150));
    await drag.moveBy(const Offset(0, 20));
    await tester.pump();
    await drag.moveBy(const Offset(0, 20));
    await tester.pump();
    expect(playerRect(tester).width, greaterThan(300), reason: 'a 40 px pull is a small part of the way');
    await drag.up();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('light theme: the status bar icons turn dark once the app shows behind the shrinking player',
      (tester) async {
    await open(tester, const Size(390, 844));
    Get.changeThemeMode(ThemeMode.light);
    await tester.pumpAndSettle();
    SystemUiOverlayStyle style() => tester
        .widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(find.descendant(
            of: find.byType(VideoPlayerView), matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>)))
        .last
        .value;
    expect(style().statusBarIconBrightness, Brightness.light, reason: 'over the black watch page');
    final drag = await tester.startGesture(const Offset(60, 150));
    for (var i = 0; i < 16; i++) {
      await drag.moveBy(const Offset(0, 30));
      await tester.pump();
    }
    expect(style().statusBarIconBrightness, Brightness.dark, reason: 'over the light app, white icons would vanish');
    await drag.moveBy(const Offset(0, -480));
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('reduce motion: back on the watch page goes into the corner at once', (tester) async {
    DeviceProfile.debugReduceMotion = true;
    addTearDown(() => DeviceProfile.debugReduceMotion = null);
    await open(tester, const Size(390, 844));
    final c = Get.find<VideoPlaybackController>() as _Playback..realMinimize = true;
    await tester.binding.handlePopRoute();
    expect(c.left, ['handOver']);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a private-folder video never minimizes: back leaves', (tester) async {
    await open(tester, const Size(390, 844));
    VideoSessionService.to.private = true;
    final c = Get.find<VideoPlaybackController>() as _Playback..realMinimize = true;
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(c.left, ['exit']);
    await tester.pump(const Duration(seconds: 5));
  });

  for (final screen in const [Size(360, 640), Size(320, 568), Size(430, 860)]) {
    testWidgets('half-way to the corner on ${screen.width.toInt()}x${screen.height.toInt()}: nothing overflows',
        (tester) async {
      await open(tester, screen);
      Get.find<VideoPlaybackController>().controlsVisible.value = true;
      await tester.pump();
      final drag = await tester.startGesture(const Offset(60, 100));
      for (var i = 0; i < 8; i++) {
        await drag.moveBy(Offset(0, screen.height / 20));
        await tester.pump();
      }
      expect(tester.takeException(), isNull);
      await drag.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 5));
    });
  }

  testWidgets('Next plays the first Up next video and Previous goes back to the one before, like YouTube',
      (tester) async {
    await open(tester, const Size(390, 844));
    await tester.pump();
    final c = Get.find<VideoPlaybackController>();
    final yt = Get.find<YoutubeController>() as _Yt;
    expect(c.canSkipNext, isTrue, reason: 'Up next has a video');
    await c.next();
    expect(yt.skips, ['bbbbbbbbbbb from aaaaaaaaaaa']);

    yt.back = true;
    await c.previous();
    expect(yt.skips.last, 'back');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a YouTube video that ends plays the first Up next video by itself, like YouTube\'s Autoplay',
      (tester) async {
    await open(tester, const Size(390, 844));
    await tester.pump();
    final c = Get.find<VideoPlaybackController>()..position.value = const Duration(minutes: 18);
    final yt = Get.find<YoutubeController>() as _Yt;
    await c.onCompleted();
    expect(yt.skips, ['bbbbbbbbbbb from aaaaaaaaaaa'], reason: 'the video ended and nothing played next');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('with Autoplay turned off in Settings, a YouTube video that ends stays on its last frame',
      (tester) async {
    await open(tester, const Size(390, 844));
    await tester.pump();
    SettingsService.to.setVideoAutoplayNext(false);
    final yt = Get.find<YoutubeController>() as _Yt;
    await (Get.find<VideoPlaybackController>()..position.value = const Duration(minutes: 18)).onCompleted();
    expect(yt.skips, isEmpty);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('tapping an Up next video opens it in the player', (tester) async {
    await open(tester, const Size(390, 844));
    await tester.pump();
    (Get.find<YoutubeController>() as _Yt).realWatch = true;
    await tester.ensureVisible(find.text('Street food tour'));
    await tester.tap(find.text('Street food tour'));
    await tester.pump(const Duration(seconds: 1));
    expect((Get.find<VideoPlaybackController>() as _Playback).loaded, ['yt:bbbbbbbbbbb'],
        reason: 'opening the player route again kept the old screen\'s controller, so the new video never loaded');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets("a comment's replies show as soon as they arrive", (tester) async {
    await open(tester, const Size(390, 844));
    await tester.pump();
    await tester.tap(find.textContaining('Comments'));
    await tester.pump(); // the sheet starts sliding in
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('2 replies'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Thanks!'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });
}
