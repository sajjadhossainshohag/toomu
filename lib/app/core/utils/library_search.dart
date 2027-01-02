import 'dart:io';

import '../../data/models/download_task.dart';
import 'subtitles.dart';

/// One subtitle line and when it's shown.
typedef Cue = ({Duration start, String text});

/// A download matching a search: by its title or channel, or by a line said in it ([at] is when).
class LibraryHit {
  const LibraryHit(this.task, {this.line, this.at});

  final DownloadTask task;
  final String? line;
  final Duration? at;
}

/// What is said in one video, ready to search: its lines in lower case as one text. Lower-casing them for every
/// search took most of its time (100 videos hold over 100,000 lines).
class SaidLines {
  SaidLines(this.cues) {
    final all = StringBuffer();
    for (final c in cues) {
      _starts.add(all.length);
      all.writeln(c.text.toLowerCase());
    }
    _text = all.toString();
  }

  final List<Cue> cues;

  /// Where each line begins in [_text].
  final List<int> _starts = [];
  late final String _text;

  /// The first line holding [query] (made from lower case), or null.
  /// (A pattern: it goes through long text many times as fast as `indexOf`.)
  Cue? firstWith(RegExp query) {
    final at = query.firstMatch(_text)?.start;
    if (at == null) return null;
    var low = 0, high = _starts.length - 1;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      _starts[mid] <= at ? low = mid : high = mid - 1;
    }
    return cues[low];
  }
}

abstract class LibrarySearch {
  static final _time = RegExp(r'^(?:(\d+):)?(\d{1,2}):(\d{2})[.,](\d{1,3})');
  static final _tags = RegExp(r'<[^>]*>|\{\\[^}]*\}');

  /// Lines of an SRT or WebVTT file, in order, without styling tags; repeats (YouTube's rolling
  /// auto-captions show each line twice) are dropped.
  static List<Cue> parseCues(String text) {
    final cues = <Cue>[];
    final lines = text.replaceAll('\r', '').split('\n');
    for (var i = 0; i < lines.length; i++) {
      final arrow = lines[i].indexOf('-->');
      if (arrow < 0) continue;
      final m = _time.firstMatch(lines[i].substring(0, arrow).trim());
      if (m == null) continue;
      final ms = m[4]!.padRight(3, '0');
      final start = Duration(
        hours: int.parse(m[1] ?? '0'),
        minutes: int.parse(m[2]!),
        seconds: int.parse(m[3]!),
        milliseconds: int.parse(ms),
      );
      final words = <String>[];
      while (i + 1 < lines.length && lines[i + 1].trim().isNotEmpty && !lines[i + 1].contains('-->')) {
        i++;
        words.add(lines[i].replaceAll(_tags, '').trim());
      }
      final said = words.where((w) => w.isNotEmpty).join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
      if (said.isEmpty || (cues.isNotEmpty && cues.last.text == said)) continue;
      cues.add((start: start, text: said));
    }
    return cues;
  }

  /// The subtitle lines of each finished video that has subtitle files beside it (SRT/VTT), by task id.
  /// Reads files: run it off the UI thread.
  static Map<String, SaidLines> readCues(List<({String id, String path})> videos) {
    final out = <String, SaidLines>{};
    final sidecarsOf = Subtitles.sidecarLookup();
    for (final v in videos) {
      final cues = <Cue>[];
      for (final side in sidecarsOf(v.path)) {
        final lower = side.toLowerCase();
        if (!lower.endsWith('.srt') && !lower.endsWith('.vtt')) continue;
        try {
          cues.addAll(parseCues(File(side).readAsStringSync()));
        } catch (_) {}
        if (cues.isNotEmpty) break; // one language is enough to find a moment
      }
      if (cues.isNotEmpty) out[v.id] = SaidLines(cues);
    }
    return out;
  }

  static String _fold(String s) => s.toLowerCase();

  /// Downloads whose title or channel holds every word of [query]; then those where a subtitle line holds
  /// the whole query, at its first such line.
  static List<LibraryHit> search(String query, List<DownloadTask> tasks, Map<String, SaidLines> said) {
    final q = _fold(query.trim());
    if (q.isEmpty) return const [];
    final words = q.split(RegExp(r'\s+'));
    final phrase = RegExp(RegExp.escape(q));
    final byName = <LibraryHit>[];
    final bySaid = <LibraryHit>[];
    for (final t in tasks) {
      final name = _fold('${t.title} ${t.author}');
      if (words.every(name.contains)) {
        byName.add(LibraryHit(t));
        continue;
      }
      final line = said[t.id]?.firstWith(phrase);
      if (line != null) bySaid.add(LibraryHit(t, line: line.text, at: line.start));
    }
    return [...byName, ...bySaid];
  }
}
