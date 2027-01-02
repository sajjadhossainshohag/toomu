import 'dart:io';

import 'package:flutter/services.dart';

import '../../core/utils/host_os.dart';
import '../models/video_item.dart';
import 'local_music_provider.dart';

/// Device videos via MediaStore (native, MainActivity.kt).
class LocalVideoProvider {
  static const _channel = MethodChannel('toomu/media_library');

  Future<List<VideoItem>> videos() async {
    final raw = Platform.isAndroid
        ? await _channel.invokeListMethod<Map<dynamic, dynamic>>('videos') ?? const []
        : await appFolderItems('Video');
    return raw.map((m) => VideoItem.fromMediaStore(Map<String, dynamic>.from(m))).toList();
  }

  Future<bool> delete(List<int> ids) async {
    if (!Platform.isAndroid) {
      for (final m in await appFolderItems('Video')) {
        if (ids.contains(m['id'])) await File(m['path'] as String).delete();
      }
      return true;
    }
    return (await _channel.invokeMethod<bool>('delete', {'ids': ids, 'kind': 'video'})) ?? false;
  }

  /// Android: deletes files Toomu may not own (kept from an earlier install) through MediaStore, which asks
  /// the user once for all of them. True when they're gone.
  static Future<bool> deletePaths(List<String> paths) async {
    if (!Platform.isAndroid || paths.isEmpty) return false;
    try {
      return (await _channel.invokeMethod<bool>('deletePaths', {'paths': paths})) ?? false;
    } on PlatformException {
      return false;
    }
  }
}

/// In-memory cache of video thumbnails so scrolling doesn't re-decode.
class VideoThumbCache {
  VideoThumbCache._();

  static const _channel = MethodChannel('toomu/media_library');
  static const _maxEntries = 300;
  static final _cache = <int, Future<Uint8List?>>{}; // insertion-ordered

  static void clear() => _cache.clear();

  static Future<Uint8List?> load(int videoId) {
    final hit = _cache.remove(videoId);
    if (hit != null) {
      libraryPictures.again(('video', videoId));
      return _cache[videoId] = hit; // refresh LRU position
    }
    final future = libraryPictures.run(('video', videoId), () => _fetch(videoId));
    _cache[videoId] = future;
    if (_cache.length > _maxEntries) _cache.remove(_cache.keys.first);
    return future;
  }

  static Future<Uint8List?> _fetch(int id) async {
    if (!HostOs.isAndroid) return null;
    try {
      return await _channel.invokeMethod<Uint8List>('videoThumb', {'id': id, 'size': 320});
    } on PlatformException {
      return null;
    }
  }
}
