// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import '../../../core/theme/brand_colors.dart';
import '../../../core/theme/color_constants.dart';
import '../../../core/theme/design_metrics.dart';
import '../../../core/utils/formatters.dart';
import '../../../widgets/app_group.dart';
import '../../../widgets/option_sheet.dart';
import '../../youtube/controllers/youtube_controller.dart';
import '../../youtube/views/widgets/video_row.dart';
import '../controllers/watch_details_controller.dart';
import 'description_sheet.dart';

/// Under the player while the phone is upright: the video's details, its channel, comments and Up next.
class WatchDetails extends StatefulWidget {
  const WatchDetails({required this.videoId, super.key});

  final String videoId;

  @override
  State<WatchDetails> createState() => _WatchDetailsState();
}

class _WatchDetailsState extends State<WatchDetails> {
  // Lives as long as the video session (VideoSessionService frees it), not this panel: full screen and back, or
  // minimize and back, would otherwise load everything again (YouTube rate-limits that) and lose opened comments.
  late final WatchDetailsController c = Get.isRegistered<WatchDetailsController>(tag: widget.videoId)
      ? Get.find<WatchDetailsController>(tag: widget.videoId)
      // permanent: GetX would otherwise delete it with the player screen that created it (minimize closes that).
      : Get.put(
          WatchDetailsController(widget.videoId, Get.find<YoutubeController>().watchSource),
          tag: widget.videoId,
          permanent: true,
        );

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;
    final bool dark = context.isDark;
    final Color ink = ColorConstants.textOn(dark);
    final yt = Get.find<YoutubeController>();

