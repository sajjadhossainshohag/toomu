import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/gestures.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import '../../../core/theme/brand_colors.dart';
import '../../../core/theme/color_constants.dart';
import '../../../core/theme/design_metrics.dart';
import '../../../core/utils/description_parts.dart';
import '../../../core/utils/formatters.dart';
import '../../../routes/app_pages.dart';
import '../../../widgets/option_sheet.dart';
import '../../youtube/controllers/youtube_controller.dart';
import '../controllers/video_playback_controller.dart';
import '../controllers/watch_details_controller.dart';

/// "more" under the title, like YouTube: the title, likes / views / date, the description with blue links,
/// timestamps that seek and cards for linked YouTube videos, and the channel.
Future<void> showDescriptionSheet(WatchDetailsController c, Video v) {
  final parts = DescriptionParts.parse(v.description.trim(), duration: v.duration, selfId: v.id.value);
  unawaited(
    c.loadLinked([
      for (final p in parts)
        if (p is DescriptionVideo) p.videoId,
    ]),
  );
  final yt = Get.find<YoutubeController>();
  return Get.bottomSheet<void>(
    Builder(
      builder: (context) {
        final scale = context.scale;
        final ink = ColorConstants.textOn(context.isDark);
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
          child: AppSheet(
            title: 'Description',
            trailing: IconButton(
              tooltip: 'Close',
              icon: const Icon(Icons.close_rounded),
              onPressed: () => Get.back<void>(),
            ),
            child: ListView(
              shrinkWrap: true,
              children: <Widget>[
                Text(
                  v.title,
                  style: TextStyle(fontSize: 17 * scale, height: 1.3, fontWeight: FontWeight.w800, color: ink),
                ),
                SizedBox(height: 14 * scale),
                _Stats(video: v),
                SizedBox(height: 14 * scale),
                if (parts.isNotEmpty)
                  Obx(
                    () => DescriptionBody(
                      parts: parts,
                      linked: Map.of(c.linked),
                      onSeek: (d) {
                        Get.back<void>();
                        if (Get.isRegistered<VideoPlaybackController>()) {
                          Get.find<VideoPlaybackController>().seekTo(d);
                        }
                      },
                      onLink: (url) {
                        Get.back<void>();
                        unawaited(Get.toNamed<void>(Routes.browser, arguments: url));
                      },
                      onVideo: (id) async {
                        final next = await c.linkedVideo(id);
                        if (next == null) return;
                        Get.back<void>();
                        unawaited(yt.watchInPlace(next, from: v));
                      },
                    ),
                  ),
                SizedBox(height: 16 * scale),
                _ChannelRow(c: c, v: v),
              ],
            ),
          ),
        );
      },
    ),
    isScrollControlled: true,
  );
}

/// YouTube's three figures: likes, views, and when.
class _Stats extends StatelessWidget {
  const _Stats({required this.video});

  final Video video;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final ink = ColorConstants.textOn(context.isDark);
    final likes = video.engagement.likeCount;
    final date = video.uploadDate;
    final cells = <(String, String)>[
      if (likes != null && likes > 0) (Formatters.compact(likes), 'Likes'),
      (Formatters.compact(video.engagement.viewCount), 'Views'),
      if (date != null)
        (Formatters.ago(date), 'Uploaded')
      else if (video.uploadDateRaw != null)
        (video.uploadDateRaw!, 'Uploaded'),
    ];
    return Row(
      children: <Widget>[
        for (final (value, label) in cells)
          Expanded(
            child: Column(
              children: <Widget>[
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 17 * scale, fontWeight: FontWeight.w800, color: ink),
                ),
                Text(
                  label,
                  style: TextStyle(fontSize: 12 * scale, color: ink.withValues(alpha: 0.6)),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _ChannelRow extends StatelessWidget {
  const _ChannelRow({required this.c, required this.v});

  final WatchDetailsController c;
  final Video v;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final ink = ColorConstants.textOn(context.isDark);
    final channel = c.channel.value;
    return InkWell(
      borderRadius: BorderRadius.circular(12 * scale),
      onTap: () {
        Get.back<void>();
        unawaited(Get.find<YoutubeController>().openChannel(v, fromPlayer: true));
      },
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: 8 * scale),
        child: Row(
          children: <Widget>[
            ChannelAvatar(name: v.author, logoUrl: channel?.logoUrl, size: 40),
            SizedBox(width: 12 * scale),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    v.author,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14.5 * scale, fontWeight: FontWeight.w700, color: ink),
                  ),
                  if (channel?.subscribersCount != null)
                    Text(
                      '${Formatters.compact(channel!.subscribersCount!)} subscribers',
                      style: TextStyle(fontSize: 12 * scale, color: ink.withValues(alpha: 0.6)),
                    ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: ink.withValues(alpha: 0.4)),
          ],
        ),
      ),
    );
  }
}

/// A channel's round picture, or its first letter while there is none.
class ChannelAvatar extends StatelessWidget {
  const ChannelAvatar({required this.name, required this.logoUrl, required this.size, super.key});

  final String name;
  final String? logoUrl;
  final double size;

