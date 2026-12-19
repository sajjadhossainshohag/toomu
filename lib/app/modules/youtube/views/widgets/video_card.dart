
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import '../../../../core/theme/color_constants.dart';
import '../../../../core/theme/design_metrics.dart';
import '../../../../core/utils/formatters.dart';
import '../../../../widgets/press_start.dart';
import '../../../../widgets/yt_thumbnail.dart';

class VideoCard extends StatelessWidget {
  const VideoCard({
    required this.video,
    required this.onTap,
    this.onMore,
    this.onPressStart,
    this.onPressCancel,
    super.key,
  });

  final Video video;

  /// The card: watch it (no ads).
  final VoidCallback onTap;

  /// ⋮: Download, Share, Copy link.
  final VoidCallback? onMore;

  /// A finger rests on the card (likely a tap): start looking the video up. [onPressCancel]: it scrolled instead.
  final VoidCallback? onPressStart;
  final VoidCallback? onPressCancel;

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;
    final bool dark = context.isDark;
    final Color ink = ColorConstants.textOn(dark);

    final card = GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: ColorConstants.groupOn(dark),
          borderRadius: BorderRadius.circular(16 * scale),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  // The 1280 px picture, decoded at the card's width up to 1088 px (~4.7 MB at most; 720 px
                  // looked soft across a 1080 px screen).
                  YtThumbnail(videoId: video.id.value, placeholderSize: 375, maxDecodeWidth: 1088),
                  if (video.duration != null)
                    Positioned(
                      right: 10 * scale,
                      bottom: 10 * scale,
                      child: Container(
                        padding: EdgeInsets.symmetric(horizontal: 8 * scale, vertical: 3 * scale),
                        decoration: BoxDecoration(
                          color: ColorConstants.black.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(8 * scale),
                        ),
                        child: Text(
                          Formatters.duration(video.duration),
                          style: TextStyle(
                            fontSize: 11 * scale,
                            fontWeight: FontWeight.w700,
                            color: ColorConstants.white,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(14 * scale, 12 * scale, 10 * scale, 12 * scale),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          video.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14 * scale,
                            height: 1.3,
                            fontWeight: FontWeight.w700,
                            color: ink,
                          ),
                        ),
                        SizedBox(height: 4 * scale),
                        Text(
                          [
                            video.author,
                            if (video.engagement.viewCount > 0)
                              '${Formatters.compact(video.engagement.viewCount)} views',
                            if (video.uploadDateRaw != null) video.uploadDateRaw!,
                          ].join(' • '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12 * scale,
                            fontWeight: FontWeight.w500,
                            color: ink.withValues(alpha: 0.6),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (onMore != null)
                    IconButton(
                      tooltip: 'More',
                      onPressed: onMore,
                      icon: Icon(Icons.more_vert_rounded, color: ink.withValues(alpha: 0.7)),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    return onPressStart == null ? card : PressStart(onStart: onPressStart!, onCancel: onPressCancel, child: card);
  }
}
