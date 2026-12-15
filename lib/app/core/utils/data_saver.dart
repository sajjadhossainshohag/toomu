import 'dart:math' as math;
import 'dart:ui' show Size;

/// Smart data saver: when it is on, what the player streams (DataSaverService applies these rules).
enum DataSaverMode {
  auto('Auto', 'On when the network is metered (mobile data, a hotspot)'),
  always('Always', 'On on every network'),
  off('Off', 'Never');

  const DataSaverMode(this.label, this.description);

  final String label;
  final String description;

  static DataSaverMode parse(String? name) =>
      DataSaverMode.values.firstWhere((m) => m.name == name, orElse: () => DataSaverMode.auto);
}

/// The network the data went over, for the data meter.
enum NetworkKind {
  mobile('Mobile data'),
  wifi('Wi-Fi'),
  other('Other');

  const NetworkKind(this.label);

  final String label;

  static NetworkKind parse(String? name) =>
      NetworkKind.values.firstWhere((k) => k.name == name, orElse: () => NetworkKind.other);
}

enum VideoCodec { h264, vp9, av1, other }

/// The video decoders the phone has in hardware (Android's MediaCodecList, `toomu/data_saver`).
class HardwareDecoders {
  const HardwareDecoders({required this.av1, required this.vp9, required this.h264});

  /// Nothing asked yet (or Windows): only H.264, which every phone decodes in hardware.
  static const unknown = HardwareDecoders(av1: false, vp9: false, h264: true);

  final bool av1;
  final bool vp9;
  final bool h264;

  /// The same, with [codec] found not to decode in hardware after all.
  HardwareDecoders without(VideoCodec codec) =>
      HardwareDecoders(av1: av1 && codec != VideoCodec.av1, vp9: vp9 && codec != VideoCodec.vp9, h264: h264);

  Map<String, Object> toJson() => {'av1': av1, 'vp9': vp9, 'avc': h264};

  factory HardwareDecoders.fromJson(Map<dynamic, dynamic> j) =>
      HardwareDecoders(av1: j['av1'] == true, vp9: j['vp9'] == true, h264: j['avc'] != false);

  @override
  bool operator ==(Object other) =>
      other is HardwareDecoders && other.av1 == av1 && other.vp9 == vp9 && other.h264 == h264;

  @override
  int get hashCode => Object.hash(av1, vp9, h264);
}

/// One video stream of a quality class, as the saver compares them.
typedef SaverCandidate = ({String? vcodec, double? fps, int? bitrate});

/// The bytes the saver saved, by what saved them.
typedef SavedBytes = ({int codec, int resolution, int audioOnly});

/// Pure rules of the data saver (unit-tested; DataSaverService does the I/O).
abstract final class DataSaver {
  /// Auto is on while the network is metered; Windows counts as unmetered (no reliable signal), so there
  /// only Always turns it on.
  static bool active(DataSaverMode mode, {required bool metered, required bool windows}) => switch (mode) {
        DataSaverMode.always => true,
        DataSaverMode.off => false,
        DataSaverMode.auto => metered && !windows,
      };

  static VideoCodec codecOf(String? vcodec) {
    final c = vcodec ?? '';
    if (c.startsWith('avc1')) return VideoCodec.h264;
    if (c.startsWith('vp9') || c.startsWith('vp09')) return VideoCodec.vp9;
    if (c.startsWith('av01')) return VideoCodec.av1;
    return VideoCodec.other;
  }

  /// 8-bit, standard dynamic range: the same picture as the H.264 stream. YouTube's HDR copies (VP9 profile 2,
  /// 10-bit AV1) would look different on most phones, so the saver never trades into them.
  static bool isStandardRange(String? vcodec) {
    final c = vcodec ?? '';
    switch (codecOf(c)) {
      case VideoCodec.h264:
        return true;
      case VideoCodec.vp9:
        return c == 'vp9' || c.startsWith('vp09.00');
      case VideoCodec.av1:
        final parts = c.split('.');
        return parts.length < 4 || parts[3] == '08';
      case VideoCodec.other:
        return false;
    }
  }

