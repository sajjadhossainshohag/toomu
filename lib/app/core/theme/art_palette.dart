// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// Lively gradients for covers without a picture (songs, folders): each name gets its own, the same every
/// time, so a list reads as many colours instead of one.
class ArtPalette {
  const ArtPalette._();

  static const gradients = <List<Color>>[
    [Color(0xFFFF5E62), Color(0xFFFF9966)], // sunset
    [Color(0xFF7F5AF0), Color(0xFFB794F6)], // violet
    [Color(0xFF00B4DB), Color(0xFF0083B0)], // ocean
    [Color(0xFF11998E), Color(0xFF38EF7D)], // mint
    [Color(0xFFF7971E), Color(0xFFFFD200)], // mango
    [Color(0xFFEC008C), Color(0xFFFC6767)], // rose
    [Color(0xFF4776E6), Color(0xFF8E54E9)], // indigo
    [Color(0xFF00C9A7), Color(0xFF00B4D8)], // lagoon
    [Color(0xFFDA4453), Color(0xFF89216B)], // berry
    [Color(0xFFFF8008), Color(0xFFFFC837)], // amber
  ];

  /// The gradient for [key] (a title, a folder): stable across runs (not String.hashCode).
  static LinearGradient of(String key) {
    var h = 0x811C9DC5;
    for (final c in key.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xFFFFFFFF;
    }
    final colors = gradients[h % gradients.length];
    return LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: colors);
  }
}
