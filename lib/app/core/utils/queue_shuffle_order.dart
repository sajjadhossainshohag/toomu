import 'dart:math';

import 'package:just_audio/just_audio.dart';

/// What the next change to the queue is, for where it goes in the shuffled play order.
enum QueueInsert {
  /// "Play next": right after the song playing.
  next,

  /// "Add to queue": after everything still to play.
  end,

  /// A song dragged to another row: it keeps its place in the play order.
  move,
}

/// The music player's play order with shuffle on. just_audio's own puts every added song at a random place in
/// the order: "Play next" came at any time, and a song added to the queue could land before the song playing
/// and not play at all in this pass; dragging a row changed what played next. A new list is shuffled as before.
class QueueShuffleOrder extends ShuffleOrder {
  QueueShuffleOrder({required this.playing, Random? random}) : _random = random ?? Random();

  /// The list index of the song playing (before the change being made).
  final int? Function() playing;
  final Random _random;

  /// Set before inserting or moving a song; used once.
  QueueInsert? pending;

  /// Where a song being moved was in the play order.
  int? _movedFrom;

  @override
  final indices = <int>[];

  @override
  void shuffle({int? initialIndex}) {
    if (indices.length <= 1) return;
    indices.shuffle(_random);
    if (initialIndex == null) return;
    final at = indices.indexOf(initialIndex);
    indices[at] = indices[0];
    indices[0] = initialIndex;
  }

  @override
  void insert(int index, int count) {
    final how = pending;
    pending = null;
    final playingNow = playing();
    for (var i = 0; i < indices.length; i++) {
      if (indices[i] >= index) indices[i] += count;
    }
    final added = List.generate(count, (i) => index + i);
    if (how == null || indices.isEmpty) {
      // A new list: shuffled anywhere.
      for (final a in added) {
        indices.insert(_random.nextInt(indices.length + 1), a);
      }
      return;
    }
    final current = playingNow == null ? null : (playingNow >= index ? playingNow + count : playingNow);
    final int at;
    switch (how) {
      case QueueInsert.move:
        at = (_movedFrom ?? indices.length).clamp(0, indices.length);
      case QueueInsert.next:
        final pos = current == null ? -1 : indices.indexOf(current);
        at = pos < 0 ? indices.length : pos + 1;
      case QueueInsert.end:
        at = indices.length;
    }
    _movedFrom = null;
    indices.insertAll(at, added);
  }

  @override
  void removeRange(int start, int end) {
    final count = end - start;
    if (pending == QueueInsert.move && count == 1) _movedFrom = indices.indexOf(start);
    indices.removeWhere((i) => i >= start && i < end);
    for (var i = 0; i < indices.length; i++) {
      if (indices[i] >= end) indices[i] -= count;
    }
  }

  @override
  void clear() => indices.clear();
}
