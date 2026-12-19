import 'link_parser.dart';

/// A piece of a YouTube description, as YouTube's own app shows it: plain text, a blue link, a blue timestamp
/// that seeks, or a link to another YouTube video, shown as a card on a line of its own.
sealed class DescriptionPart {
  const DescriptionPart();
}

class DescriptionText extends DescriptionPart {
  const DescriptionText(this.text);
  final String text;
}

class DescriptionLink extends DescriptionPart {
  const DescriptionLink(this.url, this.label);
  final String url;

  /// What is shown: the link cut after [DescriptionParts.maxLinkChars] characters with "...", as YouTube does.
  final String label;
}

class DescriptionTime extends DescriptionPart {
  const DescriptionTime(this.at, this.label);
  final Duration at;
  final String label;
}

class DescriptionVideo extends DescriptionPart {
  const DescriptionVideo(this.videoId, this.url);
  final String videoId;
  final String url;
}

abstract final class DescriptionParts {
  static const maxLinkChars = 26;

  /// At most this many links become cards (each card looks its video up); later ones stay blue links.
  static const maxCards = 12;

  static final _url = RegExp(r'https?://[^\s<>"]+', caseSensitive: false);
  static final _time = RegExp(r'(?<![\d:.])(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?![\d:])');

  /// [text] in parts. Timestamps count only when they fall inside [duration] (when known), so a "12:30 PM" in a
  /// short video stays text. A link to [selfId] with a `t=` seeks instead of leaving the video.
  static List<DescriptionPart> parse(String text, {Duration? duration, String? selfId}) {
    final parts = <DescriptionPart>[];
    var cards = 0;
    var at = 0;
    for (final m in _url.allMatches(text)) {
      var url = m.group(0)!;
      // Punctuation stuck to the end of a link ("…/watch?v=x)." ) isn't part of it; a ")" is when it closes a "(".
      while (url.isNotEmpty && '.,!?;:\'"]'.contains(url[url.length - 1]) ||
          url.endsWith(')') && '('.allMatches(url).length < ')'.allMatches(url).length) {
        url = url.substring(0, url.length - 1);
      }
      _times(text.substring(at, m.start), parts, duration);
      at = m.start + url.length;
      final id = _videoId(url);
      if (id != null && id == selfId) {
        final t = _offset(url);
        if (t != null && (duration == null || t <= duration)) {
          parts.add(DescriptionTime(t, _short(url)));
          continue;
        }
      }
      if (id != null && id != selfId && cards < maxCards) {
        cards++;
        parts.add(DescriptionVideo(id, url));
      } else {
        parts.add(DescriptionLink(url, _short(url)));
      }
    }
    _times(text.substring(at), parts, duration);
    return parts;
  }

  static void _times(String text, List<DescriptionPart> parts, Duration? duration) {
    var at = 0;
    for (final m in _time.allMatches(text)) {
      final h = int.parse(m.group(1) ?? '0');
      final min = int.parse(m.group(2)!);
      final s = int.parse(m.group(3)!);
      if (s > 59 || (m.group(1) != null && min > 59)) continue;
      final d = Duration(hours: h, minutes: min, seconds: s);
      if (duration != null && duration > Duration.zero && d > duration) continue;
      if (m.start > at) parts.add(DescriptionText(text.substring(at, m.start)));
      parts.add(DescriptionTime(d, m.group(0)!));
      at = m.end;
    }
    if (at < text.length) parts.add(DescriptionText(text.substring(at)));
  }

  /// A link to one video (not a channel, playlist or search).
  static String? _videoId(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    final host = uri.host.toLowerCase();
    final youtube = host == 'youtu.be' || host.endsWith('youtube.com') || host.endsWith('youtube-nocookie.com');
    if (!youtube) return null;
    return LinkParser.youtubeVideoId(url);
  }

  /// `t=90`, `t=1m30s` or `t=90s`.
  static Duration? _offset(String url) {
    final t = Uri.tryParse(url)?.queryParameters['t'] ?? Uri.tryParse(url)?.queryParameters['start'];
    if (t == null) return null;
    final plain = int.tryParse(t.replaceAll('s', ''));
    if (plain != null) return Duration(seconds: plain);
    final m = RegExp(r'^(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?$').firstMatch(t);
    if (m == null || m.group(0)!.isEmpty) return null;
    int n(int g) => int.parse(m.group(g) ?? '0');
    return Duration(hours: n(1), minutes: n(2), seconds: n(3));
  }

  static String _short(String url) => url.length <= maxLinkChars ? url : '${url.substring(0, maxLinkChars)}...';
}
