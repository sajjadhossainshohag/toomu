import '../../data/models/video_item.dart';

/// Zero-copy video (Android, a test behind Settings → Diagnostics): the phone's decoder draws each frame straight
/// into the video surface Flutter shows (mpv's `vo=mediacodec_embed` with `hwdec=mediacodec`, as YouTube's own
/// player and Flutter's video_player do), instead of mpv copying it out of the decoder (`mediacodec-copy`),
/// uploading it and drawing it again with its GPU renderer. Saves memory traffic and GPU work on every frame.
///
/// mpv then draws nothing itself: no filters, no on-screen display, no subtitles (the app shows none through mpv:
/// captions are Flutter's SubtitleView, zoom and aspect are Flutter's), no rotation from a file's metadata, no
/// tone mapping of HDR. So only YouTube streams in standard range: never rotated, never in the private folder.
abstract final class ZeroCopy {
  static const output = 'mediacodec_embed';
  static const hwdec = 'mediacodec';

  /// mpv's usual output (its GPU renderer).
  static const copyOutput = 'gpu';

  static bool use({
    required bool android,
    required bool allowed,
    required bool private,
    required bool inPip,
    required VideoItem item,
  }) =>
      android && allowed && !private && !inPip && item.youtubeId != null && standardRange(item);

  /// The stream is 8-bit standard range and decoded by the phone for sure: H.264 (YouTube's HDR is VP9 profile 2
  /// or AV1), or a VP9 the data saver picked (it only trades into standard range ones the phone decodes in
  /// hardware). AV1 stays on the copy path: phones list AV1 decoders that mpv then runs on the CPU, and a
  /// zero-copy output can't show a frame decoded on the CPU.
  static bool standardRange(VideoItem item) {
    final q = item.currentQuality;
    if (q == null) return false;
    return q.codec == 'H.264' || (q.codec == 'VP9' && q.plain != null);
  }
}
