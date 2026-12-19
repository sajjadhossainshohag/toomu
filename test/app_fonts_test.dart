import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/theme/app_theme.dart';
import 'package:toomu/app/modules/youtube/views/yt_look.dart';

void main() {
  test('body text is Inter and headings Outfit, both with a Bangla fallback', () {
    final t = AppTheme.dark.textTheme;
    expect(t.bodyMedium!.fontFamily, 'Inter');
    expect(t.titleMedium!.fontFamily, 'Inter');
    expect(t.labelLarge!.fontFamily, 'Inter');
    expect(t.headlineSmall!.fontFamily, 'Outfit');
    expect(t.titleLarge!.fontFamily, 'Outfit');
    for (final s in [t.bodyMedium!, t.headlineSmall!]) {
      expect(s.fontFamilyFallback, ['Hind Siliguri']);
    }
  });

  testWidgets('the YouTube tab writes in Roboto, even text styled by hand', (tester) async {
    late BuildContext inside;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light,
      home: Scaffold(
        body: YtLook(
          child: Builder(builder: (c) {
            inside = c;
            return const Text('Trending', style: TextStyle(fontSize: 14));
          }),
        ),
      ),
    ));
    expect(Theme.of(inside).textTheme.bodyMedium!.fontFamily, 'Roboto');
    expect(Theme.of(inside).textTheme.titleLarge!.fontFamily, 'Roboto');
    final text = tester.widget<RichText>(find.descendant(of: find.text('Trending'), matching: find.byType(RichText)));
    expect(text.text.style!.fontFamily, 'Roboto');
    expect(text.text.style!.fontFamilyFallback, ['Hind Siliguri']);
  });

  test('every font family the app names is bundled', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    for (final family in ['Inter', 'Outfit', 'Hind Siliguri', 'Roboto']) {
      expect(pubspec, contains('- family: $family\n'), reason: family);
    }
    for (final m in RegExp(r'asset: (assets/fonts/\S+\.ttf)').allMatches(pubspec)) {
      expect(File(m.group(1)!).existsSync(), isTrue, reason: m.group(1));
    }
  });
}
