import '../../data/models/yt_info.dart';

/// yt-dlp's recent lookups, so a reopened sheet is instant. A long video's JSON is several MB: lookups past
/// [ttl] are dropped, and the oldest go once there are more than [maxEntries] or [maxChars] of JSON (the
/// newest always stays: it is the video being opened).
class InfoCache {
  InfoCache({this.ttl = const Duration(minutes: 30), this.maxEntries = 50, this.maxChars = 16 << 20});

  final Duration ttl;
  final int maxEntries;
  final int maxChars;

  /// The time (tests set their own).
  DateTime Function() clock = DateTime.now;

  final Map<String, ({DateTime at, YtInfo info, String json})> _entries = {};

  int get length => _entries.length;

  ({DateTime at, YtInfo info, String json})? operator [](String url) {
    _dropExpired();
    return _entries[url];
  }

  void put(String url, YtInfo info, String json) {
    _entries.remove(url); // put again: the newest
    _entries[url] = (at: clock(), info: info, json: json);
    _dropExpired();
    var chars = _entries.values.fold(0, (sum, e) => sum + e.json.length);
    while (_entries.length > 1 && (_entries.length > maxEntries || chars > maxChars)) {
      chars -= _entries.remove(_entries.keys.first)!.json.length;
    }
  }

  void _dropExpired() {
    final now = clock();
    _entries.removeWhere((_, e) => now.difference(e.at) >= ttl);
  }

  /// The phone is low on memory: only the newest lookup stays (its download may be starting).
  void trim() {
    while (_entries.length > 1) {
      _entries.remove(_entries.keys.first);
    }
  }
}
