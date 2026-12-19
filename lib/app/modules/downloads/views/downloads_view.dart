// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../core/theme/color_constants.dart';
import '../../../core/theme/design_metrics.dart';
import '../../../core/utils/formatters.dart';
import '../../../widgets/app_search_field.dart';
import '../../../widgets/app_header.dart';
import '../../../widgets/empty_state.dart';
import '../../../data/models/download_task.dart';
import '../../../widgets/segmented_tabs.dart';
import '../../../widgets/selection_header.dart';
import '../../../widgets/swipe_tab_view.dart';
import '../../../widgets/top_fade.dart';
import '../../home/controllers/home_controller.dart';
import '../../home/home_tabs.dart';
import '../controllers/downloads_controller.dart';
import 'widgets/download_tile.dart';

class DownloadsView extends GetView<DownloadsController> {
  const DownloadsView({super.key});

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;

    return Obx(() {
      final active = controller.active;
      final completed = controller.completed;
      final showingActive = controller.tab.value == 0;

      return Column(
        children: <Widget>[
          SelectionHeader(
            selection: controller.selection,
            onSelectAll: controller.selectAll,
            onPrivate: controller.moveSelectedToPrivate,
            onDelete: controller.deleteSelected,
            header: () => AppHeader(
              title: 'Downloads',
              subtitle: '${active.length} in progress · ${completed.length} completed',
              bottom: controller.searching.value
                  ? AppSearchField(
                      hint: 'Titles, channels, words said in videos',
                      autofocus: true,
                      onChanged: (v) => controller.query.value = v,
                    )
                  : null,
              actions: <Widget>[
                HeaderAction(
                  icon: controller.searching.value ? Icons.close_rounded : Icons.search_rounded,
                  tooltip: controller.searching.value ? 'Close search' : 'Search downloads',
                  onTap: controller.searching.value ? controller.closeSearch : controller.openSearch,
                ),
                if (showingActive && active.isNotEmpty)
                  HeaderAction(
                    icon: controller.anyRunning ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    tooltip: controller.anyRunning ? 'Pause all' : 'Resume all',
                    onTap: controller.anyRunning ? controller.pauseAll : controller.resumeAll,
                  ),
                if (!showingActive && completed.isNotEmpty)
                  HeaderAction(
                    icon: Icons.delete_sweep_rounded,
                    tooltip: 'Clear completed',
                    onTap: controller.clearCompleted,
                  ),
              ],
            ),
          ),
          if (controller.searching.value && controller.query.value.trim().isNotEmpty)
            Expanded(child: _results(context))
          else ...<Widget>[
            SizedBox(height: 4 * scale),
            SegmentedTabs(
              labels: <String>['Downloading (${active.length})', 'Completed (${completed.length})'],
              selected: controller.tab.value,
              onSelect: (i) => controller.tab.value = i,
            ),
            SizedBox(height: 4 * scale),
            Expanded(
              child: SwipeTabView(
                index: controller.tab,
                count: 2,
                itemBuilder: (_, i) =>
                    Obx(() => _list(context, i == 0 ? controller.active : controller.completed, active: i == 0)),
              ),
            ),
          ],
        ],
      );
    });
  }

  Widget _results(BuildContext context) {
    final double scale = context.scale;
    final Color ink = ColorConstants.textOn(context.isDark);
    final hits = controller.hits;
    if (hits.isEmpty) {
      return const EmptyState(
        icon: Icons.search_off_rounded,
        title: 'Nothing found',
        message: 'Search looks in titles, channels and the subtitles of downloaded videos.',
      );
    }
    return TopFade(
      child: ListView.builder(
        padding: EdgeInsets.fromLTRB(8 * scale, 8 * scale, 8 * scale, 24 * scale + context.navInset),
        itemCount: hits.length,
        itemBuilder: (_, i) {
          final h = hits[i];
          final t = h.task;
          final done = t.status.value == DownloadStatus.completed;
          return ListTile(
            key: ValueKey('hit-${t.id}'),
            leading: Icon(switch (t.kind) {
              DownloadKind.video => Icons.movie_outlined,
              DownloadKind.audio => Icons.music_note_outlined,
              DownloadKind.file => Icons.insert_drive_file_outlined,
            }, color: ink.withValues(alpha: 0.6)),
            title: Text(t.title, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              h.line != null
                  ? '${Formatters.duration(h.at!)} · "${h.line}"'
                  : [if (t.author.isNotEmpty) t.author, if (!done) 'Not finished'].join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: h.at != null ? Icon(Icons.play_arrow_rounded, color: ink.withValues(alpha: 0.6)) : null,
            onTap: () => controller.openHit(h),
          );
        },
      ),
    );
  }

  Widget _list(BuildContext context, List<DownloadTask> items, {required bool active}) {
    final double scale = context.scale;
    if (items.isEmpty) {
      return EmptyState(
        icon: active ? Icons.cloud_download_rounded : Icons.download_done_rounded,
        title: active ? 'No active downloads' : 'Nothing here yet',
        message: active
            ? 'Search YouTube or paste a link to start downloading.'
            : 'Finished downloads will appear here.',
        actionLabel: 'Find something',
        onAction: () => Get.find<HomeController>().openTab(HomeTabs.youtube),
      );
    }
    return TopFade(
      child: ListView.separated(
        padding: EdgeInsets.fromLTRB(16 * scale, 16 * scale, 16 * scale, 24 * scale + context.navInset),
        itemCount: items.length,
        separatorBuilder: (_, _) => SizedBox(height: 10 * scale),
        itemBuilder: (_, i) => DownloadTile(
          key: ValueKey(items[i].id),
          task: items[i],
          controller: controller,
          selection: controller.selection,
        ),
      ),
    );
  }
}
