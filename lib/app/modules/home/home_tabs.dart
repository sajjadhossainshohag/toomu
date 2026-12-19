// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:iconsax_flutter/iconsax_flutter.dart';

import '../../services/download_service.dart';
import '../../core/theme/brand_colors.dart';
import '../../widgets/app_bottom_nav.dart';
import '../../widgets/brand_theme.dart';
import '../downloads/views/downloads_view.dart';
import '../music/views/music_view.dart';
import '../videos/views/videos_view.dart';
import '../youtube/views/youtube_view.dart';
import 'views/home_hub_view.dart';

/// Feature registry for the main shell.
///
/// To add a new feature tab (e.g. Browser, Video player, Instagram):
///   1. create `modules/<feature>/{bindings,controllers,views}`
///   2. register its controller in [HomeBinding]
///   3. add a [HomeTab] below.
class HomeTab {
  const HomeTab({required this.id, required this.nav, required this.builder, this.badge});

  final String id;
  final AppNavItem nav;
  final WidgetBuilder builder;
  final int Function()? badge;
}

abstract class HomeTabs {
  static const home = 'home';
  static const youtube = 'youtube';
  static const downloads = 'downloads';
  static const videos = 'videos';
  static const music = 'music';

  static final List<HomeTab> all = <HomeTab>[
    HomeTab(
      id: home,
      nav: const AppNavItem(
        label: 'Home',
        icon: Iconsax.home_2_copy,
        activeIcon: Iconsax.home_2,
        color: Color(0xFF9B7BFF),
      ),
      builder: (_) => const HomeHubView(),
    ),
    HomeTab(
      id: youtube,
      nav: const AppNavItem(
        label: 'YouTube',
        icon: Iconsax.youtube_copy,
        activeIcon: Iconsax.youtube,
        color: Color(0xFFFF0033),
      ),
      builder: (_) => const YoutubeView(),
    ),
    HomeTab(
      id: downloads,
      nav: const AppNavItem(
        label: 'Downloads',
        icon: Iconsax.document_download_copy,
        activeIcon: Iconsax.document_download,
        color: Color(0xFF10B981),
      ),
      builder: (_) => const BrandTheme(brand: BrandColors.emerald, child: DownloadsView()),
      badge: () => DownloadService.to.tasks.where((t) => t.isActive).length,
    ),
    HomeTab(
      id: videos,
      nav: const AppNavItem(
        label: 'Videos',
        icon: Iconsax.video_play_copy,
        activeIcon: Iconsax.video_play,
        color: Color(0xFF14B8D4),
      ),
      builder: (_) => const BrandTheme(brand: BrandColors.aqua, child: VideosView()),
    ),
    HomeTab(
      id: music,
      nav: const AppNavItem(
        label: 'Music',
        icon: Iconsax.music_copy,
        activeIcon: Iconsax.music,
        color: Color(0xFFFF5E62),
      ),
      builder: (_) => const BrandTheme(brand: BrandColors.sunset, child: MusicView()),
    ),
  ];

  static int indexOf(String id) => all.indexWhere((t) => t.id == id);
}
