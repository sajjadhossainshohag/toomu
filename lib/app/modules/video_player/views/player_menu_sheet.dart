// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../core/theme/brand_colors.dart';
import '../../../core/theme/color_constants.dart';
import '../../../core/theme/design_metrics.dart';
import '../../../widgets/option_sheet.dart';

/// What a row of the player's ⋮ sheet does: the controller acts on the one picked.
enum PlayerMenuAction { quality, speed, subtitles, audioTrack, audioOnly, backgroundPlay, pip, watchTogether, tv }

/// One row of the ⋮ sheet: icon, label and, on the right, the current value ("1080p", "Normal", "Off").
class PlayerMenuEntry {
  const PlayerMenuEntry({
    required this.action,
    required this.icon,
    required this.label,
    this.value,
    this.group = 0,
    this.active = false,
  });

  final PlayerMenuAction action;
  final IconData icon;
  final String label;
  final String? value;

  /// Rows of another group are set apart by a divider.
  final int group;

  /// On (background play, a room): the icon in the brand accent.
  final bool active;
}

/// The player's ⋮ sheet, like YouTube's: everything that isn't needed every day, one row each. A sub-choice
/// (quality, speed, …) opens its own picker after this sheet closes.
class PlayerMenuSheet extends StatelessWidget {
  const PlayerMenuSheet({required this.entries, super.key});

  final List<PlayerMenuEntry> entries;

  /// Full screen on a wide screen: the sheet stays phone-wide, centred, instead of a row stretched across.
  static const maxWidth = 560.0;

  static Future<PlayerMenuAction?> show(List<PlayerMenuEntry> entries) => Get.bottomSheet<PlayerMenuAction>(
    PlayerMenuSheet(entries: entries),
    isScrollControlled: true,
  );

  @override
  Widget build(BuildContext context) => Center(
    heightFactor: 1,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: maxWidth),
      child: AppSheet(
        title: 'More',
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (final (i, e) in entries.indexed) ...<Widget>[
                if (i > 0 && entries[i - 1].group != e.group) const Divider(height: 9),
                _Row(entry: e),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

class _Row extends StatelessWidget {
  const _Row({required this.entry});

  final PlayerMenuEntry entry;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final ink = ColorConstants.textOn(context.isDark);
    final value = entry.value;
    return Semantics(
      button: true,
      child: InkWell(
        onTap: () => Get.back(result: entry.action),
        borderRadius: BorderRadius.circular(12 * scale),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 10 * scale, horizontal: 4 * scale),
            child: Row(
              children: <Widget>[
                Icon(
                  entry.icon,
                  size: 24 * scale,
                  color: entry.active ? BrandColors.of(context).accent : ink.withValues(alpha: 0.85),
                ),
                SizedBox(width: 18 * scale),
                Expanded(
                  flex: 3,
                  child: Text(
                    entry.label,
                    style: TextStyle(fontSize: 15 * scale, fontWeight: FontWeight.w500, letterSpacing: 0, color: ink),
                  ),
                ),
                if (value != null) ...<Widget>[
                  SizedBox(width: 12 * scale),
                  // Right-aligned against the arrow, so every value and arrow sits in one column; a long value (an
                  // audio track's name) takes at most 2/5 of the row and gives way to the label.
                  Expanded(
                    flex: 2,
                    child: Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: TextStyle(
                        fontSize: 14 * scale,
                        fontWeight: FontWeight.w500,
                        letterSpacing: 0,
                        color: ink.withValues(alpha: 0.6),
                      ),
                    ),
                  ),
                ],
                SizedBox(width: 4 * scale),
                Icon(Icons.chevron_right_rounded, size: 20 * scale, color: ink.withValues(alpha: 0.4)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
