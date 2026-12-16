import 'dart:math' as math;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../../core/theme/color_constants.dart';
import '../../../core/theme/design_metrics.dart';

/// The private folder's number pad. Its keys grow to fill the space it's given (the screen's width, the
/// height left under the title), up to a phone-like size on wide windows, and it sits at the bottom of that
/// space so no gap is left under it.
class PinKeypad extends StatelessWidget {
  const PinKeypad({super.key, required this.onDigit, required this.onBackspace, this.extra});

  final ValueChanged<String> onDigit;
  final VoidCallback onBackspace;

  /// The bottom-left key (the fingerprint), when there is one.
  final ({IconData icon, String tooltip, VoidCallback onTap})? extra;

  static const _rows = [
    ['1', '2', '3'],
    ['4', '5', '6'],
    ['7', '8', '9'],
  ];

  /// Height the pad needs at its smallest, for callers deciding whether it must scroll.
  static double minHeight(double scale) => 4 * 56 * scale;

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;
    final Color ink = ColorConstants.textOn(context.isDark);
    return LayoutBuilder(
      builder: (context, box) {
        // Phone-sized on wide windows and tablets too: at most 480 wide, whatever the scale.
        final width = math.min(box.maxWidth, math.min(420 * scale, 480.0));
        final keyWidth = width / 3;
        // Rows as tall as the space allows, but never taller than a key is wide (a key stays round-ish).
        final fit = box.maxHeight.isFinite ? box.maxHeight / 4 : keyWidth * 0.8;
        final keyHeight = math.max(math.min(fit, keyWidth * 0.8), 44 * scale);
        final circle = math.min(keyWidth, keyHeight) * 0.9;

        Widget key(String label, {VoidCallback? onTap, IconData? icon, String? tooltip}) => SizedBox(
          key: label.isEmpty ? null : ValueKey('pin-key-$label'),
          width: keyWidth,
          height: keyHeight,
          child: onTap == null
              ? null
              : Center(
                  child: Tooltip(
                    message: tooltip ?? label,
                    child: Material(
                      color: icon == null ? ink.withValues(alpha: context.isDark ? 0.10 : 0.06) : Colors.transparent,
                      shape: const CircleBorder(),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: onTap,
                        child: SizedBox.square(
                          dimension: circle,
                          child: Center(
                            child: icon != null
                                ? Icon(icon, size: circle * 0.36, color: ink)
                                : Text(
                                    label,
                                    style: TextStyle(fontSize: circle * 0.4, fontWeight: FontWeight.w600, color: ink),
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
        );
        Widget digit(String d) => key(d, onTap: () => onDigit(d));
        final extra = this.extra;

        return Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            width: width,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (final row in _rows) Row(children: [for (final d in row) digit(d)]),
                Row(
                  children: <Widget>[
                    extra == null ? key('') : key('', icon: extra.icon, tooltip: extra.tooltip, onTap: extra.onTap),
                    digit('0'),
                    key('', icon: Icons.backspace_outlined, tooltip: 'Delete digit', onTap: onBackspace),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