    return ColoredBox(
      color: ColorConstants.pageOn(dark),
      child: Obx(() {
        if (c.loading.value) return const Center(child: CircularProgressIndicator());
        final v = c.video.value;
        if (v == null) {
          return Center(
            child: Padding(
              padding: EdgeInsets.all(24 * scale),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    c.error.value ?? "Couldn't load this video's details.",
                    textAlign: TextAlign.center,
                    style: TextStyle(color: ink),
                  ),
                  TextButton(onPressed: c.load, child: const Text('Try again')),
                ],
              ),
            ),
          );
        }
        // A video's own page gives "raw" as an ISO timestamp; only feed and Up next items have "2 days ago" there.
        final when = v.uploadDate == null ? v.uploadDateRaw : Formatters.ago(v.uploadDate!);
        final channel = c.channel.value;
        final likes = v.engagement.likeCount;
        final soft = ink.withValues(alpha: 0.6);
        return ListView(
          padding: EdgeInsets.only(bottom: 24 * scale + MediaQuery.paddingOf(context).bottom),
          children: <Widget>[
            // Like YouTube: the title, one line of channel / views / likes / age, and "more" for the description.
            InkWell(
              onTap: () => showDescriptionSheet(c, v),
              child: Padding(
                padding: EdgeInsets.fromLTRB(16 * scale, 14 * scale, 16 * scale, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      v.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 17 * scale, height: 1.3, fontWeight: FontWeight.w800, color: ink),
                    ),
                    SizedBox(height: 6 * scale),
                    Text.rich(
                      TextSpan(
                        children: <InlineSpan>[
                          TextSpan(
                            text: v.author,
                            style: TextStyle(fontWeight: FontWeight.w700, color: ink.withValues(alpha: 0.9)),
                          ),
                          for (final bit in [
                            '${Formatters.compact(v.engagement.viewCount)} views',
                            if (likes != null && likes > 0) '${Formatters.compact(likes)} likes',
                            ?when,
                          ])
                            TextSpan(text: '   $bit'),
                          TextSpan(
                            text: '   more',
                            style: TextStyle(fontWeight: FontWeight.w700, color: ink),
                          ),
                        ],
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5 * scale, fontWeight: FontWeight.w500, color: soft),
                    ),
                  ],
                ),
              ),
            ),
            // The channel's picture, Download where YouTube has Subscribe, then round buttons.
            Padding(
              padding: EdgeInsets.fromLTRB(16 * scale, 12 * scale, 8 * scale, 0),
              child: Row(
                children: <Widget>[
                  Tooltip(
                    message: v.author,
                    child: InkResponse(
                      onTap: () => yt.openChannel(v, fromPlayer: true),
                      child: ChannelAvatar(name: v.author, logoUrl: channel?.logoUrl, size: 38),
                    ),
                  ),
                  SizedBox(width: 10 * scale),
                  // A narrow phone or large text shrinks the pill rather than pushing the buttons off the edge.
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: SizedBox(
                          height: 38 * scale,
                          child: _Pill(
                            icon: Icons.download_rounded,
                            label: 'Download',
                            primary: true,
                            onTap: () => yt.openVideo(v.id.value, known: v),
                          ),
                        ),
                      ),
                    ),
                  ),
                  _RoundButton(
                    icon: yt.isSaved(v) ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
                    tooltip: yt.isSaved(v) ? 'Saved' : 'Save',
                    onTap: () => yt.toggleWatchLater(v),
                  ),
                  _RoundButton(icon: Icons.share_outlined, tooltip: 'Share', onTap: () => yt.shareVideo(v)),
                  _RoundButton(icon: Icons.link_rounded, tooltip: 'Copy link', onTap: () => yt.copyLink(v)),
                ],
              ),
            ),
            // Comments arrive later and in pages (from the sheet): only this card follows them, not the whole page.
            Obx(() {
              if (c.commentsOff.value) {
                return Padding(
                  padding: EdgeInsets.fromLTRB(16 * scale, 14 * scale, 16 * scale, 0),
                  child: Text(
                    'Comments are turned off.',
                    style: TextStyle(fontSize: 13 * scale, color: ink.withValues(alpha: 0.6)),
                  ),
                );
              }
              if (c.comments.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: EdgeInsets.fromLTRB(16 * scale, 14 * scale, 16 * scale, 0),
                child: Material(
                  color: ColorConstants.groupOn(dark),
                  borderRadius: BorderRadius.circular(14 * scale),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14 * scale),
                    onTap: () => showCommentsSheet(c),
                    child: Padding(
                      padding: EdgeInsets.all(12 * scale),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text.rich(
                            TextSpan(
                              children: <InlineSpan>[
                                const TextSpan(text: 'Comments  '),
                                TextSpan(
                                  text: Formatters.compact(c.commentCount.value),
                                  style: TextStyle(fontWeight: FontWeight.w500, color: ink.withValues(alpha: 0.6)),
                                ),
                              ],
                            ),
                            style: TextStyle(fontSize: 14 * scale, fontWeight: FontWeight.w700, color: ink),
                          ),
                          SizedBox(height: 8 * scale),
                          Row(
                            children: <Widget>[
                              _Letter(name: c.comments.first.author, size: 24),
                              SizedBox(width: 10 * scale),
                              Expanded(
                                child: Text(
                                  c.comments.first.text,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 13 * scale, color: ink),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }),
            if (c.related.isNotEmpty) ...<Widget>[
              const SectionTitle('Up next'),
              for (final r in c.related)
                VideoRow(
                  video: r,
                  onTap: () => yt.watchInPlace(r, from: v),
                  onPressStart: () => yt.prefetch(r),
                  onPressCancel: () => yt.cancelPrefetch(r),
                ),
            ],
          ],
        );
      }),
    );
  }
}

void showCommentsSheet(WatchDetailsController c) => Get.bottomSheet<void>(
  Builder(
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
      child: AppSheet(
        title: 'Comments',
        child: NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n.metrics.pixels > n.metrics.maxScrollExtent - 400) c.loadMoreComments();
            return false;
          },
          child: Obx(() {
            final more = c.loadingMoreComments.value;
            return ListView.separated(
              itemCount: c.comments.length + (more ? 1 : 0),
              separatorBuilder: (_, _) => SizedBox(height: 14 * context.scale),
              itemBuilder: (_, i) {
                if (i >= c.comments.length) return const Center(child: CircularProgressIndicator());
                final comment = c.comments[i];
                // Rows are built during layout, after the list's Obx ran: each row watches its own replies.
                return Obx(() {
                  final replies = c.replies[comment];
                  return Column(
                    children: <Widget>[
                      _CommentTile(
                        comment: comment,
                        onReplies: replies == null ? () => c.loadReplies(comment) : null,
                        loadingReplies: c.loadingReplies.contains(comment),
                      ),
                      for (final r in replies ?? const <Comment>[])
                        Padding(
                          padding: EdgeInsets.only(left: 44 * context.scale, top: 12 * context.scale),
                          child: _CommentTile(comment: r),
                        ),
                    ],
                  );
                });
              },
            );
          }),
        ),
      ),
    ),
  ),
  isScrollControlled: true,
);

