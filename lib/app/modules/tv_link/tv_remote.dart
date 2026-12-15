import '../../core/utils/chapters.dart';
import 'tv_server.dart';

/// The phone as the TV's remote: what the remote shows (where the TV is, playing or not, the chapter) and its
/// buttons, sent to the TV through [server].
class TvRemote {
  TvRemote(this.server);

  final TvLinkServer server;

  static const skipStep = Duration(seconds: 10);
  static const volumeStep = 0.1;

  TvStatus? get status => server.status.value;
  List<Chapter> get chapters => server.media?.chapters ?? const [];
  bool get hasChapters => chapters.length >= 2;
  bool get hasSubtitles => server.media?.subtitles.isNotEmpty ?? false;

  bool get playing => server.playing;
  Duration get position {
    final d = duration;
    final p = server.position;
    return d > Duration.zero && p > d ? d : p;
  }

  Duration get duration {
    final d = status?.duration ?? Duration.zero;
    return d > Duration.zero ? d : server.media?.duration ?? Duration.zero;
  }

  bool get subtitlesOn => server.subtitlesOn;
  double get volume => status?.volume ?? 1;
  bool get muted => status?.muted ?? false;

  /// The chapter playing now (null without chapters).
  Chapter? get chapter {
    if (!hasChapters) return null;
    final i = Chapters.indexAt(chapters, position);
    return i < 0 ? null : chapters[i];
  }

  void togglePlay() => playing ? server.pause() : server.play();

  void seek(Duration to) {
    final d = duration;
    var at = to < Duration.zero ? Duration.zero : to;
    if (d > Duration.zero && at > d - const Duration(seconds: 1)) at = d - const Duration(seconds: 1);
    server.seek(at < Duration.zero ? Duration.zero : at);
  }

  void skip(Duration by) => seek(position + by);

  void nextChapter() {
    if (!hasChapters) return;
    final i = Chapters.indexAt(chapters, position + const Duration(milliseconds: 250));
    if (i + 1 < chapters.length) seek(chapters[i + 1].start);
  }

  /// A few seconds into a chapter: back to its start; right at its start: the chapter before (as YouTube).
  void previousChapter() {
    if (!hasChapters) return;
    final at = position;
    final i = Chapters.indexAt(chapters, at + const Duration(milliseconds: 250));
    if (i < 0) return seek(Duration.zero);
    final back = at - chapters[i].start > const Duration(seconds: 3) || i == 0 ? i : i - 1;
    seek(chapters[back].start);
  }

  void toggleSubtitles() => server.setSubtitles(!subtitlesOn);

  void volumeUp() => server.setVolume(((volume + volumeStep) * 10).round() / 10);
  void volumeDown() => server.setVolume(((volume - volumeStep) * 10).round() / 10);
  void toggleMute() => server.setMuted(!muted);
}
