import 'dart:math';

/// YouTube's loudness normalization. Its player answer says how loud each video is compared with YouTube's
/// level (`playerConfig.audioConfig.loudnessDb`), and YouTube turns a louder video down by that much (never
/// up), so one video isn't much louder than the next. Toomu does the same.
abstract class YoutubeLoudness {
  static final _db = <String, double>{};
  static final _audioConfig = RegExp(r'"audioConfig"\s*:\s*\{[^{}]*?"loudnessDb"\s*:\s*(-?\d+(?:\.\d+)?)');

  /// Keeps [videoId]'s loudness from a player answer (the JSON text), if it has one.
  static void remember(String videoId, String playerAnswer) {
    final m = _audioConfig.firstMatch(playerAnswer);
    final db = m == null ? null : double.tryParse(m[1]!);
    if (videoId.isEmpty || db == null) return;
    _db.remove(videoId);
    _db[videoId] = db;
    if (_db.length > 300) _db.remove(_db.keys.first);
  }

  /// How much to change [videoId]'s volume, in dB: minus its loudness when it's louder than YouTube's level,
  /// else 0 (quiet videos aren't boosted, as on YouTube; unknown videos are left as they are).
  static double gainDb(String? videoId) {
    final db = videoId == null ? null : _db[videoId];
    return db == null || db <= 0 ? 0 : -db;
  }

  /// mpv's `volume` for [videoId] (100 = as it is), set per open so the next video isn't left turned down. The
  /// player's own volume, not an audio filter: the phone's mpv (0.36, FFmpeg's filters off) has no `volume`
  /// filter nor `volume-gain`, and a filter that fails to start turned the sound off. The video player never
  /// sets mpv's volume otherwise (the phone's volume keys work on the system's).
  static String mpvVolume(String? videoId) {
    final gain = gainDb(videoId);
    return gain == 0 ? '100' : (100 * pow(10, gain / 20)).toStringAsFixed(2);
  }

  static void clear() => _db.clear();
}