  @override
  Widget build(BuildContext context) {
    final s = size * context.scale;
    final url = logoUrl;
    final letter = Container(
      alignment: Alignment.center,
      color: BrandColors.of(context).primary.withValues(alpha: 0.18),
      child: Text(
        name.replaceFirst('@', '').trim().characters.firstOrNull?.toUpperCase() ?? '?',
        style: TextStyle(fontSize: s * 0.45, fontWeight: FontWeight.w800, color: BrandColors.of(context).primary),
      ),
    );
    return ClipOval(
      child: SizedBox.square(
        dimension: s,
        child: url == null || url.isEmpty
            ? letter
            : CachedNetworkImage(
                imageUrl: url,
                fit: BoxFit.cover,
                memCacheWidth: (s * MediaQuery.devicePixelRatioOf(context)).round(),
                errorWidget: (_, _, _) => letter,
              ),
      ),
    );
  }
}

/// The description itself: text you can select, blue links and timestamps, and a card per linked video.
class DescriptionBody extends StatefulWidget {
  const DescriptionBody({
    required this.parts,
    required this.onSeek,
    required this.onLink,
    required this.onVideo,
    this.linked = const {},
    super.key,
  });

  final List<DescriptionPart> parts;
  final Map<String, Video> linked;
  final ValueChanged<Duration> onSeek;
  final ValueChanged<String> onLink;
  final ValueChanged<String> onVideo;

  @override
  State<DescriptionBody> createState() => _DescriptionBodyState();
}

class _DescriptionBodyState extends State<DescriptionBody> {
  final _recognizers = <TapGestureRecognizer>[];

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  TapGestureRecognizer _tap(VoidCallback onTap) {
    final r = TapGestureRecognizer()..onTap = onTap;
    _recognizers.add(r);
    return r;
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();
    final scale = context.scale;
    final ink = ColorConstants.textOn(context.isDark);
    final blue = context.isDark ? const Color(0xFF3EA6FF) : const Color(0xFF065FD4);
    final style = TextStyle(fontSize: 14 * scale, height: 1.45, color: ink);
    final blocks = <Widget>[];
    var spans = <InlineSpan>[];

    void flush({bool beforeCard = false}) {
      // The line break next to a card is the card's own: no empty line around it.
      if (beforeCard && spans.isNotEmpty && spans.last is TextSpan) {
        final last = spans.removeLast() as TextSpan;
        final text = last.text!.replaceFirst(RegExp(r'[ \t]*\n?[ \t]*$'), '');
        if (text.isNotEmpty) spans.add(TextSpan(text: text));
      }
      if (spans.isNotEmpty) blocks.add(Text.rich(TextSpan(children: spans), style: style));
      spans = <InlineSpan>[];
    }

    var afterCard = false;
    for (final p in widget.parts) {
      switch (p) {
        case DescriptionText(:final text):
          final t = afterCard ? text.replaceFirst(RegExp(r'^[ \t]*\n'), '') : text;
          if (t.isNotEmpty) spans.add(TextSpan(text: t));
        case DescriptionLink(:final url, :final label):
          spans.add(
            TextSpan(
              text: label,
              style: TextStyle(color: blue),
              recognizer: _tap(() => widget.onLink(url)),
            ),
          );
        case DescriptionTime(:final at, :final label):
          spans.add(
            TextSpan(
              text: label,
              style: TextStyle(color: blue),
              recognizer: _tap(() => widget.onSeek(at)),
            ),
          );
        case DescriptionVideo(:final videoId):
          flush(beforeCard: true);
          blocks.add(
            Padding(
              padding: EdgeInsets.symmetric(vertical: 8 * scale),
              child: LinkedVideoCard(
                videoId: videoId,
                video: widget.linked[videoId],
                onTap: () => widget.onVideo(videoId),
              ),
            ),
          );
      }
      afterCard = p is DescriptionVideo;
    }
    flush();
    return SelectionArea(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: blocks),
    );
  }
}

/// A linked YouTube video, as YouTube's description shows one: thumbnail, title, "YouTube • channel • when".
class LinkedVideoCard extends StatelessWidget {
  const LinkedVideoCard({required this.videoId, required this.onTap, this.video, super.key});

  final String videoId;
  final Video? video;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final dark = context.isDark;
    final ink = ColorConstants.textOn(dark);
    final v = video;
    final when = v?.uploadDate == null ? null : Formatters.ago(v!.uploadDate!);
    final thumbWidth = 104 * scale;
    return Material(
      color: ColorConstants.groupOn(dark),
      borderRadius: BorderRadius.circular(14 * scale),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.all(10 * scale),
          child: Row(
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(8 * scale),
                child: SizedBox(
                  width: thumbWidth,
                  height: thumbWidth * 9 / 16,
                  child: CachedNetworkImage(
                    imageUrl: 'https://i.ytimg.com/vi/$videoId/mqdefault.jpg',
                    fit: BoxFit.cover,
                    memCacheWidth: (thumbWidth * MediaQuery.devicePixelRatioOf(context)).round(),
                    errorWidget: (_, _, _) => ColoredBox(color: ink.withValues(alpha: 0.08)),
                  ),
                ),
              ),
              SizedBox(width: 12 * scale),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      v?.title ?? 'YouTube video',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14.5 * scale, fontWeight: FontWeight.w600, color: ink),
                    ),
                    SizedBox(height: 2 * scale),
                    Text(
                      ['YouTube', ?v?.author, ?when].join(' • '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5 * scale, color: ink.withValues(alpha: 0.6)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
