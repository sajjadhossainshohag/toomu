import 'dart:ui' show ImageFilter;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../core/theme/color_constants.dart';
import '../core/theme/design_metrics.dart';
import '../core/utils/device_profile.dart';

class AppNavItem {
  const AppNavItem({required this.label, required this.icon, required this.activeIcon, this.color});

  /// The tab's own colour: its icon when picked, and the pill's tint.
  final Color? color;

  final String label;

  /// Outline icon (inactive) and filled icon (active).
  final IconData icon;
  final IconData activeIcon;
}

/// Floating bottom bar like Instagram's: a round pill a little above the bottom edge, icons only (a long press
/// names them), the picked tab's filled icon on a soft grey pill that slides there.
class AppBottomNav extends StatelessWidget {
  const AppBottomNav({
    required this.items,
    required this.index,
    required this.onTap,
    this.badges = const <int>[],
    super.key,
  });

  final List<AppNavItem> items;
  final int index;
  final ValueChanged<int> onTap;
  final List<int> badges;

  @visibleForTesting
  static const barKey = ValueKey('nav bar');
  @visibleForTesting
  static const pillKey = ValueKey('nav pill');

  static const _motion = Duration(milliseconds: 260);

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;
    final bool dark = context.isDark;
    final Color ink = ColorConstants.textOn(dark);
    final double height = 60 * scale;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(20 * scale, 4 * scale, 20 * scale, 10 * scale),
        child: ClipRRect(
          key: barKey,
          borderRadius: BorderRadius.circular(height / 2),
          // See-through like Instagram's: the page shows blurred under the bar.
          child: BackdropFilter(
            enabled: !DeviceProfile.lowEnd, // blurred again on every scrolled frame: too much for weak GPUs
            filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: Container(
              height: height,
              padding: EdgeInsets.all(6 * scale),
              decoration: BoxDecoration(
                color: (dark ? const Color(0xFF1E1E22) : ColorConstants.white).withValues(alpha: DeviceProfile.lowEnd ? 0.96 : (dark ? 0.72 : 0.8)),
                borderRadius: BorderRadius.circular(height / 2),
                border: Border.all(color: ink.withValues(alpha: dark ? 0.1 : 0.08)),
              ),
              child: LayoutBuilder(
                builder: (context, c) {
                  final slot = c.maxWidth / items.length;
                  return Stack(
                    children: <Widget>[
                      // The picked tab's pill, sliding from tab to tab.
                      AnimatedPositioned(
                        duration: _motion,
                        curve: Curves.easeOutCubic,
                        left: slot * index,
                        top: 0,
                        bottom: 0,
                        width: slot,
                        child: Container(
                          key: pillKey,
                          decoration: BoxDecoration(
                            color: (items[index].color ?? ink).withValues(alpha: dark ? 0.2 : 0.14),
                            borderRadius: BorderRadius.circular(height / 2),
                          ),
                        ),
                      ),
                      Row(
                        children: <Widget>[
                          for (int i = 0; i < items.length; i++)
                            Expanded(
                              child: _NavSlot(
                                item: items[i],
                                active: i == index,
                                badge: i < badges.length ? badges[i] : 0,
                                onTap: () => onTap(i),
                              ),
                            ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavSlot extends StatelessWidget {
  const _NavSlot({required this.item, required this.active, required this.badge, required this.onTap});

  final AppNavItem item;
  final bool active;
  final int badge;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final double scale = context.scale;
    final bool dark = context.isDark;
    final Color ink = ColorConstants.textOn(dark);

    return Semantics(
      button: true,
      selected: active,
      label: badge > 0 ? '${item.label}, $badge' : item.label,
      excludeSemantics: true,
      child: Tooltip(
        message: item.label,
        child: InkResponse(
          onTap: onTap,
          radius: 30 * scale,
          child: Center(
            child: Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                AnimatedSwitcher(
                  duration: AppBottomNav._motion,
                  transitionBuilder: (child, anim) => ScaleTransition(scale: anim, child: child),
                  child: Icon(
                    active ? item.activeIcon : item.icon,
                    key: ValueKey<bool>(active),
                    size: 26 * scale,
                    color: active ? (item.color ?? ink) : ink.withValues(alpha: 0.75),
                  ),
                ),
                if (badge > 0)
                  Positioned(
                    top: -5 * scale,
                    right: -9 * scale,
                    child: Container(
                      constraints: BoxConstraints(minWidth: 17 * scale),
                      padding: EdgeInsets.symmetric(horizontal: 4 * scale, vertical: 1 * scale),
                      decoration: BoxDecoration(
                        color: ColorConstants.premium,
                        borderRadius: BorderRadius.circular(9 * scale),
                        border: Border.all(color: ColorConstants.surfaceOn(dark), width: 2 * scale),
                      ),
                      child: Text(
                        '$badge',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 10 * scale,
                          fontWeight: FontWeight.w800,
                          color: ColorConstants.white,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
