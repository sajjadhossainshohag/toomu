// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../core/theme/color_constants.dart';
import '../../../core/theme/design_metrics.dart';
import '../../../core/utils/data_saver.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/host_os.dart';
import '../../../services/data_saver_service.dart';
import '../../../services/settings_service.dart';
import '../../../widgets/app_group.dart';
import '../../../widgets/app_header.dart';
import '../../../widgets/option_sheet.dart';
import '../../../widgets/top_fade.dart';

/// Settings → Data saver: the mode, what YouTube streams used this month and what the saver saved, per day and
/// per video.
class DataSaverPage extends StatelessWidget {
  const DataSaverPage({super.key});

  static Future<void> open() => Get.to<void>(() => const DataSaverPage()) ?? Future.value();

  static Future<void> pickMode() async {
    final settings = SettingsService.to;
    final mode = await showOptionSheet<DataSaverMode>(
      title: 'Data saver',
      selected: settings.dataSaverMode.value,
      options: <SheetOption<DataSaverMode>>[
        for (final m in DataSaverMode.values)
          SheetOption(
            value: m,
            label: m.label,
            subtitle: m == DataSaverMode.auto && HostOs.isWindows ? 'Off on a PC (no metered networks here)' : m.description,
          ),
      ],
    );
    if (mode != null) settings.setDataSaverMode(mode);
  }

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;
    final Color ink = ColorConstants.textOn(context.isDark);
    final saver = DataSaverService.to;
    final settings = SettingsService.to;
    TextStyle note() => TextStyle(fontSize: 13 * scale, height: 1.4, color: ink.withValues(alpha: 0.6));
    Widget heading(String text) => Padding(
          padding: EdgeInsets.fromLTRB(DesignMetrics.gutter * scale, 0, DesignMetrics.gutter * scale, 6 * scale),
          child: Text(
            text,
            style: TextStyle(fontSize: 13 * scale, fontWeight: FontWeight.w600, color: ink.withValues(alpha: 0.6)),
          ),
        );

