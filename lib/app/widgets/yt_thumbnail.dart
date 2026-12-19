import 'package:cached_network_image/cached_network_image.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'track_artwork.dart';

/// A YouTube video's thumbnail, sharp at the size it is shown: YouTube's pictures are 320×180 (`mqdefault`),
/// 480×360 with black bars (`hqdefault`, 480×270 of picture) and 1280×720 (`hq720`, what YouTube's app shows in
/// its feed; old videos may not have it). A 480 px picture stretched over a 1080 px wide phone screen looked
/// blurry.
abstract final class YtThumbnails {
  /// The pictures to try in order for a box [px] device pixels wide: the smallest that covers it, then smaller
  /// ones when it is missing.
  static List<String> chain(String videoId, double px) {
    String u(String name) => 'https://i.ytimg.com/vi/$videoId/$name.jpg';
    if (px <= 320) return [u('mqdefault'), u('hqdefault')];
    if (px <= 480) return [u('hqdefault'), u('mqdefault')];
    return [u('hq720'), u('hqdefault'), u('mqdefault')];
  }
}

/// [YtThumbnails.chain] for the box it is laid out in, with BoxFit.cover (hqdefault's black bars cropped off).
class YtThumbnail extends StatelessWidget {
  const YtThumbnail({required this.videoId, this.placeholderSize = 160, this.maxDecodeWidth, super.key});

  final String videoId;
  final double placeholderSize;

  /// Decoded no wider than this many pixels (memory per card).
  final int? maxDecodeWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final px = (box.maxWidth.isFinite ? box.maxWidth : MediaQuery.sizeOf(context).width) * dpr;
      var decode = (px / 64).ceil() * 64;
      final max = maxDecodeWidth;
      if (max != null && decode > max) decode = max;
      return _Try(urls: YtThumbnails.chain(videoId, px), decodeWidth: decode, placeholderSize: placeholderSize);
    },
  );
}

class _Try extends StatelessWidget {
  const _Try({required this.urls, required this.decodeWidth, required this.placeholderSize});

  final List<String> urls;
  final int decodeWidth;
  final double placeholderSize;

  @override
  Widget build(BuildContext context) {
    Widget none() => ArtworkPlaceholder(size: placeholderSize, radius: 0, icon: Icons.smart_display_rounded);
    return CachedNetworkImage(
      imageUrl: urls.first,
      fit: BoxFit.cover,
      memCacheWidth: decodeWidth,
      placeholder: (_, _) => none(),
      errorWidget: (_, _, _) => urls.length > 1
          ? _Try(urls: urls.sublist(1), decodeWidth: decodeWidth, placeholderSize: placeholderSize)
          : none(),
    );
  }
}
