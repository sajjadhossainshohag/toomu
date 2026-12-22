import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/data/providers/youtube_provider.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

// A search result as YouTube sends it for Shorts (and live videos): the view count as text runs
// ({"text": …} maps) rather than one simpleText. youtube_explode_dart called its Map extension on
// these runs typed dynamic, which fails at run time (NoSuchMethodError: no method 'getT').
Map<String, dynamic> _video(String id, String title, Map<String, dynamic> views, {String? length}) => {
  'videoRenderer': {
    'videoId': id,
    'title': {
      'runs': [
        {'text': title},
      ],
    },
    'ownerText': {
      'runs': [
        {
          'text': 'Rumki Shorts',
          'navigationEndpoint': {
            'browseEndpoint': {'browseId': 'UC${'r' * 22}'},
          },
        },
      ],
    },
    'lengthText': ?length == null ? null : {'simpleText': length},
    'viewCountText': views,
    'thumbnail': {
      'thumbnails': [
        {'url': 'https://i.ytimg.com/vi/$id/hq720.jpg', 'width': 720, 'height': 404},
      ],
    },
    'publishedTimeText': {'simpleText': '2 days ago'},
  },
};

final _results = {
  'estimatedResults': '2',
  'contents': {
    'twoColumnSearchResultsRenderer': {
      'primaryContents': {
        'sectionListRenderer': {
          'contents': [
            {
              'itemSectionRenderer': {
                'contents': [
                  _video('aaaaaaaaaaa', 'Dal in 30 seconds', {
                    'runs': [
                      {'text': '1,234'},
                      {'text': ' views'},
                    ],
                  }, length: '0:30'),
                  _video('bbbbbbbbbbb', 'Cooking live', {
                    'runs': [
                      {'text': '56'},
                      {'text': ' watching'},
                    ],
                  }),
                ],
              },
            },
          ],
        },
      },
    },
  },
};

class _FakeYoutube extends YoutubeHttpClient {
  _FakeYoutube([this.padding = 0]);

  /// Real pages are hundreds of KB, which are parsed on another isolate.
  final int padding;

  @override
  Future<String> getString(dynamic url, {Map<String, String> headers = const {}, bool validate = true}) async =>
      '<html><script>/* ${'x' * padding} */</script><script>var ytInitialData = ${jsonEncode(_results)};</script></html>';
}

class _NoData extends _FakeYoutube {
  _NoData(super.padding);

  @override
  Future<String> getString(dynamic url, {Map<String, String> headers = const {}, bool validate = true}) async =>
      '<html><script>/* ${'x' * padding} */</script></html>';
}

void main() {
  test('a page of real size gives the same results as a small one', () async {
    final small = await YoutubeProvider(http: _FakeYoutube()).search('dal');
    final large = await YoutubeProvider(http: _FakeYoutube(300 << 10)).search('dal');
    expect([for (final v in large.videos) '$v'], [for (final v in small.videos) '$v']);
    expect(large.videos, hasLength(2));
  });

  test('a page without results data fails as before, at any size', () async {
    for (final size in [0, 300 << 10]) {
      await expectLater(
        YoutubeProvider(http: _NoData(size)).search('dal'),
        throwsA(isA<TransientFailureException>()),
      );
    }
  });

  test('Shorts load when YouTube sends a view count as text runs', () async {
    final page = await YoutubeProvider(http: _FakeYoutube()).search('dal #shorts');

    expect([for (final v in page.videos) v.title], ['Dal in 30 seconds', 'Cooking live']);
    expect(page.videos.first.duration, const Duration(seconds: 30));
    expect([for (final v in page.videos) v.engagement.viewCount], [1234, 56]);
    expect(page.videos.first.isLive, isFalse);
    expect(page.videos.last.isLive, isTrue, reason: '"watching" marks a live stream');
  });
}
