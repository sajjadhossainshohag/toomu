import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

/// The app's open files (Linux/Android `/proc/self/fd`), counted and grouped by kind.
///
/// Why: Flutter 3.41's video texture (`ImageReaderSurfaceProducer.waitOnFence`, Android 13+) asked every video
/// frame's `Image` for its `SyncFence` and never closed it (flutter/flutter#188161, fixed in Flutter 3.44.7; the
/// app now builds with a fixed Flutter and keeps this count as a safety net): each frame left one
/// `anon_inode:sync_file` open until Java's garbage collector happened to run, which in a Flutter app playing a
/// movie can be never. At 24 frames a second a phone with 32768 files allowed ran out after
/// ~22 minutes and Android aborted the app ("acquireNextBufferLocked failed to apply transaction. status=-24").
class FdCensus {
  const FdCensus({required this.open, required this.kinds, this.limit});

  final int open;

  /// The soft limit ("Max open files"), when known.
  final int? limit;

  /// Kind → count (scaled up from a sample when there are many).
  final Map<String, int> kinds;

  int kind(String k) => kinds[k] ?? 0;

  /// `open files 31012/32768 (sync_file 30480, dmabuf 212, socket 64)`
  String get line {
    final top = kinds.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final kindsText = top.take(3).map((e) => '${e.key} ${e.value}').join(', ');
    return 'open files $open${limit == null ? '' : '/$limit'}${kindsText.isEmpty ? '' : ' ($kindsText)'}';
  }
}

class OpenFiles {
  /// Above this many open files only [sample] of them are looked at (readlink each), spread evenly.
  static const sample = 400;

  /// Where a link to an open file points → its kind, for the census.
  static String kindOf(String target) {
    if (target.startsWith('anon_inode:')) {
      final k = target.substring('anon_inode:'.length);
      return k.startsWith('[') && k.endsWith(']') ? k.substring(1, k.length - 1) : k;
    }
    if (target.startsWith('/dmabuf')) return 'dmabuf';
    if (target.startsWith('socket:')) return 'socket';
    if (target.startsWith('pipe:')) return 'pipe';
    if (target.startsWith('/dev/')) return target;
    return 'files';
  }

  /// The soft "Max open files" of `/proc/self/limits`.
  static int? softLimit(String limits) {
    for (final l in limits.split('\n')) {
      if (!l.startsWith('Max open files')) continue;
      final parts = l.substring('Max open files'.length).trim().split(RegExp(r'\s+'));
      return parts.isEmpty ? null : int.tryParse(parts.first);
    }
    return null;
  }

  /// `Max open files` soft/hard, as written in `/proc/self/limits` (for the start-up log).
  static String? limitsLine() {
    try {
      final l = File('/proc/self/limits').readAsLinesSync().firstWhere((l) => l.startsWith('Max open files'));
      final parts = l.substring('Max open files'.length).trim().split(RegExp(r'\s+'));
      return 'open files allowed: ${parts[0]} (hard limit ${parts[1]})';
    } catch (_) {
      return null;
    }
  }

  /// Counts the open files, off the UI thread. Null where there is no `/proc` (Windows).
  static Future<FdCensus?> count({String dir = '/proc/self/fd', String limits = '/proc/self/limits'}) async {
    if (!Directory(dir).existsSync()) return null;
    try {
      return await Isolate.run(() => countNow(dir: dir, limits: limits));
    } catch (e) {
      debugPrint('[Files] count failed: $e');
      return null;
    }
  }

  @visibleForTesting
  static FdCensus countNow({required String dir, required String limits}) {
    final links = Directory(dir).listSync(followLinks: false);
    final kinds = <String, int>{};
    final step = links.length <= sample ? 1 : links.length / sample;
    var looked = 0;
    for (var i = 0.0; i < links.length; i += step) {
      try {
        final k = kindOf(Link(links[i.floor()].path).targetSync());
        kinds[k] = (kinds[k] ?? 0) + 1;
        looked++;
      } catch (_) {
        // closed meanwhile
      }
    }
    if (looked > 0 && looked < links.length) {
      final scale = links.length / looked;
      kinds.updateAll((_, v) => (v * scale).round());
    }
    int? limit;
    try {
      limit = softLimit(File(limits).readAsStringSync());
    } catch (_) {}
    return FdCensus(open: links.length, kinds: kinds, limit: limit);
  }
}

enum OpenFilesAction {
  none,

  /// Ask Java's garbage collector to run: it closes the frame fences Flutter left open (the known leak).
  collect,

  /// Collect, and give the video a new picture surface (a new ImageReader; the old one's buffers are let go):
  /// for a leak the collector didn't fix.
  refresh,
}

/// Decides, from the open-file count every minute or so while a video plays, when to step in so the app never
/// reaches the limit. Pure: fed counts and times, no I/O.
class OpenFilesGuard {
  OpenFilesGuard({
    this.growth = 1000,
    this.collectShare = 0.3,
    this.refreshShare = 0.6,
    this.refreshGap = const Duration(minutes: 5),
  });

  /// Files opened since the lowest count seen (since the last step) that make it collect.
  final int growth;

  /// Share of the limit at which it collects whatever the growth.
  final double collectShare;

  /// Share of the limit at which collecting clearly isn't enough: the picture is refreshed too.
  final double refreshShare;

  /// At most one refresh this often (one costs a short reload of the picture).
  final Duration refreshGap;

  int? _low;
  DateTime? _lastRefresh;

  /// Without a known limit Android's usual one.
  static const defaultLimit = 32768;

  OpenFilesAction check(int open, {int? limit, required DateTime now}) {
    final max = limit ?? defaultLimit;
    final low = _low == null || open < _low! ? open : _low!;
    _low = low;
    final last = _lastRefresh;
    if (open >= max * refreshShare && (last == null || now.difference(last) >= refreshGap)) {
      _lastRefresh = now;
      _low = null; // measured afresh after the step
      return OpenFilesAction.refresh;
    }
    if (open - low >= growth || open >= max * collectShare) {
      _low = null;
      return OpenFilesAction.collect;
    }
    return OpenFilesAction.none;
  }

  /// A new video (or the same one reopened): the lowest count is measured afresh.
  void reset() => _low = null;
}