    return Scaffold(
      body: Obx(() {
        saver.meterVersion.value; // rebuilt as data comes in
        final now = saver.clock();
        final month = saver.meter.month(now);
        final days = saver.meter.lastDays(now, 14);
        final on = saver.active.value;
        return Column(
          children: <Widget>[
            AppHeader(
              title: 'Data saver',
              subtitle: on
                  ? 'On now (${saver.network.value.label}${saver.metered.value ? ', metered' : ''})'
                  : 'Off now',
              onBack: () => Get.back<void>(),
            ),
            Expanded(
              child: TopFade(
                child: ListView(
                  padding: EdgeInsets.only(top: 8 * scale, bottom: 24 * scale),
                  children: <Widget>[
                    AppGroup(
                      rows: <Widget>[
                        AppRow(
                          icon: Icons.data_saver_on_rounded,
                          tint: ColorConstants.tileDownloads,
                          label: 'Mode',
                          value: settings.dataSaverMode.value.label,
                          onTap: pickMode,
                        ),
                      ],
                    ),
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        DesignMetrics.gutter * scale,
                        8 * scale,
                        DesignMetrics.gutter * scale,
                        0,
                      ),
                      child: Text(
                        'Only waste is cut, the picture stays the same: the smallest video format your '
                        'phone plays in hardware, about 40 s read ahead, no more pixels than the player shows, '
                        'and no picture while it can\'t be seen.',
                        style: note(),
                      ),
                    ),
                    SizedBox(height: 18 * scale),
                    AppGroup(
                      title: 'This month',
                      rows: <Widget>[
                        AppRow(
                          icon: Icons.swap_vert_rounded,
                          tint: ColorConstants.tileVideo,
                          label: 'Used by videos',
                          value: Formatters.bytes(month.used),
                          showChevron: false,
                        ),
                        AppRow(
                          icon: Icons.signal_cellular_alt_rounded,
                          tint: ColorConstants.tileTimer,
                          label: NetworkKind.mobile.label,
                          value: Formatters.bytes(month.byKind[NetworkKind.mobile]!),
                          showChevron: false,
                        ),
                        AppRow(
                          icon: Icons.wifi_rounded,
                          tint: ColorConstants.tileShare,
                          label: 'Wi-Fi & other',
                          value: Formatters.bytes(month.byKind[NetworkKind.wifi]! + month.byKind[NetworkKind.other]!),
                          showChevron: false,
                        ),
                        AppRow(
                          icon: Icons.savings_rounded,
                          tint: ColorConstants.tileEqualizer,
                          label: 'Saved',
                          value: Formatters.bytes(month.saved),
                          showChevron: false,
                        ),
                      ],
                    ),
                    if (month.saved > 0)
                      Padding(
                        padding: EdgeInsets.fromLTRB(DesignMetrics.gutter * scale, 8 * scale, DesignMetrics.gutter * scale, 0),
                        child: Text(
                          [
                            if (month.byReason.codec > 0) 'smaller format ${Formatters.bytes(month.byReason.codec)}',
                            if (month.byReason.resolution > 0)
                              'size to fit the player ${Formatters.bytes(month.byReason.resolution)}',
                            if (month.byReason.audioOnly > 0)
                              'no hidden picture ${Formatters.bytes(month.byReason.audioOnly)}',
                          ].join(' · '),
                          style: note(),
                        ),
                      ),
                    SizedBox(height: 18 * scale),
                    heading('Last 14 days'),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: DesignMetrics.gutter * scale),
                      child: _DayBars(days: days, ink: ink, scale: scale),
                    ),
                    if (saver.meter.videos.isNotEmpty) ...<Widget>[
                      SizedBox(height: 18 * scale),
                      heading('Recent videos'),
                      for (final v in saver.meter.videos.take(20))
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.symmetric(horizontal: DesignMetrics.gutter * scale),
                          leading: Icon(Icons.smart_display_outlined, color: ink.withValues(alpha: 0.6)),
                          title: Text(v.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                            '${Formatters.bytes(v.used)} used'
                            '${v.saved > 0 ? ' · ${Formatters.bytes(v.saved)} saved' : ''}',
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        );
      }),
    );
  }
}

/// One bar per day: its height what streams used (mobile data darker), the saved part on top, lighter.
class _DayBars extends StatelessWidget {
  const _DayBars({required this.days, required this.ink, required this.scale});

  final List<({DateTime day, int used, int mobile, int saved})> days;
  final Color ink;
  final double scale;

  @override
  Widget build(BuildContext context) {
    final most = days.fold<int>(0, (m, d) => d.used + d.saved > m ? d.used + d.saved : m);
    final height = 96 * scale;
    final bar = height - scale; // under the baseline
    final accent = Theme.of(context).colorScheme.primary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(
          height: height,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              for (final d in days)
                Expanded(
                  child: Tooltip(
                    message: '${d.day.day}/${d.day.month}: ${Formatters.bytes(d.used)} used'
                        '${d.saved > 0 ? ', ${Formatters.bytes(d.saved)} saved' : ''}',
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 2 * scale),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: <Widget>[
                          if (most > 0 && d.saved > 0)
                            Container(height: bar * d.saved / most, color: accent.withValues(alpha: 0.3)),
                          if (most > 0 && d.used > d.mobile)
                            Container(height: bar * (d.used - d.mobile) / most, color: ink.withValues(alpha: 0.35)),
                          if (most > 0 && d.mobile > 0) Container(height: bar * d.mobile / most, color: accent),
                          Container(height: scale, color: ink.withValues(alpha: 0.2)),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        SizedBox(height: 6 * scale),
        Text(
          most == 0 ? 'Nothing streamed yet' : 'Mobile data · Wi-Fi & other · saved',
          style: TextStyle(fontSize: 12 * scale, color: ink.withValues(alpha: 0.6)),
        ),
      ],
    );
  }
}
