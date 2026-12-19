// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/brand_colors.dart';
import '../../../core/theme/design_metrics.dart';

/// YouTube's own colours for the YouTube tab and its pages, in place of the app's: near-black (or white) page,
/// grey chips with the picked one inverted, red for its marks.
class YtColors {
  const YtColors._(this.dark);

  static YtColors of(BuildContext context) => YtColors._(context.isDark);

  final bool dark;

  static const red = Color(0xFFFF0033);

  Color get page => dark ? const Color(0xFF0F0F0F) : const Color(0xFFFFFFFF);
  Color get text => dark ? const Color(0xFFF1F1F1) : const Color(0xFF0F0F0F);
  Color get soft => dark ? const Color(0xFFAAAAAA) : const Color(0xFF606060);
  Color get chip => dark ? const Color(0xFF272727) : const Color(0xFFF2F2F2);
  Color get chipOn => text;
  Color get chipOnText => page;
  Color get bone => dark ? const Color(0xFF272727) : const Color(0xFFE5E5E5);
}

/// Paints [child] in YouTube's colours: the page, and the theme's brand colour red (pull to refresh, buttons).
class YtLook extends StatelessWidget {
  const YtLook({required this.child, super.key});

  final Widget child;

  static const _brand = BrandColors(
    primary: YtColors.red,
    accent: YtColors.red,
    gradientStart: YtColors.red,
    gradientEnd: Color(0xFFCC0000),
    pillLight: Color(0xFFFF4E45),
  );

  /// YouTube's own font (Android's system font too), with the app's Bangla
  /// fallback.
  static const String fontFamily = 'Roboto';

  static TextTheme textTheme(TextTheme base) => base.apply(
    fontFamily: fontFamily,
    fontFamilyFallback: AppTheme.fallback,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = YtColors.of(context);
    return Theme(
      data: theme.copyWith(
        textTheme: textTheme(theme.textTheme),
        primaryTextTheme: textTheme(theme.primaryTextTheme),
        scaffoldBackgroundColor: c.page,
        canvasColor: c.page,
        colorScheme: theme.colorScheme.copyWith(primary: YtColors.red, surface: c.page),
        progressIndicatorTheme: const ProgressIndicatorThemeData(color: YtColors.red),
        textSelectionTheme: const TextSelectionThemeData(cursorColor: YtColors.red),
        extensions: ({...theme.extensions}..[BrandColors] = _brand).values,
      ),
      child: ColoredBox(
        color: c.page,
        // Text styled by hand (no family) takes the family from here.
        child: DefaultTextStyle.merge(
          style: const TextStyle(
            fontFamily: fontFamily,
            fontFamilyFallback: AppTheme.fallback,
          ),
          child: child,
        ),
      ),
    );
  }
}
