// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../data/models/yt_info.dart';
import 'data_saver.dart';

/// The rules of the YouTube feed's preview: once scrolling stops, the top video fully in view plays muted, like
/// YouTube's own feed, but only on Wi-Fi (never on mobile data or a metered hotspot).
class FeedPreviewRules {
  const FeedPreviewRules._();

  /// How long the feed must stay still before a preview starts (a quick stop between flings plays nothing).
  static const settle = Duration(milliseconds: 700);

  /// Wi-Fi that Android doesn't call metered; a PC counts as unmetered (as the data saver's Auto does).
  static bool allowed({required NetworkKind network, required bool metered, required bool windows}) =>
      windows || (network == NetworkKind.wifi && !metered);

  /// The card to preview: the highest one whose picture is at least 3/4 inside [viewport]; null when none is.
  static T? pick<T>(Iterable<(T, Rect)> pictures, Rect viewport) {
    (T, Rect)? best;
    for (final p in pictures) {
      final r = p.$2;
      if (r.isEmpty) continue;
      final seen = r.intersect(viewport);
      if (seen.isEmpty || seen.height < r.height * 0.75 || seen.width < r.width * 0.75) continue;
      if (best == null || r.top < best.$2.top) best = p;
    }
    return best?.$1;
  }

  /// A small picture is enough under a card: the stream nearest 360p (240p–480p), H.264 first (decoded in
  /// hardware everywhere), video-only or muxed alike (the preview is muted); null when none fits.
  static YtFormat? format(List<YtFormat> formats) {
    final ok = [
      for (final f in formats)
        if (f.hasVideo && f.isDirect && (f.height ?? 0) >= 240 && (f.height ?? 0) <= 480) f,
    ];
    if (ok.isEmpty) return null;
    int rank(YtFormat f) =>
        ((f.height! - 360).abs()) + ((f.vcodec ?? '').startsWith('avc1') ? 0 : 1000) + ((f.fps ?? 30) > 30 ? 50 : 0);
    ok.sort((a, b) => rank(a).compareTo(rank(b)));
    return ok.first;
  }
}
