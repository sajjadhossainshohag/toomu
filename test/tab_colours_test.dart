// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iconsax_flutter/iconsax_flutter.dart';
import 'package:toomu/app/core/theme/app_theme.dart';
import 'package:toomu/app/core/theme/art_palette.dart';
import 'package:toomu/app/core/theme/brand_colors.dart';
import 'package:toomu/app/modules/home/home_tabs.dart';
import 'package:toomu/app/widgets/app_bottom_nav.dart';
import 'package:toomu/app/widgets/brand_theme.dart';
import 'package:toomu/app/widgets/track_artwork.dart';

void main() {
  test('songs without a picture get many colours, each title always the same one', () {
    final titles = [for (var i = 0; i < 40; i++) 'Song number $i'];
    final colours = {for (final t in titles) ArtPalette.of(t).colors.first};
    expect(colours.length, greaterThanOrEqualTo(6), reason: 'not one purple for every song');
    expect(ArtPalette.of('Jala Jala').colors, ArtPalette.of('Jala Jala').colors);
  });

  testWidgets('the placeholder cover uses its song\'s colours', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      home: const ArtworkPlaceholder(seed: 'Duti Mone'),
    ));
    final box = tester.widget<Container>(find.byType(Container).first).decoration! as BoxDecoration;
    expect((box.gradient! as LinearGradient).colors, ArtPalette.of('Duti Mone').colors);
  });

  test('each tab has its own colour, not the app\'s one blue/purple', () {
    final colours = {for (final t in HomeTabs.all) t.nav.color};
    expect(colours.length, HomeTabs.all.length);
    expect(colours, isNot(contains(null)));
  });

  testWidgets('a tab\'s accent reaches its buttons through BrandTheme', (tester) async {
    late BrandColors seen;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      home: BrandTheme(
        brand: BrandColors.sunset,
        child: Builder(builder: (c) {
          seen = BrandColors.of(c);
          return const SizedBox();
        }),
      ),
    ));
    expect(seen.primary, BrandColors.sunset.primary);
  });

  testWidgets('the picked tab\'s icon wears its own colour in the bar', (tester) async {
    const items = [
      AppNavItem(label: 'Home', icon: Iconsax.home_2_copy, activeIcon: Iconsax.home_2, color: Colors.purple),
      AppNavItem(label: 'Music', icon: Iconsax.music_copy, activeIcon: Iconsax.music, color: Colors.orange),
    ];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      home: Scaffold(bottomNavigationBar: AppBottomNav(items: items, index: 1, onTap: (_) {})),
    ));
    expect(tester.widget<Icon>(find.byIcon(Iconsax.music)).color, Colors.orange);
  });
}