class _CommentTile extends StatelessWidget {
  const _CommentTile({required this.comment, this.onReplies, this.loadingReplies = false});

  final Comment comment;
  final VoidCallback? onReplies;
  final bool loadingReplies;

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;
    final Color ink = ColorConstants.textOn(context.isDark);
    final Color soft = ink.withValues(alpha: 0.6);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _Letter(name: comment.author, size: 32),
        SizedBox(width: 12 * scale),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '${comment.author} · ${comment.publishedTime}',
                style: TextStyle(fontSize: 12 * scale, color: soft),
              ),
              SizedBox(height: 3 * scale),
              Text(
                comment.text,
                style: TextStyle(fontSize: 14 * scale, height: 1.4, color: ink),
              ),
              SizedBox(height: 6 * scale),
              Row(
                children: <Widget>[
                  Icon(Icons.thumb_up_alt_outlined, size: 15 * scale, color: soft),
                  SizedBox(width: 5 * scale),
                  Text(
                    comment.likeCount > 0 ? Formatters.compact(comment.likeCount) : '',
                    style: TextStyle(fontSize: 12 * scale, color: soft),
                  ),
                  if (comment.replyCount > 0 && onReplies != null) ...<Widget>[
                    SizedBox(width: 8 * scale),
                    loadingReplies
                        ? SizedBox.square(dimension: 16 * scale, child: const CircularProgressIndicator(strokeWidth: 2))
                        : TextButton(
                            onPressed: onReplies,
                            child: Text(
                              '${comment.replyCount} ${comment.replyCount == 1 ? 'reply' : 'replies'}',
                              style: TextStyle(
                                fontSize: 12 * scale,
                                fontWeight: FontWeight.w700,
                                color: BrandColors.of(context).primary,
                              ),
                            ),
                          ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.tooltip, required this.onTap});

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onTap,
    iconSize: 24 * context.scale,
    visualDensity: VisualDensity.compact,
    color: ColorConstants.textOn(context.isDark),
    icon: Icon(icon),
  );
}

class _Pill extends StatelessWidget {
  const _Pill({required this.icon, required this.label, required this.onTap, this.primary = false});

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;
    final bool dark = context.isDark;
    final Color fg = primary ? ColorConstants.white : ColorConstants.textOn(dark);
    final BorderRadius radius = BorderRadius.circular(20 * scale);
    return Padding(
      padding: EdgeInsets.only(right: 8 * scale),
      child: Material(
        color: primary ? ColorConstants.transparent : ColorConstants.groupOn(dark),
        borderRadius: radius,
        child: Ink(
          decoration: primary
              ? BoxDecoration(gradient: BrandColors.of(context).pillGradient, borderRadius: radius)
              : null,
          child: InkWell(
            borderRadius: radius,
            onTap: onTap,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 14 * scale),
              child: Row(
                children: <Widget>[
                  Icon(icon, size: 18 * scale, color: fg),
                  SizedBox(width: 6 * scale),
                  Text(
                    label,
                    style: TextStyle(fontSize: 13 * scale, fontWeight: FontWeight.w700, color: fg),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Letter extends StatelessWidget {
  const _Letter({required this.name, required this.size});

  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final double s = size * context.scale;
    final String letter = name.replaceFirst('@', '').trim();
    return Container(
      width: s,
      height: s,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: BrandColors.of(context).primary.withValues(alpha: 0.18), shape: BoxShape.circle),
      child: Text(
        letter.isEmpty ? '?' : letter.characters.first.toUpperCase(),
        style: TextStyle(fontSize: s * 0.45, fontWeight: FontWeight.w800, color: BrandColors.of(context).primary),
      ),
    );
  }
}
