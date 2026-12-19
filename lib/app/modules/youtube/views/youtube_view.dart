// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:iconsax_flutter/iconsax_flutter.dart';

import '../../../data/providers/youtube/feed_mix.dart';

import '../../../core/theme/brand_colors.dart';
import '../../../core/theme/design_metrics.dart';
import '../../../routes/app_pages.dart';
import '../../../widgets/swipe_tab_view.dart';
import '../../../widgets/app_search_field.dart';
import '../../../widgets/empty_state.dart';
import '../../../widgets/round_icon_button.dart';
import '../../../widgets/top_fade.dart';
import '../controllers/youtube_controller.dart';
import '../controllers/feed_preview_controller.dart';
import 'widgets/feed_preview_view.dart';
import 'widgets/home_sections.dart';
import 'widgets/shorts_shelf.dart';
import 'widgets/video_card.dart';
import 'yt_look.dart';

/// Home: search/paste bar, site shortcuts, download progress and a category feed.
/// Typing a query switches to search results; clearing returns to the feed.
class YoutubeView extends GetView<YoutubeController> {
  const YoutubeView({super.key});

  @override
  Widget build(BuildContext context) {
    return YtLook(
      child: Column(
        children: <Widget>[
          const _TopBar(),
          Expanded(
            child: TopFade(
              child: Stack(
                children: <Widget>[
                  Positioned.fill(
                    child: Obx(() => controller.searching.value ? const _SearchResults() : const _HomeFeed()),
                  ),
                  // Over the feed, not instead of it: the feed keeps its scroll position. Positioned even when
                  // empty: an unpositioned child would size the Stack to nothing.
                  Positioned.fill(
                    child: Obx(
                      () => controller.searchFocused.value
                          ? ValueListenableBuilder<TextEditingValue>(
                              valueListenable: controller.searchText,
                              builder: (context, text, _) => text.text.isEmpty
                                  ? Obx(
                                      () => controller.history.isEmpty
                                          ? const SizedBox.shrink()
                                          : ColoredBox(
                                              color: YtColors.of(context).page,
                                              child: const RecentSearchesList(),
                                            ),
                                    )
                                  // Typing a search, not looking at its results: suggestions, like YouTube.
                                  : text.text.trim() == controller.searchQuery.value
                                  ? const SizedBox.shrink()
                                  : ColoredBox(
                                      color: YtColors.of(context).page,
                                      child: SearchSuggestionsList(typed: text.text),
                                    ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// YouTube's top row: its logo, then search and library; search swaps the row for the search bar (with a paste
/// button: links can be pasted there too), back closes it.
class _TopBar extends GetView<YoutubeController> {
  const _TopBar();

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;
    final bool dark = context.isDark;
    final Color ink = YtColors.of(context).text;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: ColoredBox(
        color: YtColors.of(context).page,
        child: SafeArea(
          bottom: false,
          child: SizedBox(
            height: 56 * scale,
            child: Obx(() {
              if (controller.searchOpen.value || controller.searching.value) {
                return Row(
                  children: <Widget>[
                    IconButton(
                      tooltip: 'Close search',
                      onPressed: controller.closeSearch,
                      icon: Icon(Icons.arrow_back_rounded, color: ink),
                    ),
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(right: 12 * scale),
                        child: AppSearchField(
                          hint: 'Search YouTube or paste a link',
                          controller: controller.searchText,
                          autofocus: !controller.searching.value,
                          onSubmitted: controller.submit,
                          onChanged: (v) {
                            if (v.isEmpty) controller.clearResults();
                            controller.typed(v);
                          },
                          onFocusChange: (f) => controller.searchFocused.value = f,
                          trailing: IconButton(
                            tooltip: 'Paste link',
                            onPressed: controller.pasteFromClipboard,
                            icon: Icon(Iconsax.clipboard_import_copy, color: BrandColors.of(context).primary),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              }
              return Row(
                children: <Widget>[
                  SizedBox(width: 16 * scale),
                  const _Logo(),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Search',
                    onPressed: controller.openSearch,
                    icon: Icon(Icons.search_rounded, color: ink, size: 27 * scale),
                  ),
                  IconButton(
                    tooltip: 'Library',
                    onPressed: () => Get.toNamed<void>(Routes.library),
                    icon: Icon(Icons.video_library_outlined, color: ink, size: 25 * scale),
                  ),
                  SizedBox(width: 4 * scale),
                ],
              );
            }),
          ),
        ),
      ),
    );
  }
}

/// A play button in a red rounded box and "YouTube", the way its app shows its name.
class _Logo extends StatelessWidget {
  const _Logo();

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: 30 * scale,
          height: 21 * scale,
          decoration: BoxDecoration(color: const Color(0xFFFF0033), borderRadius: BorderRadius.circular(6 * scale)),
          child: Icon(Icons.play_arrow_rounded, color: Colors.white, size: 18 * scale),
        ),
        SizedBox(width: 4 * scale),
        Text(
          'YouTube',
          style: TextStyle(
            fontSize: 20 * scale,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.8,
            color: YtColors.of(context).text,
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- home feed

class _HomeFeed extends GetView<YoutubeController> {
  const _HomeFeed();

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;

    int last() => controller.categories.length - 1;
    // Swipe left/right on the feed to move between categories.
    return SwipeToSwitch(
      onNext: () => controller.selectCategory((controller.feedIndex.value + 1).clamp(0, last())),
      onPrevious: () => controller.selectCategory((controller.feedIndex.value - 1).clamp(0, last())),
      child: RefreshIndicator(
        color: BrandColors.of(context).primary,
        onRefresh: () => controller.loadFeed(refresh: true),
        child: NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n.metrics.pixels > n.metrics.maxScrollExtent - 800) {
              controller.loadMoreFeed();
            }
            // YouTube's preview: stops while the feed moves, the top video in view plays once it rests.
            final preview = FeedPreviewController.maybe;
            if (preview != null && n.depth == 0 && n.metrics.axis == Axis.vertical) {
              if (n is ScrollStartNotification) preview.scrollStarted();
              if (n is ScrollEndNotification) {
                final box = context.findRenderObject();
                if (box is RenderBox && box.hasSize) preview.scrollStopped(box.localToGlobal(Offset.zero) & box.size);
              }
            }
            return false;
          },
          child: _PreviewOnLoad(
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              // About two cards past each edge: their pictures are decoded before they scroll in, not as they do.
              scrollCacheExtent: ScrollCacheExtent.pixels(700 * scale),
              slivers: <Widget>[
                SliverToBoxAdapter(child: SizedBox(height: 8 * scale)),
                SliverPersistentHeader(pinned: true, delegate: FeedChipsHeader(scale: scale)),
                // Signed in but shown the general feed: why, and a way back.
                Obx(() {
                  final notice = controller.feedNotice.value;
                  if (notice == null || controller.feedIndex.value != 0) {
                    return const SliverToBoxAdapter(child: SizedBox.shrink());
                  }
                  return SliverToBoxAdapter(
                    child: FeedNoticeCard(notice: notice, onAction: controller.onFeedNotice),
                  );
                }),
                Obx(() {
                  if (controller.feedLoading.value) {
                    return SliverPadding(
                      padding: EdgeInsets.fromLTRB(0, 4 * scale, 0, 24 * scale + context.navInset),
                      sliver: SliverList.separated(
                        itemCount: 3,
                        separatorBuilder: (_, _) => SizedBox(height: 16 * scale),
                        itemBuilder: (_, _) => const VideoSkeleton(),
                      ),
                    );
                  }
                  if (controller.feedError.value != null && controller.feed.isEmpty) {
                    return SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.only(top: 24 * scale),
                        child: EmptyState(
                          icon: Iconsax.cloud_cross_copy,
                          title: "Couldn't load videos",
                          message: controller.feedError.value!,
                          actionLabel: 'Try again',
                          onAction: controller.loadFeed,
                        ),
                      ),
                    );
                  }
                  final items = controller.feed;
                  final shorts = controller.shorts.toList();
                  final shelf = shorts.isNotEmpty && items.isNotEmpty ? 1 : 0;
                  return SliverPadding(
                    // Full width, like YouTube's feed: the pictures run edge to edge.
                    padding: EdgeInsets.fromLTRB(0, 4 * scale, 0, 24 * scale + context.navInset),
                    sliver: SliverList.separated(
                      itemCount: items.length + shelf + (controller.feedLoadingMore.value ? 1 : 0),
                      separatorBuilder: (_, _) => SizedBox(height: 16 * scale),
                      itemBuilder: (_, i) {
                        if (shelf == 1 && i == 1) {
                          // The shelf lays itself out inside the page gutter and runs past it.
                          return Padding(
                            padding: EdgeInsets.symmetric(horizontal: DesignMetrics.gutter * scale),
                            child: ShortsShelf(shorts: shorts, onTap: (j) => controller.openShorts(shorts, j)),
                          );
                        }
                        final at = i > 1 ? i - shelf : i;
                        if (at >= items.length) {
                          return Padding(
                            padding: EdgeInsets.all(12 * scale),
                            child: const Center(child: CircularProgressIndicator()),
                          );
                        }
                        final video = items[at];
                        return VideoCard(
                          video: video,
                          onTap: () => controller.watchFromCard(video),
                          onMore: () => controller.showVideoMenu(video),
                          onPressStart: () => controller.prefetch(video),
                          onPressCancel: () => controller.cancelPrefetch(video),
                          preview: FeedPreviewView(videoId: video.id.value),
                        );
                      },
                    ),
                  );
                }),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The feed just loaded (or changed category): its top video plays without waiting for a scroll, like YouTube's.
class _PreviewOnLoad extends StatefulWidget {
  const _PreviewOnLoad({required this.child});

  final Widget child;

  @override
  State<_PreviewOnLoad> createState() => _PreviewOnLoadState();
}

class _PreviewOnLoadState extends State<_PreviewOnLoad> {
  late final Worker _worker;

  @override
  void initState() {
    super.initState();
    _worker = ever(Get.find<YoutubeController>().feed, (_) => _kick());
    _kick();
  }

  void _kick() => WidgetsBinding.instance.addPostFrameCallback((_) {
    final preview = FeedPreviewController.maybe;
    final box = mounted ? context.findRenderObject() : null;
    if (preview == null || box is! RenderBox || !box.hasSize) return;
    preview.scrollStopped(box.localToGlobal(Offset.zero) & box.size);
  });

  @override
  void dispose() {
    _worker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// ------------------------------------------------------------ search results

class _SearchResults extends GetView<YoutubeController> {
  const _SearchResults();

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;
    final Color ink = YtColors.of(context).text;

    return Column(
      children: <Widget>[
        Padding(
          padding: EdgeInsets.fromLTRB(16 * scale, 12 * scale, 8 * scale, 0),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Obx(
                  () => Text.rich(
                    TextSpan(
                      text: 'Results for ',
                      style: TextStyle(color: YtColors.of(context).soft),
                      children: <InlineSpan>[
                        TextSpan(
                          text: '"${controller.searchQuery.value}"',
                          style: TextStyle(color: ink, fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14 * scale, fontWeight: FontWeight.w500),
                  ),
                ),
              ),
              RoundIconButton(
                icon: Icons.close_rounded,
                size: 36,
                tooltip: 'Back to home',
                onTap: controller.closeSearch,
              ),
            ],
          ),
        ),
        Expanded(
          child: Obx(() {
            if (controller.loading.value) {
              return ListView.separated(
                padding: EdgeInsets.fromLTRB(0, 12 * scale, 0, 24 * scale + context.navInset),
                itemCount: 3,
                separatorBuilder: (_, _) => SizedBox(height: 16 * scale),
                itemBuilder: (_, _) => const VideoSkeleton(),
              );
            }
            if (controller.error.value != null) {
              return EmptyState(
                icon: Iconsax.cloud_cross_copy,
                title: 'Something went wrong',
                message: controller.error.value!,
                actionLabel: 'Try again',
                onAction: () => controller.search(controller.searchQuery.value),
              );
            }
            if (controller.results.isEmpty) {
              return const EmptyState(
                icon: Iconsax.search_zoom_out_copy,
                title: 'No results',
                message: 'Try a different search or paste a link.',
              );
            }
            return NotificationListener<ScrollNotification>(
              onNotification: (n) {
                if (n.metrics.pixels > n.metrics.maxScrollExtent - 600) {
                  controller.loadMore();
                }
                return false;
              },
              child: ListView.separated(
                padding: EdgeInsets.fromLTRB(0, 12 * scale, 0, 24 * scale + context.navInset),
                itemCount: controller.results.length + (controller.loadingMore.value ? 1 : 0),
                separatorBuilder: (_, _) => SizedBox(height: 16 * scale),
                itemBuilder: (_, i) {
                  if (i >= controller.results.length) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final video = controller.results[i];
                  return VideoCard(
                    video: video,
                    onTap: () => controller.watchFromCard(video),
                    onMore: () => controller.showVideoMenu(video),
                    onPressStart: () => controller.prefetch(video),
                    onPressCancel: () => controller.cancelPrefetch(video),
                  );
                },
              ),
            );
          }),
        ),
      ],
    );
  }
}

/// "Your YouTube sign-in expired. Showing popular videos.  [Sign in]"
class FeedNoticeCard extends StatelessWidget {
  const FeedNoticeCard({required this.notice, required this.onAction, super.key});

  final HomeFeedNotice notice;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;
    final bool dark = context.isDark;
    final Color ink = YtColors.of(context).text;
    final Color primary = BrandColors.of(context).primary;
    final signIn = notice.action == HomeFeedAction.signIn;
    return Padding(
      padding: EdgeInsets.fromLTRB(16 * scale, 4 * scale, 16 * scale, 8 * scale),
      child: Container(
        padding: EdgeInsets.fromLTRB(14 * scale, 10 * scale, 6 * scale, 10 * scale),
        decoration: BoxDecoration(
          color: primary.withValues(alpha: dark ? 0.16 : 0.08),
          borderRadius: BorderRadius.circular(14 * scale),
        ),
        child: Row(
          children: <Widget>[
            Icon(signIn ? Iconsax.lock_copy : Iconsax.info_circle_copy, size: 20 * scale, color: primary),
            SizedBox(width: 10 * scale),
            Expanded(
              child: Text(
                notice.message,
                style: TextStyle(fontSize: 13 * scale, height: 1.3, fontWeight: FontWeight.w500, color: ink),
              ),
            ),
            TextButton(
              onPressed: onAction,
              child: Text(
                signIn ? 'Sign in' : 'Retry',
                style: TextStyle(fontSize: 13.5 * scale, fontWeight: FontWeight.w700, color: primary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
