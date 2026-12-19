import 'package:get/get.dart';

import '../core/utils/device_profile.dart';
import '../modules/browser/bindings/browser_binding.dart';
import '../modules/browser/views/browser_view.dart';
import '../modules/channel/bindings/channel_binding.dart';
import '../modules/channel/views/channel_view.dart';
import '../modules/home/bindings/home_binding.dart';
import '../modules/home/views/home_view.dart';
import '../modules/music/bindings/collection_binding.dart';
import '../modules/music/views/collection_view.dart';
import '../modules/player/bindings/player_binding.dart';
import '../modules/player/views/player_view.dart';
import '../modules/private_folder/controllers/private_folder_controller.dart';
import '../modules/private_folder/views/private_folder_view.dart';
import '../modules/shorts/bindings/shorts_binding.dart';
import '../modules/shorts/views/shorts_view.dart';
import '../modules/video_player/bindings/video_player_binding.dart';
import '../modules/video_player/views/video_player_view.dart';
import '../modules/videos/bindings/videos_binding.dart';
import '../modules/videos/views/video_folder_view.dart';
import '../modules/youtube/views/library_view.dart';
import '../modules/youtube/views/yt_look.dart';

part 'app_routes.dart';

/// Route table. A new feature module adds its GetPage here (and, if it is a
/// main tab, an entry in `modules/home/home_tabs.dart`).
class AppPages {
  AppPages._();

  static const initial = Routes.home;

  static Transition motion(Transition t) => DeviceProfile.reduceMotion ? Transition.noTransition : t;

  /// Where a route no page matches goes: home. Android can start the app on one (an "Open with" link's path
  /// made the first route), and GetX had no fallback ("Null check operator used on a null value").
  static GetPage<dynamic> get unknownRoute => routes.first;

  static final routes = <GetPage<dynamic>>[
    GetPage(
      name: _Paths.home,
      page: () => const HomeView(),
      binding: HomeBinding(),
    ),
    GetPage(
      name: _Paths.player,
      page: () => const PlayerView(),
      binding: PlayerBinding(),
      transition: motion(Transition.downToUp),
      fullscreenDialog: true,
    ),
    GetPage(
      name: _Paths.browser,
      page: () => const BrowserView(),
      binding: BrowserBinding(),
      transition: motion(Transition.downToUp),
    ),
    GetPage(
      name: _Paths.videoPlayer,
      page: () => const VideoPlayerView(),
      binding: VideoPlayerBinding(),
      // No fade: the screen turns to landscape as the player opens, and
      // during a fade the page behind is on screen too, so the whole app was
      // laid out again mid-animation. Shown at once, only the player is.
      transition: Transition.noTransition,
      // The watch page draws its own motion (WatchPanel): the player shrinks into the corner box over the
      // app, so the screens below must be able to show (it hides them itself while settled), and the route
      // goes the moment it is popped, as the corner box takes the picture in that same frame.
      opaque: false,
      transitionDuration: Duration.zero,
      // The screen below stays where it is (no iOS-style slide to the left), as it shows around the player.
      showCupertinoParallax: false,
    ),
    GetPage(
      name: _Paths.videoFolder,
      page: () => const VideoFolderView(),
      binding: VideosBinding(),
    ),
    GetPage(
      name: _Paths.musicCollection,
      page: () => const CollectionView(),
      binding: CollectionBinding(),
    ),
    GetPage(
      name: _Paths.channel,
      page: () => YtLook(child: ChannelView()),
      binding: ChannelBinding(),
    ),
    GetPage(
      name: _Paths.shorts,
      page: () => const ShortsView(),
      binding: ShortsBinding(),
    ),
    GetPage(name: _Paths.library, page: () => const YtLook(child: LibraryView())),
    GetPage(
      name: _Paths.privateFolder,
      page: () => const PrivateFolderView(),
      binding: BindingsBuilder.put(PrivateFolderController.new),
    ),
  ];
}
