// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../core/utils/shell_open.dart';
import '../data/models/download_task.dart';
import '../modules/downloads/controllers/downloads_controller.dart';
import '../services/download_service.dart';
import 'option_sheet.dart';

/// Before a new download: true when it should go ahead, either because nothing like it is in Downloads or
/// because the user asks for it again. Otherwise the user can open the file they already have, or keep (and
/// resume) the download that's already there.
Future<bool> confirmNewDownload({String videoId = '', String? url, String? title, DownloadKind? kind}) async {
  final DownloadTask? dup;
  try {
    // A link shared right at start-up: compared with the whole list, not the part loaded so far.
    await DownloadService.to.ready.timeout(const Duration(seconds: 5));
    dup = DownloadService.to.findDuplicate(videoId: videoId, url: url, title: title, kind: kind);
  } catch (_) {
    return true; // never block a download on the check
  }
  if (dup == null) return true;
  final done = dup.status.value == DownloadStatus.completed;
  final what = switch (dup.kind) {
    DownloadKind.audio => 'audio',
    DownloadKind.video => 'video',
    DownloadKind.file => 'file',
  };
  final pick = await showOptionSheet<String>(
    title: done ? 'You already downloaded this $what' : 'This $what is already in Downloads',
    options: <SheetOption<String>>[
      done
          ? SheetOption(value: 'open', label: 'Open it', subtitle: dup.title, icon: Icons.play_circle_outline_rounded)
          : SheetOption(
              value: 'keep',
              label: dup.isActive ? 'Keep the one downloading' : 'Resume the one in Downloads',
              subtitle: dup.title,
              icon: Icons.download_for_offline_outlined,
            ),
      const SheetOption(value: 'again', label: 'Download again', icon: Icons.download_rounded),
    ],
  );
  switch (pick) {
    case 'open':
      if (Get.isRegistered<DownloadsController>() || Get.isPrepared<DownloadsController>()) {
        await Get.find<DownloadsController>().open(dup);
      } else {
        await openFile(dup.filePath);
      }
    case 'keep':
      if (!dup.isActive) DownloadService.to.resume(dup);
  }
  return pick == 'again';
}
