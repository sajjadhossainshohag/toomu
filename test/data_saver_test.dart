import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/data_saver.dart';
import 'package:toomu/app/data/models/youtube_stream.dart';
import 'package:toomu/app/data/models/yt_info.dart';

/// The data saver's rules: when it is on, which stream it plays, how far it reads ahead, which quality the
/// player's view needs, and what counts as saved.
void main() {
  group('on or off', () {
    test('Auto follows a metered network; Always and Off are what they say', () {
      expect(DataSaver.active(DataSaverMode.auto, metered: true, windows: false), isTrue);
      expect(DataSaver.active(DataSaverMode.auto, metered: false, windows: false), isFalse);
      expect(DataSaver.active(DataSaverMode.always, metered: false, windows: false), isTrue);
      expect(DataSaver.active(DataSaverMode.off, metered: true, windows: false), isFalse);
    });

    test('a PC counts as unmetered: only Always turns it on there', () {
      expect(DataSaver.active(DataSaverMode.auto, metered: true, windows: true), isFalse);
      expect(DataSaver.active(DataSaverMode.always, metered: false, windows: true), isTrue);
    });

    test('an unknown stored mode is Auto', () {
      expect(DataSaverMode.parse(null), DataSaverMode.auto);
      expect(DataSaverMode.parse('always'), DataSaverMode.always);
      expect(DataSaverMode.parse('bogus'), DataSaverMode.auto);
    });
  });

  group('codecs', () {
    test('codec names and standard range', () {
      expect(DataSaver.codecOf('avc1.640028'), VideoCodec.h264);
      expect(DataSaver.codecOf('vp09.00.40.08'), VideoCodec.vp9);
      expect(DataSaver.codecOf('vp9'), VideoCodec.vp9);
      expect(DataSaver.codecOf('av01.0.08M.08'), VideoCodec.av1);
      expect(DataSaver.codecOf(null), VideoCodec.other);
      expect(DataSaver.isStandardRange('av01.0.08M.08'), isTrue);
      expect(DataSaver.isStandardRange('av01.0.12M.10.0.110.09.16.09.0'), isFalse, reason: 'HDR');
      expect(DataSaver.isStandardRange('vp09.02.51.10.01.09.16.09.00'), isFalse, reason: 'VP9 profile 2 (HDR)');
      expect(DataSaver.isStandardRange('vp9'), isTrue);
    });

    const allHw = HardwareDecoders(av1: true, vp9: true, h264: true);
    test('AV1 > VP9 > H.264, only what the phone decodes in hardware', () {
      expect(DataSaver.codecOrder(hw: allHw, hardwareDecoding: true, windows: false, lowEnd: false),
          [VideoCodec.av1, VideoCodec.vp9, VideoCodec.h264]);
      expect(
          DataSaver.codecOrder(
              hw: const HardwareDecoders(av1: false, vp9: true, h264: true),
              hardwareDecoding: true,
              windows: false,
              lowEnd: false),
          [VideoCodec.vp9, VideoCodec.h264]);
      expect(DataSaver.codecOrder(hw: HardwareDecoders.unknown, hardwareDecoding: true, windows: false, lowEnd: false),
          [VideoCodec.h264]);
    });

    test('never AV1 once videos decode on the CPU after a decoder crash', () {
      expect(DataSaver.codecOrder(hw: allHw, hardwareDecoding: false, windows: false, lowEnd: false),
          isNot(contains(VideoCodec.av1)));
      expect(DataSaver.codecOrder(hw: allHw, hardwareDecoding: false, windows: false, lowEnd: true), [VideoCodec.h264]);
    });

    test('Windows: VP9 then H.264, no AV1', () {
      expect(DataSaver.codecOrder(hw: allHw, hardwareDecoding: true, windows: true, lowEnd: false),
          [VideoCodec.vp9, VideoCodec.h264]);
    });

    test('the smallest stream of the same frame rate and range', () {
      final group = <SaverCandidate>[
        (vcodec: 'avc1.640028', fps: 30, bitrate: 2000000),
        (vcodec: 'vp09.00.40.08', fps: 30, bitrate: 1500000),
        (vcodec: 'av01.0.08M.08', fps: 30, bitrate: 1100000),
        (vcodec: 'av01.0.09M.10', fps: 30, bitrate: 900000), // HDR
        (vcodec: 'av01.0.08M.08', fps: 60, bitrate: 800000), // other frame rate
      ];
      final order = [VideoCodec.av1, VideoCodec.vp9, VideoCodec.h264];
      expect(DataSaver.choose(group, 0, order), 2);
      expect(DataSaver.choose(group, 0, [VideoCodec.vp9, VideoCodec.h264]), 1);
      expect(DataSaver.choose(group, 0, [VideoCodec.h264]), 0);
    });

    test('a codec that is bigger here is not taken, and unknown sizes go by codec order', () {
      final bigger = <SaverCandidate>[
        (vcodec: 'avc1', fps: 30, bitrate: 300000),
        (vcodec: 'av01.0.00M.08', fps: 30, bitrate: 350000),
      ];
      expect(DataSaver.choose(bigger, 0, [VideoCodec.av1, VideoCodec.h264]), 0);
      final unknown = <SaverCandidate>[
        (vcodec: 'avc1', fps: 30, bitrate: null),
        (vcodec: 'vp9', fps: 30, bitrate: null),
        (vcodec: 'av01.0.08M.08', fps: 30, bitrate: null),
      ];
      expect(DataSaver.choose(unknown, 0, [VideoCodec.av1, VideoCodec.vp9, VideoCodec.h264]), 2);
    });

    test('bitrate from the size over the length, the link, or the declared rate', () {
      const minute = Duration(minutes: 1);
      expect(DataSaver.bitrateOf(filesize: 7500000, duration: minute), 1000000);
      expect(DataSaver.bitrateOf(url: 'https://x/videoplayback?clen=15000000&itag=1', duration: minute), 2000000);
      expect(DataSaver.bitrateOf(tbrKbps: 1234.5), 1234500);
      expect(DataSaver.bitrateOf(filesize: 100), isNull);
    });
  });

  group('YouTube streams with the saver', () {
    YtFormat video(String id, String codec, int h, int size, {double fps = 30}) => YtFormat(
          formatId: id,
          ext: 'mp4',
          vcodec: codec,
          acodec: 'none',
          width: h * 16 ~/ 9,
          height: h,
          fps: fps,
          filesize: size,
          url: 'https://r1.googlevideo.com/videoplayback?itag=$id&clen=$size',
        );
    final info = YtInfo(
      id: 'abc',
      title: 'Clip',
      uploader: '',
      duration: const Duration(seconds: 100),
      formats: [
        const YtFormat(formatId: '140', ext: 'm4a', vcodec: 'none', acodec: 'mp4a.40.2', url: 'https://r1.googlevideo.com/a'),
        video('137', 'avc1.640028', 1080, 50000000),
        video('248', 'vp9', 1080, 35000000),
        video('399', 'av01.0.08M.08', 1080, 25000000),
        video('136', 'avc1.4d401f', 720, 25000000),
        video('247', 'vp9', 720, 18000000),
        video('135', 'avc1.4d401e', 480, 12000000),
      ],
    );

    tearDown(() {
      YoutubeStream.saverCodecs = null;
      YoutubeStream.saverCap = null;
    });

    test('off: H.264 as before', () {
      final q = YoutubeStream.qualities(info);
      expect(q.map((e) => e.codec), ['H.264', 'H.264', 'H.264']);
      expect(q.first.plain, isNull);
      expect(q.first.bitrate, 4000000);
    });

    test('on: the smallest format the phone decodes in hardware, with the usual one kept for comparison', () {
      YoutubeStream.saverCodecs = [VideoCodec.av1, VideoCodec.vp9, VideoCodec.h264];
      final q = YoutubeStream.qualities(info);
      expect(q.map((e) => e.codec), ['AV1', 'VP9', 'H.264']);
      expect(q.first.plain!.codec, 'H.264');
      expect(q.first.usual.bitrate, 4000000);
      expect(q.first.bitrate, 2000000);
      expect(q.last.plain, isNull, reason: 'nothing smaller at 480p');
    });

    test('the start quality is capped to what the view shows, below the preferred quality', () {
      YoutubeStream.saverCap = (available, preferred) => 720;
      expect(YoutubeStream.pick(info, videoId: 'abc', preferred: 1080)!.currentQuality!.quality, 720);
      expect(YoutubeStream.pick(info, videoId: 'abc', preferred: 480)!.currentQuality!.quality, 480);
    });
  });

  test('read-ahead: about 40 s with the saver, mpv\'s own without', () {
    expect(DataSaver.mpvReadAhead(saver: true, lowEnd: false),
        {'cache-secs': '40', 'demuxer-readahead-secs': '40', 'demuxer-max-bytes': '${24 << 20}'});
    expect(DataSaver.mpvReadAhead(saver: false, lowEnd: false),
        {'cache-secs': '3600000', 'demuxer-readahead-secs': '1', 'demuxer-max-bytes': '${32 << 20}'});
    expect(DataSaver.mpvReadAhead(saver: false, lowEnd: true)['demuxer-max-bytes'], '${16 << 20}');
  });

  group('quality the view shows', () {
    const all = [144, 240, 360, 480, 720, 1080, 1440, 2160];
    int? cap(Size px, {double aspect = 16 / 9, int preferred = 1080}) =>
        DataSaver.visibleCap(viewPx: px, videoAspect: aspect, available: all, preferred: preferred);

    test('upright on the watch page: 720p for a 1080-pixel-wide phone', () {
      expect(cap(const Size(1080, 607.5)), 720);
    });

    test('full screen: 1080p, never above the preferred quality', () {
      expect(cap(const Size(2400, 1080)), 1080);
      expect(cap(const Size(3200, 1440)), 1080);
      expect(cap(const Size(3200, 1440), preferred: 2160), 1440);
    });

    test('mini player and picture-in-picture: small', () {
      expect(cap(DataSaver.miniPlayerPx(const Size(392, 850), 2.75)), 360); // 496 × 279 pixels
      expect(cap(const Size(540, 304)), 360);
    });

    test('a vertical video fills an upright full screen by its width', () {
      expect(DataSaver.shownSide(const Size(1080, 2400), 9 / 16), 1080);
      expect(cap(const Size(1080, 2400), aspect: 9 / 16), 1080);
    });

    test('a few pixels of rounding are not a step up', () {
      expect(cap(const Size(1272, 715)), 720);
    });

    test('nothing laid out yet: no cap', () {
      expect(cap(Size.zero), isNull);
    });
  });

  group('saved', () {
    test('codec and resolution, from the bitrates of the streams involved', () {
      final s = DataSaver.saved(mediaSeconds: 10, actualBps: 1000000, plainBps: 1800000, uncappedBps: 4000000);
      expect(s.codec, 1000000); // (1.8 - 1.0) Mbit/s × 10 s / 8
      expect(s.resolution, 2750000); // (4.0 - 1.8) Mbit/s × 10 s / 8
      expect(s.audioOnly, 0);
    });

    test('picture off by the saver: the whole video stream', () {
      final s = DataSaver.saved(mediaSeconds: 8, actualBps: 1000000, plainBps: 1800000, uncappedBps: 4000000, videoOffBySaver: true);
      expect(s, (codec: 0, resolution: 0, audioOnly: 4000000));
    });

    test('unknown bitrates and bigger streams save nothing', () {
      expect(DataSaver.saved(mediaSeconds: 10, actualBps: null, plainBps: 1000), (codec: 0, resolution: 0, audioOnly: 0));
      expect(DataSaver.saved(mediaSeconds: 10, actualBps: 2000, plainBps: 1000).codec, 0);
      expect(DataSaver.saved(mediaSeconds: 0, actualBps: 1, plainBps: 1000).codec, 0);
    });
  });

  group('meter', () {
    final day1 = DateTime(2026, 12, 1, 10);
    final day2 = DateTime(2026, 12, 2, 10);

    test('used per day and network, saved per reason, this month', () {
      final m = DataMeter()
        ..addUsed(at: day1, kind: NetworkKind.mobile, bytes: 100, videoId: 'a', title: 'A')
        ..addUsed(at: day1, kind: NetworkKind.wifi, bytes: 50, videoId: 'b', title: 'B')
        ..addUsed(at: day2, kind: NetworkKind.mobile, bytes: 30, videoId: 'a')
        ..addUsed(at: DateTime(2026, 11, 30), kind: NetworkKind.mobile, bytes: 999)
        ..addSaved(at: day2, saved: (codec: 10, resolution: 20, audioOnly: 5), videoId: 'a');
      final month = m.month(day2);
      expect(month.used, 180);
      expect(month.byKind[NetworkKind.mobile], 130);
      expect(month.byKind[NetworkKind.wifi], 50);
      expect(month.saved, 35);
      expect(month.byReason, (codec: 10, resolution: 20, audioOnly: 5));
      expect(m.videos.map((v) => v.id), ['a', 'b'], reason: 'most recent first');
      expect(m.videos.first.title, 'A');
      expect(m.videos.first.used, 130);
      expect(m.videos.first.saved, 35);
      final last = m.lastDays(day2, 3);
      expect(last.map((d) => d.used), [999, 150, 30]);
      expect(last.last.saved, 35);
    });

    test('keeps 60 days and 50 videos, and survives a round trip through storage', () {
      final m = DataMeter();
      for (var i = 0; i < 70; i++) {
        m.addUsed(at: DateTime(2026, 1, 1).add(Duration(days: i)), kind: NetworkKind.other, bytes: 1, videoId: 'v$i');
      }
      expect(m.days.length, DataMeter.keepDays);
      expect(m.days.containsKey('2026-01-01'), isFalse, reason: 'the oldest days go');
      expect(m.videos.length, DataMeter.keepVideos);
      final back = DataMeter.fromJson(m.toJson());
      expect(back.days, m.days);
      expect(back.videos.map((v) => v.id), m.videos.map((v) => v.id));
      expect(DataMeter.fromJson(null).days, isEmpty);
    });
  });
}
