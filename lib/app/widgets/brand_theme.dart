// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../core/theme/brand_colors.dart';

/// Gives [child] its own brand colours (a tab's accent): buttons, chips, pills and badges below follow them.
class BrandTheme extends StatelessWidget {
  const BrandTheme({required this.brand, required this.child, super.key});

  final BrandColors brand;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        colorScheme: theme.colorScheme.copyWith(primary: brand.primary, secondary: brand.accent),
        progressIndicatorTheme: ProgressIndicatorThemeData(color: brand.primary),
        textSelectionTheme: TextSelectionThemeData(cursorColor: brand.primary),
        extensions: ({...theme.extensions}..[BrandColors] = brand).values,
      ),
      child: child,
    );
  }
}
