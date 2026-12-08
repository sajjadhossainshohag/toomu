/// A part of a video, from where it starts.
typedef Chapter = ({Duration start, String title});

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
      out.add((start: start, title: title.isEmpty ? 'Chapter ${out.length + 1}' : title));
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
}
