import '../../data/models/yt_info.dart';

/// What a TV's web browser can play.
///
/// TV browsers (Samsung Tizen, LG webOS, Android TV) and laptops all play MP4 with H.264 video and AAC sound;
/// much else depends on the browser: MKV is opened by few, HEVC (H.265) by some TVs only, AC-3/DTS sound
/// often plays silent.
abstract final class TvFormats {
  /// The YouTube format a TV's browser can play: one file with picture and sound together ("muxed", e.g.
  /// itag 18, 360p MP4). YouTube serves HD only as separate video and audio files, which a plain `<video>`
  /// can't put together. MP4 with H.264 + AAC first, then the highest (up to 1080p); null when there is none.
  static YtFormat? youtube(YtInfo info) {
    final muxed = info.formats.where((f) => f.hasVideo && f.hasAudio && f.isDirect).toList();
    if (muxed.isEmpty) return null;
    int rank(YtFormat f) {
      final mp4 = f.ext == 'mp4' ? 0 : 1;
      final h264 = (f.vcodec ?? '').startsWith('avc1') ? 0 : 1;
      return mp4 * 2 + h264;
    }

    muxed.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      if (r != 0) return r;
      int h(YtFormat f) => (f.height ?? 0) > 1080 ? -1 : (f.height ?? 0);
      return h(b).compareTo(h(a));
    });
    return muxed.first;
  }

  /// Why a TV's browser may not play a file with this [extension] and codecs (mpv's names, e.g. "hevc",
  /// "ac3"); null when it almost surely plays (MP4, H.264, AAC).
  static String? note({String? extension, String? videoCodec, String? audioCodec}) {
    final ext = (extension ?? '').toLowerCase();
    final v = (videoCodec ?? '').toLowerCase();
    final a = (audioCodec ?? '').toLowerCase();
    final problems = <String>[];
    if (ext == 'mkv') {
      problems.add('MKV files open in few TV browsers');
    } else if (const {'avi', 'wmv', 'flv', 'mpg', 'mpeg', 'ts', 'm2ts', 'vob', 'rmvb', '3gp'}.contains(ext)) {
      problems.add('${ext.toUpperCase()} files rarely play in TV browsers');
    }
    if (v.contains('hevc') || v.contains('h265') || v.contains('265')) {
      problems.add('HEVC (H.265) video plays only on some TVs');
    } else if (v.contains('av1') || v.contains('av01')) {
      problems.add('AV1 video plays only on newer TVs');
    } else if (const ['mpeg4', 'msmpeg', 'xvid', 'divx', 'wmv', 'mpeg2', 'vc1', 'rv'].any(v.startsWith)) {
      problems.add('this video codec ($videoCodec) rarely plays in browsers');
    }
    if (const ['ac3', 'eac3', 'dts', 'truehd', 'mlp'].any(a.startsWith)) {
      problems.add('${audioCodec!.toUpperCase()} sound may be silent in a browser');
    }
    if (problems.isEmpty) return null;
    final first = problems.first;
    final list = [first[0].toUpperCase() + first.substring(1), ...problems.skip(1)].join('; ');
    return '$list. MP4 (H.264) plays almost everywhere.';
  }
}
