import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/video_frame_rate.dart';
import 'package:toomu/app/services/video_session_service.dart';

void main() {
  test("the health line says the video's own size and frame rate before the screen's", () {
    final line = VideoSessionService.healthLine(
      after: '23 min',
      hwdec: 'mediacodec-copy',
      dropped: '0',
      decoderDropped: '0',
      memoryMb: 484,
      heat: 'warm (light)',
      battery: 'battery 734 mA (14.8%/h)',
      video: VideoFrameRate.healthPart(width: 1920, height: 1080, fps: 30),
      frames: 'screen 60 Hz, 60 frames/s drawn, raster 3.2 ms avg',
    );
    expect(line,
        endsWith('battery 734 mA (14.8%/h); video 1920x1080 30 fps; screen 60 Hz, 60 frames/s drawn, raster 3.2 ms avg'));
  });

  test("mpv's frame rate: the file's, else the measured one; film and NTSC rates keep their decimals", () {
    expect(VideoFrameRate.parse('30.000000', '29.9'), 30);
    expect(VideoFrameRate.parse('', '23.976'), 23.976);
    expect(VideoFrameRate.parse(null, null), isNull);
    expect(VideoFrameRate.parse('1.000000'), isNull, reason: "a song's cover picture is not a video");
    expect(VideoFrameRate.label(30), '30');
    expect(VideoFrameRate.label(59.999), '60');
    expect(VideoFrameRate.label(23.976), '23.98');
    expect(VideoFrameRate.label(29.97), '29.97');
    expect(VideoFrameRate.label(24.5), '24.5');
    expect(VideoFrameRate.healthPart(), isNull);
    expect(VideoFrameRate.healthPart(width: 1280, height: 720), 'video 1280x720');
    expect(VideoFrameRate.healthPart(fps: 25), 'video 25 fps');
  });

  test('the screen follows the video only while it plays full screen with its picture on', () {
    double? wanted({
      bool android = true,
      bool playing = true,
      bool fullScreen = true,
      bool inPip = false,
      bool pictureOn = true,
      double? fps = 30,
    }) =>
        VideoFrameRate.wanted(
            android: android, playing: playing, fullScreen: fullScreen, inPip: inPip, pictureOn: pictureOn, fps: fps);
    expect(wanted(), 30);
    expect(wanted(playing: false), isNull, reason: 'paused: the controls are up, the app runs at its usual rate');
    expect(wanted(fullScreen: false), isNull, reason: 'the watch page scrolls');
    expect(wanted(inPip: true), isNull, reason: 'a PiP window leaves the rate to the app in front');
    expect(wanted(pictureOn: false), isNull);
    expect(wanted(fps: null), isNull);
    expect(wanted(android: false), isNull);
  });
}
