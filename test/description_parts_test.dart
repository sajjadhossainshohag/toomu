// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/description_parts.dart';
import 'package:toomu/app/modules/video_player/views/description_sheet.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

const _desc = '''Learn AI Design: https://youtu.be/r-MPiuOE4W4
Design challenges and more: https://designersmash.com/challenges/2026
See https://example.com/a_(b). And www.nothing.com

2:06 Uploading User Context
1:02:35 Way past the end
At 12:30 PM we met''';

void main() {
  group('DescriptionParts.parse', () {
    final parts = DescriptionParts.parse(_desc, duration: const Duration(minutes: 9, seconds: 58), selfId: 'selfselfse1');

    test('a YouTube video link becomes a card, other links stay blue links, cut like YouTube', () {
      expect(parts.whereType<DescriptionVideo>().map((p) => p.videoId), ['r-MPiuOE4W4']);
      final links = parts.whereType<DescriptionLink>().toList();
      expect(links.map((l) => l.url), ['https://designersmash.com/challenges/2026', 'https://example.com/a_(b)']);
      expect(links.first.label, 'https://designersmash.com/...');
      expect(links.last.label, 'https://example.com/a_(b)', reason: 'short links are shown whole');
    });

    test('punctuation after a link is text, a closing bracket of the link is not', () {
      final i = parts.indexWhere((p) => p is DescriptionLink && p.url.contains('example'));
      expect((parts[i + 1] as DescriptionText).text, startsWith('. And'));
    });

    test('timestamps inside the video seek; past its end or in "12:30 PM" of a short video they stay text', () {
      final times = parts.whereType<DescriptionTime>().toList();
      expect(times.map((t) => t.label), ['2:06']);
      expect(times.single.at, const Duration(minutes: 2, seconds: 6));
    });

    test('the text pieces put back together give the description', () {
      final joined = parts.map((p) => switch (p) {
            DescriptionText(:final text) => text,
            DescriptionLink(:final url) => url,
            DescriptionTime(:final label) => label,
            DescriptionVideo(:final url) => url,
          }).join();
      expect(joined, _desc);
    });

    test("a link to this same video with t= seeks instead of opening it", () {
      final p = DescriptionParts.parse('Jump: https://youtu.be/selfselfse1?t=1m30s', selfId: 'selfselfse1');
      expect(p.whereType<DescriptionTime>().single.at, const Duration(minutes: 1, seconds: 30));
      expect(p.whereType<DescriptionVideo>(), isEmpty);
    });

    test('channel and playlist links are links, not video cards', () {
      final p = DescriptionParts.parse('https://www.youtube.com/@ui https://www.youtube.com/playlist?list=PL123');
      expect(p.whereType<DescriptionVideo>(), isEmpty);
      expect(p.whereType<DescriptionLink>(), hasLength(2));
    });
  });

  testWidgets('the description shows blue timestamps that seek, links that open and a card for a linked video', (
    tester,
  ) async {
    final seeks = <Duration>[];
    final links = <String>[];
    final videos = <String>[];
    final linked = Video(VideoId('r-MPiuOE4W4'), 'Learn AI Design the fast way', 'UI Collective',
        ChannelId('UC${'b' * 22}'), DateTime.now().subtract(const Duration(days: 120)), null, null, '',
        const Duration(minutes: 4), ThumbnailSet('r-MPiuOE4W4'), null, const Engagement(1, null, null), false);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DescriptionBody(
            parts: DescriptionParts.parse(_desc, duration: const Duration(minutes: 10)),
            linked: {'r-MPiuOE4W4': linked},
            onSeek: seeks.add,
            onLink: links.add,
            onVideo: videos.add,
          ),
        ),
      ),
    );
    expect(find.byType(LinkedVideoCard), findsOneWidget);
    expect(find.text('Learn AI Design the fast way'), findsOneWidget);
    expect(find.textContaining('YouTube • UI Collective'), findsOneWidget);
    expect(find.textContaining('https://youtu.be', findRichText: true), findsNothing, reason: 'the card replaces the link');

    await tester.tap(find.byType(LinkedVideoCard));
    expect(videos, ['r-MPiuOE4W4']);

    await tester.tapOnText(find.textRange.ofSubstring('2:06'));
    expect(seeks, [const Duration(minutes: 2, seconds: 6)]);
    await tester.tapOnText(find.textRange.ofSubstring('https://designersmash.com/...'));
    expect(links, ['https://designersmash.com/challenges/2026']);

    final first = tester.widget<Text>(find.byType(Text).first);
    expect(first.textSpan!.toPlainText(), 'Learn AI Design:', reason: 'no empty line left where the link was');
  });
}
