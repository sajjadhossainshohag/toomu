import 'dart:async';
import 'dart:io';
import 'dart:isolate';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' show InAppWebViewController;
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/theme/color_constants.dart';
import '../../../core/theme/design_metrics.dart';
import '../../../core/utils/folder_scan.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/host_os.dart';
import '../../../data/models/download_task.dart';
import '../../../services/download_service.dart';
import '../../../widgets/app_group.dart';
import '../../../widgets/app_header.dart';
import '../../../widgets/app_snackbar.dart';
import '../../../widgets/top_fade.dart';
import '../../downloads/controllers/downloads_controller.dart';
import '../../private_folder/controllers/private_folder_controller.dart';

/// Size of a file or folder (all files in it), and how many files; zeros when missing.
({int bytes, int files}) measurePath(String path) {
  try {
    switch (FileSystemEntity.typeSync(path, followLinks: false)) {
      case FileSystemEntityType.file:
        return (bytes: File(path).lengthSync(), files: 1);
      case FileSystemEntityType.directory:
        var bytes = 0;
        var files = 0;
        for (final f in Directory(path).listSync(recursive: true, followLinks: false).whereType<File>()) {
          final name = f.uri.pathSegments.last;
          try {
            bytes += f.lengthSync();
            if (!name.startsWith('.')) files++;
          } catch (_) {}
        }
        return (bytes: bytes, files: files);
      default:
        return (bytes: 0, files: 0);
    }
  } catch (_) {
    return (bytes: 0, files: 0);
  }
}

/// Folders of finished downloads only: hidden work folders (.work) and partial files aren't counted twice.
({int bytes, int files}) measureDownloads(String dir) {
  final d = Directory(dir);
  if (!d.existsSync()) return (bytes: 0, files: 0);
  var bytes = 0;
  var files = 0;
  for (final f in d.listSync(followLinks: false).whereType<File>()) {
    final name = f.uri.pathSegments.last;
    if (name.startsWith('.') || name.contains('.part')) continue;
    try {
      bytes += f.lengthSync();
      files++;
    } catch (_) {}
  }
  return (bytes: bytes, files: files);
}

class StorageUsage {
  const StorageUsage({
    required this.videos,
    required this.audio,
    required this.files,
    required this.unfinished,
    required this.leftovers,
    required this.private,
    required this.cache,
    required this.biggest,
  });

  final ({int bytes, int files}) videos;
  final ({int bytes, int files}) audio;
  final ({int bytes, int files}) files;
  final int unfinished;
  final int leftovers;
  final ({int bytes, int files}) private;
  final int cache;

  /// Finished downloads, largest first.
  final List<({DownloadTask task, int bytes})> biggest;

  int get total => videos.bytes + audio.bytes + files.bytes + unfinished + leftovers + private.bytes + cache;

  static Future<List<String>> _cacheDirs() async {
    final tmp = (await getTemporaryDirectory()).path;
    // Thumbnails (cached_network_image) and, on Android, the browser's cache.
    return ['$tmp/libCachedImageData', '$tmp/WebView'];
  }

  static Future<StorageUsage> measure() async {
    final s = DownloadService.to;
    await s.ready;
    final f = s.folders;
    final privateDir = '${(await getApplicationSupportDirectory()).path}/private';
    final cacheDirs = await _cacheDirs();
    final done = s.completed;
    final paths = [for (final t in done) t.filePath];
    // Folders unchanged since the last look (this page measures again after every cleanup) aren't walked again.
    final measured = await FolderScans.run((scan) => (
          videos: scan.measureDownloads(f.video),
          audio: scan.measureDownloads(f.audio),
          files: scan.measureDownloads(f.files),
          // Walked in full: files are copied into it, growing in place.
          private: measurePath(privateDir),
          cache: cacheDirs.fold<int>(0, (sum, d) => sum + scan.measure(d).bytes),
          sizes: [for (final p in paths) scan.sizeOf(p) ?? measurePath(p).bytes],
        ));
    final biggest = [
      for (var i = 0; i < done.length; i++)
        if (measured.sizes[i] > 0) (task: done[i], bytes: measured.sizes[i]),
    ]..sort((a, b) => b.bytes.compareTo(a.bytes));
    return StorageUsage(
      videos: measured.videos,
      audio: measured.audio,
      files: measured.files,
      unfinished: s.unfinishedBytes,
      leftovers: await s.leftoverTempBytes(),
      private: measured.private,
      cache: measured.cache,
      biggest: biggest.take(20).toList(),
    );
  }

  /// Empties the thumbnail and browser caches; returns the bytes freed.
  static Future<int> clearCache() async {
    final dirs = await _cacheDirs();
    final before = await Isolate.run(() => dirs.fold<int>(0, (sum, d) => sum + measurePath(d).bytes));
    final images = dirs.first;
    await Isolate.run(() {
      final d = Directory(images);
      if (!d.existsSync()) return;
      for (final e in d.listSync(followLinks: false)) {
        try {
          e.deleteSync(recursive: true);
        } catch (_) {}
      }
    });
    try {
      await InAppWebViewController.clearAllCache();
    } catch (_) {
      // No WebView on this platform/build.
    }
    PaintingBinding.instance.imageCache.clear();
    final after = await Isolate.run(() => dirs.fold<int>(0, (sum, d) => sum + measurePath(d).bytes));
    return (before - after).clamp(0, before);
  }
}

