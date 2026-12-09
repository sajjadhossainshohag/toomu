/// A part of a video, from where it starts; [thumb] is YouTube's picture of it, when it has one.
typedef Chapter = ({Duration start, String title, String? thumb});

abstract class Chapters {
  // "0:00", "12:34", "1:02:03", optionally in brackets.
  static final _stamp = RegExp(r'(?:^|[\s(\[])((?:\d{1,2}:)?\d{1,2}:\d{2})(?=$|[\s)\]\-–—:|.,])');
  static final _trim = RegExp(r'^[\s\-–—:|.,)\]•·]+|[\s\-–—:|.,(\[•·]+$');

  static Duration? _parse(String stamp) {
    final parts = stamp.split(':').map(int.tryParse).toList();
    if (parts.any((p) => p == null)) return null;
    final p = parts.cast<int>();
    if (p.last >= 60 || (p.length == 3 && p[1] >= 60)) return null;
    return p.length == 3
        ? Duration(hours: p[0], minutes: p[1], seconds: p[2])
        : Duration(minutes: p[0], seconds: p[1]);
  }

  /// Chapters from a YouTube description, by YouTube's own rules: one timestamp per line, the first at
  /// 0:00, at least three, in order, each at least 10 s long. Empty when the description has none.
  static List<Chapter> fromDescription(String description, {Duration? duration}) {
    final out = <Chapter>[];
    for (final raw in description.split('\n')) {
      final line = raw.trim();
      final m = _stamp.firstMatch(line);
      if (m == null) continue;
      final start = _parse(m[1]!);
      if (start == null) continue;
      if (out.isEmpty && start != Duration.zero) continue; // lines before the list (e.g. "new video at 5:00")
      if (out.isNotEmpty && start <= out.last.start) break; // a second list or a comment: the list ended
      if (duration != null && duration > Duration.zero && start >= duration) break;
      final title = (line.substring(0, m.start) + line.substring(m.end)).replaceAll(_trim, '').trim();
      out.add((start: start, title: title.isEmpty ? 'Chapter ${out.length + 1}' : title, thumb: null));
    }
    if (out.length < 3) return const [];
    for (var i = 1; i < out.length; i++) {
      if (out[i].start - out[i - 1].start < const Duration(seconds: 10)) return const [];
    }
    return out;
  }

  /// The chapter playing at [position] (-1 before the first).
  static int indexAt(List<Chapter> chapters, Duration position) {
    var at = -1;
    for (var i = 0; i < chapters.length; i++) {
      if (chapters[i].start <= position) {
        at = i;
      } else {
        break;
      }
    }
    return at;
  }

  /// YouTube's own chapters from its watch page answer (`next`): the ones the YouTube app shows, from the
  /// description or made by YouTube itself, each with a picture. Empty when the video has none.
  static List<Chapter> fromWatchPage(Object? json) {
    List<Chapter>? found;
    void walk(Object? node) {
      if (found != null) return;
      if (node is List) {
        if (node.any((e) => e is Map && e['chapterRenderer'] is Map)) {
          final list = <Chapter>[
            for (final e in node)
              if (e is Map && e['chapterRenderer'] is Map) ?_chapterOf(e['chapterRenderer'] as Map),
          ]..sort((a, b) => a.start.compareTo(b.start));
          if (list.length >= 2) {
            found = list;
            return;
          }
        }
        for (final e in node) {
          walk(e);
        }
      } else if (node is Map) {
        for (final v in node.values) {
          walk(v);
        }
      }
    }

    walk(json);
    return found ?? const [];
  }

  static Chapter? _chapterOf(Map r) {
    final ms = r['timeRangeStartMillis'];
    if (ms is! num) return null;
    final t = r['title'];
    final title = switch (t) {
      {'simpleText': final String s} => s,
      {'runs': final List runs} => runs.map((e) => e is Map ? '${e['text'] ?? ''}' : '').join(),
      _ => '',
    }.trim();
    final thumbs = (r['thumbnail'] as Map?)?['thumbnails'];
    String? thumb;
    if (thumbs is List && thumbs.isNotEmpty && thumbs.last is Map) {
      final url = (thumbs.last as Map)['url'];
      if (url is String && url.isNotEmpty) thumb = url.startsWith('//') ? 'https:$url' : url;
    }
    return (start: Duration(milliseconds: ms.round()), title: title.isEmpty ? 'Chapter' : title, thumb: thumb);
  }

  /// Where a drag on the seek bar lands: a chapter's start when it's this close (as YouTube's bar holds at
  /// the start of a chapter), else [at].
  static Duration snap(List<Chapter> chapters, Duration at, Duration total, {double reach = 0.01}) {
    if (chapters.length < 2 || total <= Duration.zero) return at;
    final near = total * reach;
    for (final c in chapters.skip(1)) {
      if ((c.start - at).abs() <= near) return c.start;
    }
    return at;
  }
}
