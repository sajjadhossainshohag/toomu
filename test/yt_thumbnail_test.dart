import 'package:cached_network_image/cached_network_image.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/modules/youtube/views/widgets/video_card.dart';
import 'package:toomu/app/modules/youtube/views/widgets/video_row.dart';
import 'package:toomu/app/widgets/yt_thumbnail.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

/// Feed thumbnails looked blurry: a 480×360 picture (480×270 of it the video) stretched over a 1080 px wide
/// phone screen, and lists showed 320×180 pictures in 480 px boxes.
void main() {
  test('a feed card on a phone gets the 1280×720 picture, a list row the 480 one, a small box the 320 one', () {
    expect(YtThumbnails.chain('aaaaaaaaaaa', 1080).first, 'https://i.ytimg.com/vi/aaaaaaaaaaa/hq720.jpg');
    expect(YtThumbnails.chain('aaaaaaaaaaa', 480).first, endsWith('/hqdefault.jpg'));
    expect(YtThumbnails.chain('aaaaaaaaaaa', 300).first, endsWith('/mqdefault.jpg'));
  });

  test('an old video without the 1280 picture falls back to the smaller ones', () {
    expect(YtThumbnails.chain('aaaaaaaaaaa', 1080).skip(1).map((u) => u.split('/').last), [
      'hqdefault.jpg',
      'mqdefault.jpg',
    ]);
  });

  testWidgets('the thumbnail picks by the size it is shown at, on a 3× phone', (tester) async {
    tester.view
      ..devicePixelRatio = 3
      ..physicalSize = const Size(1080, 2400);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        home: Column(
          children: <Widget>[
            SizedBox(width: 360, height: 202, child: YtThumbnail(videoId: 'aaaaaaaaaaa')),
            SizedBox(width: 160, height: 90, child: YtThumbnail(videoId: 'bbbbbbbbbbb')),
          ],
        ),
      ),
    );
    final urls = tester.widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage)).map((i) => i.imageUrl);
    expect(urls, ['https://i.ytimg.com/vi/aaaaaaaaaaa/hq720.jpg', 'https://i.ytimg.com/vi/bbbbbbbbbbb/hqdefault.jpg']);
  });

  testWidgets('feed cards and list rows are not blurry on a 3× phone', (tester) async {
    tester.view
      ..devicePixelRatio = 3
      ..physicalSize = const Size(1080, 2400);
    addTearDown(tester.view.reset);
    Video v(String id) => Video(VideoId(id), 'T', 'C', ChannelId('UC${'b' * 22}'), null, '1 day ago', null, '',
        const Duration(minutes: 3), ThumbnailSet(id), null, const Engagement(1, null, null), false);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: <Widget>[
              VideoCard(video: v('aaaaaaaaaaa'), onTap: () {}),
              VideoRow(video: v('bbbbbbbbbbb'), onTap: () {}),
            ],
          ),
        ),
      ),
    );
    final urls = tester.widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage)).map((i) => i.imageUrl).toList();
    expect(urls, contains('https://i.ytimg.com/vi/aaaaaaaaaaa/hq720.jpg'), reason: 'card');
    expect(urls, contains('https://i.ytimg.com/vi/bbbbbbbbbbb/hqdefault.jpg'), reason: 'row: 160 × 3 = 480 px');
  });
}
