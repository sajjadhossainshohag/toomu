import 'dart:io';
import 'dart:isolate';

/// One folder as last listed: its own files (name → size, modified ms) and subfolder names.
class FolderSnapshot {
  const FolderSnapshot({required this.modified, required this.seen, required this.files, required this.dirs});

  /// The folder's modification time when listed (ms): it changes when an entry is added, removed or renamed.
  final int modified;

  /// When it was listed (ms).
  final int seen;
  final Map<String, ({int size, int modified})> files;
  final List<String> dirs;
}

/// Folder walks that skip what hasn't changed since the last walk: a folder whose modification time is the same
/// is not listed again (nor its files stat'ed); its subfolders are still checked, each on its own time.
///
/// A folder's time doesn't change when a file in it grows in place, so a listing is only trusted when the
/// folder had been quiet for [settle] before it (files written right after being created are finished by then),
/// and for at most [maxAge]: anything rewritten in place is picked up within that.
class FolderScan {
  FolderScan([Map<String, FolderSnapshot>? known, int Function()? nowMs])
      : known = {...?known},
        _now = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const settle = Duration(seconds: 10);
  static const maxAge = Duration(minutes: 5);

  final Map<String, FolderSnapshot> known;
  final int Function() _now;

  /// Folders actually listed by this scan (the rest came from [known]).
  int listed = 0;

  /// Folders this scan checked (listed or found unchanged): only their files' sizes are current.
  final _checked = <String>{};

  /// [path]'s snapshot, listed again only when it may have changed; null when it isn't a folder.
  FolderSnapshot? folder(String path) {
    final FileStat st;
    try {
      st = FileStat.statSync(path);
    } catch (_) {
      known.remove(path);
      return null;
    }
    if (st.type != FileSystemEntityType.directory) {
      known.remove(path);
      return null;
    }
    final modified = st.modified.millisecondsSinceEpoch;
    final now = _now();
    _checked.add(path);
    final k = known[path];
    if (k != null &&
        k.modified == modified &&
        modified <= k.seen - settle.inMilliseconds &&
        now - k.seen < maxAge.inMilliseconds) {
      return k;
    }
    final files = <String, ({int size, int modified})>{};
    final dirs = <String>[];
    try {
      for (final e in Directory(path).listSync(followLinks: false)) {
        final name = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
        if (e is Directory) {
          dirs.add(name);
        } else if (e is File) {
          try {
            final f = e.statSync();
            files[name] = (size: f.size, modified: f.modified.millisecondsSinceEpoch);
          } catch (_) {}
        }
      }
    } catch (_) {
      // Unreadable now: counts as empty, and isn't kept.
      known.remove(path);
      return FolderSnapshot(modified: modified, seen: now, files: const {}, dirs: const []);
    }
    listed++;
    return known[path] = FolderSnapshot(modified: modified, seen: now, files: files, dirs: dirs);
  }

  /// Size of a file or folder (everything in it) and how many visible files; zeros when missing.
  ({int bytes, int files}) measure(String path) {
    try {
      if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.file) {
        return (bytes: File(path).lengthSync(), files: 1);
      }
    } catch (_) {
      return (bytes: 0, files: 0);
    }
    final d = folder(path);
    if (d == null) return (bytes: 0, files: 0);
    var bytes = 0, files = 0;
    for (final MapEntry(key: name, value: f) in d.files.entries) {
      bytes += f.size;
      if (!name.startsWith('.')) files++;
    }
    for (final sub in d.dirs) {
      final m = measure('$path/$sub');
      bytes += m.bytes;
      files += m.files;
    }
    return (bytes: bytes, files: files);
  }

  /// Finished downloads directly in [dir]: hidden and partial files aren't counted.
  ({int bytes, int files}) measureDownloads(String dir) {
    final d = folder(dir);
    if (d == null) return (bytes: 0, files: 0);
    var bytes = 0, files = 0;
    for (final MapEntry(key: name, value: f) in d.files.entries) {
      if (name.startsWith('.') || name.contains('.part')) continue;
      bytes += f.size;
      files++;
    }
    return (bytes: bytes, files: files);
  }

  /// [file]'s size from its folder's snapshot when this scan checked that folder, else null.
  int? sizeOf(String file) {
    final cut = file.lastIndexOf('/');
    if (cut <= 0) return null;
    final dir = file.substring(0, cut);
    if (!_checked.contains(dir)) return null;
    return known[dir]?.files[file.substring(cut + 1)]?.size;
  }
}

/// What earlier scans saw, kept for the app's run: Settings → Storage measured again after a cleanup (or the
/// library restore retried) lists only the folders that changed.
abstract final class FolderScans {
  static Map<String, FolderSnapshot> _known = {};

  /// Runs [work] on another isolate with what earlier scans saw, and keeps what this one saw.
  static Future<T> run<T>(T Function(FolderScan scan) work) async {
    final known = _known;
    final (result, seen) = await Isolate.run(() {
      final scan = FolderScan(known);
      return (work(scan), scan.known);
    });
    // Two scans at once: the later listing of a folder wins; folders one scan found gone stay gone.
    final merged = {..._known};
    for (final p in known.keys) {
      if (!seen.containsKey(p)) merged.remove(p);
    }
    for (final MapEntry(key: p, value: s) in seen.entries) {
      final had = merged[p];
      if (had == null || had.seen <= s.seen) merged[p] = s;
    }
    _known = merged;
    return result;
  }

  static void forget() => _known = {};
}
