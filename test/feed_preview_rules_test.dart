// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/data_saver.dart';
import 'package:toomu/app/core/utils/feed_preview_rules.dart';
import 'package:toomu/app/data/models/yt_info.dart';

YtFormat _f(String id, int h, String codec, {double fps = 30, String? protocol = 'https'}) => YtFormat(
  formatId: id,
  ext: 'mp4',
  vcodec: codec,
  acodec: 'none',
  height: h,
  fps: fps,
  url: 'https://v/$id',
  protocol: protocol,
);

void main() {
  test('previews play on Wi-Fi only: not on mobile data, not on a metered hotspot', () {
    expect(FeedPreviewRules.allowed(network: NetworkKind.wifi, metered: false, windows: false), isTrue);
    expect(FeedPreviewRules.allowed(network: NetworkKind.mobile, metered: true, windows: false), isFalse);
    expect(FeedPreviewRules.allowed(network: NetworkKind.wifi, metered: true, windows: false), isFalse);
    expect(FeedPreviewRules.allowed(network: NetworkKind.other, metered: false, windows: false), isFalse);
    expect(FeedPreviewRules.allowed(network: NetworkKind.other, metered: false, windows: true), isTrue);
  });

  test('the highest card whose picture is in view plays; one cut off by the edge does not', () {
    const view = Rect.fromLTWH(0, 100, 400, 700);
    final cards = [
      ('a', const Rect.fromLTWH(0, 20, 400, 225)), // mostly above the top edge
      ('b', const Rect.fromLTWH(0, 330, 400, 225)),
      ('c', const Rect.fromLTWH(0, 640, 400, 225)), // cut off at the bottom
    ];
    expect(FeedPreviewRules.pick(cards, view), 'b');
    expect(FeedPreviewRules.pick([cards[2]], view), isNull);
    expect(FeedPreviewRules.pick([('a', const Rect.fromLTWH(0, 60, 400, 225))], view), 'a', reason: '82% in view');
  });

  test('a small H.264 picture near 360p is picked; none at all when only big or segmented streams exist', () {
    final formats = [
      _f('1080', 1080, 'avc1.640028'),
      _f('vp9-360', 360, 'vp9'),
      _f('h264-360', 360, 'avc1.4d401e'),
      _f('h264-240', 240, 'avc1.4d4015'),
      _f('hls-360', 360, 'avc1', protocol: 'm3u8_native'),
    ];
    expect(FeedPreviewRules.format(formats)?.formatId, 'h264-360');
    expect(FeedPreviewRules.format([formats[0], formats[4]]), isNull);
    expect(FeedPreviewRules.format([formats[1]])?.formatId, 'vp9-360', reason: 'another codec beats no preview');
  });
}
