import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/decode_size.dart';

void main() {
  test('a 16:9 thumbnail in a 16:9 list box is decoded at the box width × the screen ratio', () {
    final d = DecodeSize.cover(const Size(160, 90), 3);
    expect(d.width, 480);
    expect(d.height, isNull, reason: 'the height follows the picture');
  });

  test('a wide thumbnail covering a square or upright box is bound by the height, so it stays sharp', () {
    // Music artwork: 48 px square with a YouTube thumbnail.
    final square = DecodeSize.cover(const Size.square(48), 2.75);
    expect(square.height, 132);
    expect(square.width, isNull);
    // Shorts tile 120 × 213: by the width it was decoded 360 px wide, 202 px tall for a 640 px tall tile.
    final upright = DecodeSize.cover(const Size(120, 213.3), 3);
    expect(upright.height, 640);
  });

  test('a box a little taller than 16:9 still gets a covering height', () {
    // Download tile 84 × 56 (3:2): by the width a 16:9 picture came out 16% too short.
    expect(DecodeSize.cover(const Size(84, 56), 3).height, 168);
  });

  test('a picture shown whole is bound by the side that touches the box', () {
    expect(DecodeSize.contain(const Size.square(16), 3).width, 48);
    expect(DecodeSize.contain(const Size(100, 50), 2, aspect: 1).height, 100);
  });

  test('a full-screen picture is capped, and an unknown box decodes as it is', () {
    expect(DecodeSize.cover(const Size(1920, 1080), 3).width, DecodeSize.maxSide);
    final unknown = DecodeSize.cover(const Size(double.infinity, 50), 3);
    expect((unknown.width, unknown.height), (null, null));
    expect(DecodeSize.cover(Size.zero, 3).width, isNull);
  });

  test("a portrait phone video's thumbnail stays sharp in the mini bar's wide box", () {
    // The mini bar's 64 × 40 box at 3×: a 9:16 thumbnail bound by the height came out 67 px wide for a 192 px box.
    final d = DecodeSize.coverAnyShape(const Size(64, 40), 3);
    expect(d.height, isNull);
    const box = Size(192, 120);
    for (final aspect in <double>[9 / 16, 3 / 4, 1, 16 / 9]) {
      final w = d.width!.toDouble(), h = w / aspect;
      expect(w >= box.width && h >= box.height, isTrue, reason: 'a $aspect picture covers the box');
    }
    // In a 16:9 list box it is the box's width, as before.
    expect(DecodeSize.coverAnyShape(const Size(128, 72), 3).width, 384);
  });
}
