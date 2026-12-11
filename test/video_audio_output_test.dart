import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/services/video_session_service.dart';

void main() {
  test('movie 5.1 audio reaches Android whole, so it is mixed to stereo as in VLC and MX Player (bass and voices kept)',
      () {
    // media_kit's OpenSL ES output takes stereo only: mpv then mixed 5.1 down itself and dropped the bass
    // (LFE) channel. AudioTrack, VLC's output, takes 5.1 and lets Android mix it, bass included.
    expect(VideoSessionService.androidAudioOptions, {
      'ao': 'audiotrack,opensles',
      'audio-channels': 'auto',
    });
  });
}