/// Settings → Storage: what Toomu's files take up on this device, and ways to free space.
class StoragePage extends StatefulWidget {
  const StoragePage({super.key});

  static Future<void> open() => Get.to<void>(() => const StoragePage()) ?? Future.value();

  @override
  State<StoragePage> createState() => _StoragePageState();
}

class _StoragePageState extends State<StoragePage> {
  StorageUsage? _usage;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final usage = await StorageUsage.measure();
    if (mounted) setState(() => _usage = usage);
  }

  Future<void> _run(Future<int> Function() action, {required String none}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final freed = await action();
      Get.closeAllSnackbars();
      showSnack(
        freed > 0 ? 'Storage freed' : 'All clean',
        freed > 0 ? '${Formatters.bytes(freed)} cleaned up' : none,
        duration: const Duration(seconds: 2),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
      await _load();
    }
  }

  Future<void> _delete(DownloadTask t) async {
    if (Get.isRegistered<DownloadsController>() || Get.isPrepared<DownloadsController>()) {
      await Get.find<DownloadsController>().delete([t]);
    }
    await _load();
  }

  String _count(({int bytes, int files}) m, String one, String many) =>
      '${Formatters.bytes(m.bytes)} · ${m.files} ${m.files == 1 ? one : many}';

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;
    final Color ink = ColorConstants.textOn(context.isDark);
    final u = _usage;
    return Scaffold(
      body: Column(
        children: <Widget>[
          AppHeader(
            title: 'Storage',
            subtitle: u == null ? 'Measuring…' : '${Formatters.bytes(u.total)} used by Toomu',
            onBack: () => Get.back<void>(),
          ),
          Expanded(
            child: u == null
                ? const Center(child: CircularProgressIndicator())
                : TopFade(
                    child: ListView(
                      padding: EdgeInsets.only(top: 8 * scale, bottom: 24 * scale),
                      children: <Widget>[
                        AppGroup(
                          title: 'Downloads (${HostOs.downloadFolderLabel})',
                          rows: <Widget>[
                            AppRow(
                              icon: Icons.movie_rounded,
                              tint: ColorConstants.tileVideo,
                              label: 'Videos',
                              value: _count(u.videos, 'file', 'files'),
                              showChevron: false,
                            ),
                            AppRow(
                              icon: Icons.music_note_rounded,
                              tint: ColorConstants.tileEqualizer,
                              label: 'Music & audio',
                              value: _count(u.audio, 'file', 'files'),
                              showChevron: false,
                            ),
                            AppRow(
                              icon: Icons.insert_drive_file_rounded,
                              tint: ColorConstants.tileStorage,
                              label: 'Other files',
                              value: _count(u.files, 'file', 'files'),
                              showChevron: false,
                            ),
                            AppRow(
                              icon: Icons.downloading_rounded,
                              tint: ColorConstants.tileDownloads,
                              label: 'Unfinished downloads',
                              value: Formatters.bytes(u.unfinished),
                              showChevron: false,
                            ),
                          ],
                        ),
                        SizedBox(height: 18 * scale),
                        AppGroup(
                          title: 'Free up space',
                          rows: <Widget>[
                            AppRow(
                              icon: Icons.cleaning_services_rounded,
                              tint: ColorConstants.tileFolder,
                              label: 'Leftover temporary files',
                              value: Formatters.bytes(u.leftovers),
                              onTap: () => _run(DownloadService.to.cleanTemporaryFiles, none: 'No leftover temporary files'),
                            ),
                            AppRow(
                              icon: Icons.image_rounded,
                              tint: ColorConstants.tileShare,
                              label: 'Thumbnails & browser cache',
                              value: Formatters.bytes(u.cache),
                              onTap: () => _run(StorageUsage.clearCache, none: 'The cache is already empty'),
                            ),
                            AppRow(
                              icon: Icons.lock_rounded,
                              tint: ColorConstants.tileFolder,
                              label: 'Private folder',
                              value: _count(u.private, 'file', 'files'),
                              onTap: () async {
                                await openPrivateFolder();
                                await _load();
                              },
                            ),
                          ],
                        ),
                        if (u.biggest.isNotEmpty) ...<Widget>[
                          SizedBox(height: 18 * scale),
                          Padding(
                            padding: EdgeInsets.fromLTRB(
                              DesignMetrics.gutter * scale,
                              0,
                              DesignMetrics.gutter * scale,
                              6 * scale,
                            ),
                            child: Text(
                              'Largest downloads',
                              style: TextStyle(fontSize: 13 * scale, fontWeight: FontWeight.w600, color: ink.withValues(alpha: 0.6)),
                            ),
                          ),
                          for (final b in u.biggest)
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.symmetric(horizontal: DesignMetrics.gutter * scale),
                              leading: Icon(
                                switch (b.task.kind) {
                                  DownloadKind.video => Icons.movie_outlined,
                                  DownloadKind.audio => Icons.music_note_outlined,
                                  DownloadKind.file => Icons.insert_drive_file_outlined,
                                },
                                color: ink.withValues(alpha: 0.6),
                              ),
                              title: Text(b.task.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Text(Formatters.bytes(b.bytes)),
                              trailing: IconButton(
                                tooltip: 'Delete',
                                icon: const Icon(Icons.delete_outline_rounded),
                                onPressed: _busy ? null : () => _delete(b.task),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
