import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:toomu/app/core/utils/youtube_loudness.dart';
import 'package:toomu/app/data/providers/youtube_provider.dart';
import 'package:toomu/app/services/video_session_service.dart';

/// YouTube turns loud videos down to the same level; Toomu played them as they are, so one video was much
/// louder than the next.
void main() {
  setUp(YoutubeLoudness.clear);

  const loud = '{"streamingData":{"adaptiveFormats":[{"itag":251,"loudnessDb":1.5}]},'
      '"playerConfig":{"audioConfig":{"loudnessDb":6.2,"perceptualLoudnessDb":-7.8,"enablePerFormatLoudness":true}}}';

  test('a loud YouTube video is turned down by its loudness, as YouTube does', () {
    YoutubeLoudness.remember('loudvideo01', loud);
    expect(YoutubeLoudness.gainDb('loudvideo01'), -6.2);
    expect(YoutubeLoudness.mpvVolume('loudvideo01'), '48.98');
  });

  test('a loud YouTube video keeps its sound: it is turned down with the player\'s volume, not an audio filter', () {
    // The phone's mpv (0.36, FFmpeg filters off) has no "volume" filter: "No such filter: 'volume'", the audio
    // chain failed and the video played with no sound.
    YoutubeLoudness.remember('musicvideo1', '{"playerConfig":{"audioConfig":{"loudnessDb":3.95}}}');
    expect(YoutubeLoudness.mpvVolume('musicvideo1'), '63.46');
  });

  test('a quiet video is not boosted, and an unknown one is left as it is', () {
    YoutubeLoudness.remember('quietvideo1', '{"playerConfig":{"audioConfig":{"loudnessDb":-4.5}}}');
    expect(YoutubeLoudness.gainDb('quietvideo1'), 0);
    expect(YoutubeLoudness.mpvVolume('quietvideo1'), '100');
    expect(YoutubeLoudness.mpvVolume('neverseen01'), '100', reason: 'the last loud video\'s volume is undone');
    expect(YoutubeLoudness.mpvVolume(null), '100');
  });

  test("the lookup's player answers are read for their loudness", () async {
    final client = YoutubeHttp(MockClient((req) async => http.Response(loud, 200, request: req)));
    await client.postString(
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
      body: {'videoId': 'loudvideo01'},
    );
    expect(YoutubeLoudness.gainDb('loudvideo01'), -6.2);
  });

  // A realme phone's mpv crashed (SIGSEGV in m_option.c, under filter_destructor ← ao_chain_uninit ← loadfile)
  // as it unloaded the last video: each open set `af` just before the next load, and mpv 0.36 frees the old
  // filter list while the file is torn down. Nothing puts a filter there any more, so opening leaves it alone.
  test('opening a video does not touch mpv\'s audio filters (mpv crashed unloading the last one)', () {
    YoutubeLoudness.remember('loudvideo01', loud);
    final names = [for (final (name, _) in VideoSessionService.openProperties('loudvideo01')) name];
    expect(names, isNot(contains('af')));
    expect(VideoSessionService.openProperties('loudvideo01'), contains(('volume', '48.98')));
  });
}
