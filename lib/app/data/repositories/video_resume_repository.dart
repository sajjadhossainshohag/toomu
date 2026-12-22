import 'package:get/get.dart';

import '../../services/storage_service.dart';

/// Remembers where each video was left off (MX-style resume), keyed by
/// file path/URI. Keeps the most recent [_max] entries.
class VideoResumeRepository {
  VideoResumeRepository._();

  static final VideoResumeRepository instance = VideoResumeRepository._();

  static const storageKey = 'video_positions';
  static const _max = 300;

  final changed = 0.obs;

  /// Positions closer than this to either end aren't worth resuming.
  static const margin = Duration(seconds: 10);

  static const _nowKey = 'now';

  StorageService get _storage => StorageService.positions;

  /// The newest position, in a file of its own: writing the whole list (and its backup) every 5 s of a video
  /// came to ~39 MB an hour with 300 videos. It is always newer than the list's entry for the same video.
  /// `ms` null: nothing to resume (barely started, or watched to the end).
  StorageService get _now => StorageService.positionNow;

  Map<String, int> _all() {
    final all = Map<String, int>.from((_storage.read<Map>(storageKey) ?? const {}).cast<String, int>());
    final now = _now.read<Map>(_nowKey);
    if (now != null) _put(all, now['key'] as String, now['ms'] as int?);
    return all;
  }

  static void _put(Map<String, int> all, String key, int? ms) {
    all.remove(key); // to the end: the most recently watched
    if (ms != null) all[key] = ms;
    while (all.length > _max) {
      all.remove(all.keys.first);
    }
  }

  // Called for every video tile while scrolling: no copy of the whole map.
  Duration? positionOf(String key) {
    final now = _now.read<Map>(_nowKey);
    final ms = now?['key'] == key ? now!['ms'] : _storage.read<Map>(storageKey)?[key];
    return ms is int ? Duration(milliseconds: ms) : null;
  }

  /// 0..1 watched fraction for list thumbnails, or null if not started.
  double? progressOf(String key, Duration? duration) {
    final p = positionOf(key);
    if (p == null || duration == null || duration.inMilliseconds <= 0) return null;
    return (p.inMilliseconds / duration.inMilliseconds).clamp(0, 1).toDouble();
  }

  /// The files are gone (deleted, or moved to the private folder, whose
  /// names must not stay in this backed-up list).
  Future<void> forget(Iterable<String> keys) async {
    final gone = keys.toSet();
    final all = _all();
    final before = all.length;
    final playing = gone.contains(_now.read<Map>(_nowKey)?['key']);
    gone.forEach(all.remove);
    if (all.length == before && !playing) return;
    if (playing) await _now.remove(_nowKey);
    await _storage.write(storageKey, all);
    changed.value++;
  }

  /// Every few seconds while a video plays: only its own entry is written; [save] puts it in the list.
  Future<void> tick(String key, Duration position, Duration duration) async {
    final before = _now.read<Map>(_nowKey)?['key'];
    if (before != null && before != key) await _storage.write(storageKey, _all());
    await _writeNow(key, _resumeAt(position, duration));
    changed.value++;
  }

  Future<void> save(String key, Duration position, Duration duration) async {
    final all = _all();
    final ms = _resumeAt(position, duration);
    _put(all, key, ms);
    await _writeNow(key, ms);
    await _storage.write(storageKey, all);
    changed.value++;
  }

  Future<void> _writeNow(String key, int? ms) => _now.write(_nowKey, {'key': key, 'ms': ms});

  static int? _resumeAt(Duration position, Duration duration) {
    final done = duration > Duration.zero && position >= duration - margin;
    return !done && position > margin ? position.inMilliseconds : null;
  }
}
