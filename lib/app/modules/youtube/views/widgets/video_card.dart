// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import '../../../../core/theme/color_constants.dart';
import '../../../../core/theme/design_metrics.dart';
import '../../../../core/utils/formatters.dart';
import '../../../../widgets/press_start.dart';
import '../../../../widgets/yt_thumbnail.dart';
import '../yt_look.dart';

class VideoCard extends StatelessWidget {
  const VideoCard({
    required this.video,
    required this.onTap,
    this.onMore,
    this.onPressStart,
    this.onPressCancel,
    this.preview,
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

  /// Over the picture (under the duration): the feed's playing preview, when this card has it.
  final Widget? preview;

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;
    final Color ink = YtColors.of(context).text;

    // Like YouTube's feed: the picture edge to edge, then the title, "channel • views • age" and ⋮ under it.
    final card = InkWell(
      onTap: onTap,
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
                ?preview,
                if (video.duration != null)
                  Positioned(
                    right: 8 * scale,
                    bottom: 8 * scale,
                    child: Container(
                      padding: EdgeInsets.symmetric(horizontal: 5 * scale, vertical: 2 * scale),
                      decoration: BoxDecoration(
                        color: ColorConstants.black.withValues(alpha: 0.75),
                        borderRadius: BorderRadius.circular(4 * scale),
                      ),
                      child: Text(
                        Formatters.duration(video.duration),
                        style: TextStyle(
                          fontSize: 12 * scale,
                          fontWeight: FontWeight.w600,
                          color: ColorConstants.white,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(16 * scale, 10 * scale, 0, 14 * scale),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        video.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 15 * scale, height: 1.3, fontWeight: FontWeight.w600, color: ink),
                      ),
                      SizedBox(height: 4 * scale),
                      Text(
                        [
                          video.author,
                          if (video.engagement.viewCount > 0) '${Formatters.compact(video.engagement.viewCount)} views',
                          if (video.uploadDateRaw != null) video.uploadDateRaw!,
                        ].join(' • '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5 * scale, color: YtColors.of(context).soft),
                      ),
                    ],
                  ),
                ),
                if (onMore != null)
                  IconButton(
                    tooltip: 'More',
                    onPressed: onMore,
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.more_vert_rounded, size: 20 * scale, color: ink.withValues(alpha: 0.8)),
                  )
                else
                  SizedBox(width: 16 * scale),
              ],
            ),
          ),
        ],
      ),
    );
    return onPressStart == null ? card : PressStart(onStart: onPressStart!, onCancel: onPressCancel, child: card);
  }
}