  /// Codecs the saver may play, best first (smallest file for the same picture). Only ones the phone decodes
  /// in hardware: AV1 decoded on the CPU heats the phone. After the phone's decoder crashed (videos decode on
  /// the CPU on that system build) never AV1, and on a low-end phone only H.264. Windows: VP9 and H.264 (its
  /// AV1 support isn't known cheaply).
  static List<VideoCodec> codecOrder({
    required HardwareDecoders hw,
    required bool hardwareDecoding,
    required bool windows,
    required bool lowEnd,
  }) {
    if (windows) return const [VideoCodec.vp9, VideoCodec.h264];
    if (!hardwareDecoding) return lowEnd ? const [VideoCodec.h264] : const [VideoCodec.vp9, VideoCodec.h264];
    return [if (hw.av1) VideoCodec.av1, if (hw.vp9) VideoCodec.vp9, VideoCodec.h264];
  }

  /// Which of [group] (the streams of one quality class) the saver plays instead of [plain] (the app's usual
  /// pick): the same frame rate, standard range and a codec in [order]; the smallest when every candidate's
  /// bitrate is known, else the first codec in [order]. [plain] itself when nothing qualifies.
  static int choose(List<SaverCandidate> group, int plain, List<VideoCodec> order) {
    final base = group[plain];
    final fps = (base.fps ?? 0).round();
    final ok = <int>[
      for (var i = 0; i < group.length; i++)
        if ((group[i].fps ?? 0).round() == fps &&
            isStandardRange(group[i].vcodec) &&
            order.contains(codecOf(group[i].vcodec)))
          i,
    ];
    if (ok.isEmpty) return plain;
    if (!ok.contains(plain) && isStandardRange(base.vcodec) && order.contains(codecOf(base.vcodec))) ok.add(plain);
    final known = ok.every((i) => (group[i].bitrate ?? 0) > 0);
    ok.sort((a, b) {
      if (known) {
        final c = group[a].bitrate!.compareTo(group[b].bitrate!);
        if (c != 0) return c;
      }
      return order.indexOf(codecOf(group[a].vcodec)).compareTo(order.indexOf(codecOf(group[b].vcodec)));
    });
    // A bigger file is never a saving, whatever its codec.
    final best = ok.first;
    final pb = base.bitrate, bb = group[best].bitrate;
    if (pb != null && bb != null && bb >= pb) return plain;
    return best;
  }

  /// Average bitrate (bit/s) of a stream: its size (or the link's `clen`) over the video's length, else the
  /// declared bitrate. Null when unknown.
  static int? bitrateOf({int? filesize, String? url, double? tbrKbps, Duration? duration}) {
    final bytes = filesize ?? int.tryParse(Uri.tryParse(url ?? '')?.queryParameters['clen'] ?? '');
    final secs = (duration?.inMilliseconds ?? 0) / 1000;
    if (bytes != null && bytes > 0 && secs > 0) return (bytes * 8 / secs).round();
    if (tbrKbps != null && tbrKbps > 0) return (tbrKbps * 1000).round();
    return null;
  }

  // ------------------------------------------------------------------ read-ahead

  /// Read-ahead while the saver is on: about 40 s, so a video left (or skipped) early wastes at most that much.
  static const saverReadAheadSecs = 40;

  /// mpv's read-ahead options. Off: mpv's own (cache-secs very high, 1000 hours, so the byte limit decides;
  /// demuxer-readahead-secs 1) with media_kit's buffer size (VideoSessionService's bufferSize) as that limit. On: [saverReadAheadSecs] with a byte cap.
  static Map<String, String> mpvReadAhead({required bool saver, required bool lowEnd}) => saver
      ? {
          'cache-secs': '$saverReadAheadSecs',
          'demuxer-readahead-secs': '$saverReadAheadSecs',
          'demuxer-max-bytes': '${lowEnd ? 12 << 20 : 24 << 20}',
        }
      : {
          'cache-secs': '3600000',
          'demuxer-readahead-secs': '1',
          'demuxer-max-bytes': '${lowEnd ? 16 << 20 : 32 << 20}',
        };

  // ------------------------------------------------------------------ resolution

