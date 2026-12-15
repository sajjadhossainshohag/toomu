import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// How many pixels to decode a picture at: what it covers on the screen, not its file's size. A 1280×720
/// thumbnail drawn in a 160×90 box takes 3.5 MB decoded; at the box's size ×3 (the screen's pixel ratio),
/// 0.8 MB, and lists scroll without decoding (and dropping from the cache) full-size pictures.
///
/// Only one side is given; the other follows the picture's own shape. For [BoxFit.cover] the bound side is the
/// one that still makes the picture cover the box: a picture wider than the box ([aspect], width / height, 16:9
/// for video thumbnails) is bound by its height, so a wide thumbnail in a square or upright box stays sharp.
class DecodeSize {
  const DecodeSize._({this.width, this.height});

  final int? width;
  final int? height;

  /// No side bigger than this (a full-screen picture on a large screen).
  static const maxSide = 1440;

  /// Rounded up to a step (32 px, 64 above 256): each size is its own image-cache entry, so a box that changes by
  /// a pixel (a Windows window dragged wider, the scale following it) would decode the picture again, and an
  /// Image.network download it again, at every pixel of the drag.
  static int _px(double logical, double dpr) {
    final px = math.max(1, (logical * dpr).ceil());
    final step = px <= 256 ? 32 : 64;
    return math.min(maxSide, (px + step - 1) ~/ step * step);
  }

  /// For a picture filling a [box] (logical pixels) with [BoxFit.cover].
  static DecodeSize cover(Size box, double dpr, {double aspect = 16 / 9}) {
    if (box.width <= 0 || box.height <= 0 || !box.isFinite) return const DecodeSize._();
    return aspect > box.width / box.height
        ? DecodeSize._(height: _px(box.height, dpr))
        : DecodeSize._(width: _px(box.width, dpr));
  }

  /// For a picture of unknown shape filling a [box] with [BoxFit.cover], from upright up to [widest] (a phone's
  /// own videos are often 9:16): bound by a width that covers the box at every shape in between, as a 16:9
  /// picture's height and an upright one's width.
  static DecodeSize coverAnyShape(Size box, double dpr, {double widest = 16 / 9}) {
    if (box.width <= 0 || box.height <= 0 || !box.isFinite) return const DecodeSize._();
    return DecodeSize._(width: _px(math.max(box.width, box.height * widest), dpr));
  }

  /// For a picture shown whole inside a [box] ([BoxFit.contain]): bound by the side that touches the box.
  static DecodeSize contain(Size box, double dpr, {double aspect = 1}) {
    if (box.width <= 0 || box.height <= 0 || !box.isFinite) return const DecodeSize._();
    return aspect >= box.width / box.height
        ? DecodeSize._(width: _px(box.width, dpr))
        : DecodeSize._(height: _px(box.height, dpr));
  }

  @override
  String toString() => 'DecodeSize(${width ?? '-'} × ${height ?? '-'})';
}

extension DecodeSizeContext on BuildContext {
  /// [DecodeSize.cover] on this screen.
  DecodeSize decodeCover(Size box, {double aspect = 16 / 9}) =>
      DecodeSize.cover(box, MediaQuery.devicePixelRatioOf(this), aspect: aspect);

  /// [DecodeSize.coverAnyShape] on this screen.
  DecodeSize decodeCoverAnyShape(Size box) => DecodeSize.coverAnyShape(box, MediaQuery.devicePixelRatioOf(this));

  /// [DecodeSize.contain] on this screen.
  DecodeSize decodeContain(Size box, {double aspect = 1}) =>
      DecodeSize.contain(box, MediaQuery.devicePixelRatioOf(this), aspect: aspect);
}
