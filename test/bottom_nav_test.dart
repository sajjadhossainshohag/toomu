// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iconsax_flutter/iconsax_flutter.dart';
import 'package:toomu/app/core/theme/app_theme.dart';
import 'package:toomu/app/core/theme/design_metrics.dart';
import 'package:toomu/app/core/utils/device_profile.dart';
import 'package:toomu/app/widgets/app_bottom_nav.dart';

const _items = [
  AppNavItem(label: 'Home', icon: Iconsax.home_2_copy, activeIcon: Iconsax.home_2),
  AppNavItem(label: 'Downloads', icon: Iconsax.document_download_copy, activeIcon: Iconsax.document_download),
  AppNavItem(label: 'Videos', icon: Iconsax.video_play_copy, activeIcon: Iconsax.video_play),
  AppNavItem(label: 'Music', icon: Iconsax.music_copy, activeIcon: Iconsax.music),
  AppNavItem(label: 'Settings', icon: Iconsax.setting_2_copy, activeIcon: Iconsax.setting_2),
];

void main() {
  for (final width in [320.0, 393.0]) {
    testWidgets('5 tabs fit at ${width.toInt()} dp with any tab selected (no overflow)', (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (var i = 0; i < _items.length; i++) {
        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            bottomNavigationBar: AppBottomNav(items: _items, index: i, onTap: (_) {}),
          ),
        ));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'tab $i selected');
        expect(find.byTooltip('Downloads'), findsOneWidget);
      }
    });
  }

  testWidgets('low-end phones: a solid bar, no blur of the page behind it', (tester) async {
    addTearDown(() => DeviceProfile.lowEnd = false);
    for (final low in [true, false]) {
      DeviceProfile.lowEnd = low;
      await tester.pumpWidget(MaterialApp(
        key: ValueKey(low),
        home: Scaffold(bottomNavigationBar: AppBottomNav(items: _items, index: 0, onTap: (_) {})),
      ));
      expect(tester.widget<BackdropFilter>(find.byType(BackdropFilter)).enabled, !low);
    }
  });

  testWidgets('like Instagram: icons only on a round floating bar, the picked one on a soft pill', (tester) async {
    tester.view.physicalSize = const Size(393, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var tapped = -1;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      home: Scaffold(bottomNavigationBar: AppBottomNav(items: _items, index: 0, onTap: (i) => tapped = i)),
    ));
    for (final it in _items) {
      expect(find.text(it.label), findsNothing, reason: 'no labels under the icons');
      expect(find.byTooltip(it.label), findsOneWidget, reason: 'a long press still names it');
    }
    expect(find.byIcon(Iconsax.home_2), findsOneWidget, reason: 'the picked tab shows its filled icon');
    final bar = tester.getRect(find.byKey(AppBottomNav.barKey));
    expect(bar.left, greaterThan(8), reason: 'floating, not edge to edge');
    expect(bar.height, lessThan(72));
    final pill = tester.getRect(find.byKey(AppBottomNav.pillKey));
    expect(pill.width, greaterThan(pill.height), reason: 'a pill, wider than tall');
    expect(pill.center.dx, lessThan(393 / 5), reason: 'under the first tab');

    await tester.tap(find.byTooltip('Music'));
    expect(tapped, 3);
  });

  testWidgets('the bar floats see-through over the page, with no black strip, and the last row scrolls above it', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark,
      home: Scaffold(
        extendBody: true,
        body: Builder(
          builder: (context) => ListView(
            padding: EdgeInsets.only(bottom: context.navInset),
            children: [for (var i = 0; i < 30; i++) SizedBox(height: 60, child: Text('row $i'))],
          ),
        ),
        bottomNavigationBar: AppBottomNav(items: _items, index: 1, onTap: (_) {}),
      ),
    ));
    expect(find.byType(BackdropFilter), findsOneWidget, reason: 'the page shows blurred through the bar');
    final bar = tester.getRect(find.byKey(AppBottomNav.barKey));
    expect(tester.getRect(find.text('row 12')).top, greaterThan(bar.top - 60), reason: 'rows run under the bar');

    await tester.drag(find.byType(ListView), const Offset(0, -5000));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.text('row 29')).bottom, lessThanOrEqualTo(bar.top), reason: 'the last row clears the bar');
  });
}