  /// The shorter side (in the quality-class sense: a wide video by its 16:9 height) of the picture a video of
  /// [videoAspect] shows at inside a [viewPx] box (physical pixels, fitted inside like BoxFit.contain).
  static int shownSide(Size viewPx, double videoAspect) {
    if (viewPx.isEmpty || videoAspect <= 0) return 0;
    final boxAspect = viewPx.width / viewPx.height;
    final w = videoAspect > boxAspect ? viewPx.width : viewPx.height * videoAspect;
    final h = videoAspect > boxAspect ? viewPx.width / videoAspect : viewPx.height;
    final side = w >= h ? math.max(h, w * 9 / 16) : math.max(w, h * 9 / 16);
    return side.round();
  }

  /// The smallest of [available] quality classes that shows at least as many pixels as the screen does for
  /// it, never above [preferred] (the user's quality, or the default); the largest available when the view is
  /// bigger than all of them. Null when nothing is known.
  static int? visibleCap({
    required Size viewPx,
    required double videoAspect,
    required List<int> available,
    required int preferred,
  }) {
    final allowed = available.where((q) => q <= preferred).toList()..sort();
    if (allowed.isEmpty) return null;
    final need = shownSide(viewPx, videoAspect);
    if (need <= 0) return null;
    for (final q in allowed) {
      if (q >= need - 8) return q; // a few pixels of rounding are no loss
    }
    return allowed.last;
  }

  /// The view of the minimized player (FloatingVideo's box) in physical pixels.
  static Size miniPlayerPx(Size screenLogical, double dpr) {
    final w = math.min(screenLogical.width * 0.46, 280.0);
    return Size(w, w * 9 / 16) * dpr;
  }

  // ------------------------------------------------------------------ savings

  /// What [mediaSeconds] of playback saved, from bitrates the app knows (bit/s):
  ///  - codec: the app's usual stream at this quality ([plainBps]) vs the one playing ([actualBps]);
  ///  - resolution: the usual stream at the quality it would have picked without the size cap ([uncappedBps])
  ///    vs the usual stream at this quality;
  ///  - audio only: the whole video stream ([uncappedBps], else [actualBps]) while the saver turned the
  ///    picture off.
  /// Unknown bitrates save nothing; a negative difference counts as none.
  static SavedBytes saved({
    required double mediaSeconds,
    int? actualBps,
    int? plainBps,
    int? uncappedBps,
    bool videoOffBySaver = false,
  }) {
    int bytes(num bps) => (math.max(0, bps) * mediaSeconds / 8).round();
    if (mediaSeconds <= 0) return (codec: 0, resolution: 0, audioOnly: 0);
    if (videoOffBySaver) {
      final full = uncappedBps ?? plainBps ?? actualBps;
      return (codec: 0, resolution: 0, audioOnly: full == null ? 0 : bytes(full));
    }
    final usual = plainBps ?? actualBps;
    return (
      codec: actualBps == null || plainBps == null ? 0 : bytes(plainBps - actualBps),
      resolution: uncappedBps == null || usual == null ? 0 : bytes(uncappedBps - usual),
      audioOnly: 0,
    );
  }
}

/// The data meter: bytes YouTube streams took per day (by network) and per video, and what the saver saved.
/// Small on purpose: the last [keepDays] days and [keepVideos] videos.
class DataMeter {
  DataMeter();

  static const keepDays = 60;
  static const keepVideos = 50;

  /// 'yyyy-mm-dd' → {mobile, wifi, other, saved, codec, resolution, audio} in bytes.
  final Map<String, Map<String, int>> days = {};

  /// Most recent first.
  final List<MeterVideo> videos = [];

