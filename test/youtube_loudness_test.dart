import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:toomu/app/core/utils/youtube_loudness.dart';
import 'package:toomu/app/data/providers/youtube_provider.dart';

/// YouTube turns loud videos down to the same level; Toomu played them as they are, so one video was much
/// louder than the next.
void main() {
  setUp(YoutubeLoudness.clear);

  const loud = '{"streamingData":{"adaptiveFormats":[{"itag":251,"loudnessDb":1.5}]},'
      '"playerConfig":{"audioConfig":{"loudnessDb":6.2,"perceptualLoudnessDb":-7.8,"enablePerFormatLoudness":true}}}';

  test('a loud YouTube video is turned down by its loudness, as YouTube does', () {
    YoutubeLoudness.remember('loudvideo01', loud);
    expect(YoutubeLoudness.gainDb('loudvideo01'), -6.2);
    expect(YoutubeLoudness.mpvFilter('loudvideo01'), 'lavfi=[volume=-6.20dB]');
  });

  test('a quiet video is not boosted, and an unknown one is left as it is', () {
    YoutubeLoudness.remember('quietvideo1', '{"playerConfig":{"audioConfig":{"loudnessDb":-4.5}}}');
    expect(YoutubeLoudness.gainDb('quietvideo1'), 0);
    expect(YoutubeLoudness.mpvFilter('quietvideo1'), '');
    expect(YoutubeLoudness.mpvFilter('neverseen01'), '');
    expect(YoutubeLoudness.mpvFilter(null), '');
  });

  test("the lookup's player answers are read for their loudness", () async {
    final client = YoutubeHttp(MockClient((req) async => http.Response(loud, 200, request: req)));
    await client.postString(
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
      body: {'videoId': 'loudvideo01'},
    );
    expect(YoutubeLoudness.gainDb('loudvideo01'), -6.2);
  });
}
