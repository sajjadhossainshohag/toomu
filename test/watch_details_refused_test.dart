import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:toomu/app/data/providers/youtube/watch_next.dart';
import 'package:toomu/app/data/providers/youtube_provider.dart';
import 'package:toomu/app/modules/video_player/controllers/watch_details_controller.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

/// A video that played, with "This video can't be downloaded (private, age-restricted or blocked in your
/// region)" under it, signed in or not: YouTube refused the details page, and nothing else was asked.
/// Every page request of youtube_explode is turned away.
YoutubeHttpClient _refused() => YoutubeHttpClient(
    MockClient((_) async => throw VideoUnavailableException.unavailable(VideoId('6YsRShHwSHk'))));

/// YouTube's "next" answer, in the shape its website gets (checked against a live one).
Map<String, Object?> _answer({bool details = true}) => {
      'contents': {
        'twoColumnWatchNextResults': {
          'results': {
            'results': {
              'contents': [
                if (details) ...[
                  {
                    'videoPrimaryInfoRenderer': {
                      'title': {
                        'runs': [
                          {'text': 'Poriborton '},
                          {'text': '(new song)'},
                        ],
                      },
                      'viewCount': {
                        'videoViewCountRenderer': {
                          'viewCount': {'simpleText': '1,234,567 views'},
                        },
                      },
                      'dateText': {'simpleText': 'Dec 20, 2026'},
                      'relativeDateText': {'simpleText': '6 days ago'},
                    },
                  },
                  {
                    'videoSecondaryInfoRenderer': {
                      'owner': {
                        'videoOwnerRenderer': {
                          'title': {
                            'runs': [
                              {'text': 'Poriborton Music'},
                            ],
                          },
                          'navigationEndpoint': {
                            'browseEndpoint': {'browseId': 'UC4QobU6STFB0P71PMvOGN5A'},
                          },
                        },
                      },
                      'attributedDescription': {'content': 'A new song.\nListen.'},
                    },
                  },
                ],
              ],
            },
          },
        },
      },
    };

class _Next extends WatchNext {
  _Next({this.details = true});

  final bool details;

  @override
  Future<WatchNextPage> next(String videoId) async => WatchNext.parseNext(_answer(details: details), videoId);
}

void main() {
  test('details refused: they come from the answer that brings Up next', () async {
    final provider = YoutubeProvider(http: _refused(), watchNext: _Next());
    final v = await provider.video('6YsRShHwSHk');
    expect(v.id.value, '6YsRShHwSHk');
    expect(v.title, 'Poriborton (new song)');
    expect(v.author, 'Poriborton Music');
    expect(v.channelId.value, 'UC4QobU6STFB0P71PMvOGN5A');
    expect(v.engagement.viewCount, 1234567);
    expect(v.uploadDateRaw, '6 days ago');
    expect(v.description, 'A new song.\nListen.');
  });

  test('nothing anywhere (a removed video): the error does not talk about downloading', () async {
    final c = WatchDetailsController('6YsRShHwSHk', YoutubeProvider(http: _refused(), watchNext: _Next(details: false)));
    await c.load();
    expect(c.video.value, isNull);
    expect(c.error.value, "YouTube didn't give this video's details.");
  });
}