  static String dayOf(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  void addUsed({required DateTime at, required NetworkKind kind, required int bytes, String? videoId, String? title}) {
    if (bytes <= 0) return;
    final d = days.putIfAbsent(dayOf(at), () => {});
    d[kind.name] = (d[kind.name] ?? 0) + bytes;
    if (videoId != null) _video(videoId, title, at).used += bytes;
    _prune();
  }

  void addSaved({required DateTime at, required SavedBytes saved, String? videoId, String? title}) {
    final total = saved.codec + saved.resolution + saved.audioOnly;
    if (total <= 0) return;
    final d = days.putIfAbsent(dayOf(at), () => {});
    d['saved'] = (d['saved'] ?? 0) + total;
    d['codec'] = (d['codec'] ?? 0) + saved.codec;
    d['resolution'] = (d['resolution'] ?? 0) + saved.resolution;
    d['audio'] = (d['audio'] ?? 0) + saved.audioOnly;
    if (videoId != null) _video(videoId, title, at).saved += total;
    _prune();
  }

  MeterVideo _video(String id, String? title, DateTime at) {
    final i = videos.indexWhere((v) => v.id == id);
    final v = i < 0 ? MeterVideo(id: id, title: title ?? id) : videos.removeAt(i);
    if (title != null && title.isNotEmpty) v.title = title;
    v.at = at;
    videos.insert(0, v);
    return v;
  }

  void _prune() {
    if (videos.length > keepVideos) videos.removeRange(keepVideos, videos.length);
    if (days.length > keepDays) {
      final keys = days.keys.toList()..sort();
      for (final k in keys.take(days.length - keepDays)) {
        days.remove(k);
      }
    }
  }

  int usedOn(String day, [NetworkKind? kind]) {
    final d = days[day];
    if (d == null) return 0;
    return kind == null ? NetworkKind.values.fold(0, (s, k) => s + (d[k.name] ?? 0)) : d[kind.name] ?? 0;
  }

  int savedOn(String day) => days[day]?['saved'] ?? 0;

  /// Totals of the month [month] is in: used (by network) and saved (by reason).
  ({int used, Map<NetworkKind, int> byKind, int saved, SavedBytes byReason}) month(DateTime month) {
    final prefix = dayOf(month).substring(0, 8);
    final byKind = {for (final k in NetworkKind.values) k: 0};
    var saved = 0, codec = 0, resolution = 0, audio = 0;
    days.forEach((day, d) {
      if (!day.startsWith(prefix)) return;
      for (final k in NetworkKind.values) {
        byKind[k] = byKind[k]! + (d[k.name] ?? 0);
      }
      saved += d['saved'] ?? 0;
      codec += d['codec'] ?? 0;
      resolution += d['resolution'] ?? 0;
      audio += d['audio'] ?? 0;
    });
    return (
      used: byKind.values.fold(0, (a, b) => a + b),
      byKind: byKind,
      saved: saved,
      byReason: (codec: codec, resolution: resolution, audioOnly: audio),
    );
  }

  /// The last [count] days up to [today], oldest first, with what each used and saved.
  List<({DateTime day, int used, int mobile, int saved})> lastDays(DateTime today, int count) => [
        for (var i = count - 1; i >= 0; i--)
          () {
            final d = DateTime(today.year, today.month, today.day - i);
            final key = dayOf(d);
            return (day: d, used: usedOn(key), mobile: usedOn(key, NetworkKind.mobile), saved: savedOn(key));
          }(),
      ];

  Map<String, Object> toJson() => {
        'days': days,
        'videos': [for (final v in videos) v.toJson()],
      };

  factory DataMeter.fromJson(Map<dynamic, dynamic>? j) {
    final m = DataMeter();
    if (j == null) return m;
    final days = j['days'];
    if (days is Map) {
      days.forEach((k, v) {
        if (v is Map) {
          m.days['$k'] = {for (final e in v.entries) '${e.key}': (e.value as num?)?.toInt() ?? 0};
        }
      });
    }
    for (final v in (j['videos'] as List?) ?? const []) {
      if (v is Map && v['id'] is String) m.videos.add(MeterVideo.fromJson(v));
    }
    m._prune();
    return m;
  }
}

class MeterVideo {
  MeterVideo({required this.id, required this.title, this.used = 0, this.saved = 0, DateTime? at})
      : at = at ?? DateTime.now();

  final String id;
  String title;
  int used;
  int saved;
  DateTime at;

  Map<String, Object> toJson() => {'id': id, 'title': title, 'used': used, 'saved': saved, 'at': at.millisecondsSinceEpoch};

  factory MeterVideo.fromJson(Map<dynamic, dynamic> j) => MeterVideo(
        id: j['id'] as String,
        title: (j['title'] as String?) ?? j['id'] as String,
        used: (j['used'] as num?)?.toInt() ?? 0,
        saved: (j['saved'] as num?)?.toInt() ?? 0,
        at: DateTime.fromMillisecondsSinceEpoch((j['at'] as num?)?.toInt() ?? 0),
      );
}
