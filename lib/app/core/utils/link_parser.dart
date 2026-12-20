import 'package:youtube_explode_dart/youtube_explode_dart.dart';

/// Detects supported links inside arbitrary text (clipboard, shared text,
/// search box). New sources (Instagram, Facebook, direct files…) can be
/// added here later without touching the UI.
abstract class LinkParser {
  static final _urlRegex = RegExp(r'https?://\S+|(?:www\.|m\.)?youtu(?:\.be|be\.com)/\S+',
      caseSensitive: false);
  static final _idRegex = RegExp(r'^[A-Za-z0-9_-]{11}$');
  static const _ytHosts = <String>{
    'youtube.com',
    'www.youtube.com',
    'm.youtube.com',
    'music.youtube.com',
    'youtube-nocookie.com',
    'www.youtube-nocookie.com',
  };
  static const _pathPrefixes = <String>{'shorts', 'live', 'embed', 'v', 'e'};

  /// Returns a YouTube video id if [text] contains a YouTube video link
  /// (or is a bare 11-char id).
  static String? youtubeVideoId(String text) {
    final trimmed = text.trim();
    if (_idRegex.hasMatch(trimmed)) return trimmed;
    for (final match in _urlRegex.allMatches(trimmed)) {
      final id = _fromUrl(match.group(0)!);
      if (id != null) return id;
    }
    return null;
  }

  static bool isYoutubeLink(String text) => youtubeVideoId(text) != null;

  /// The moment a YouTube link in [text] starts at (`t=90`, `t=90s`, `t=1m30s`, `start=90`, `#t=1h2m3s`), as
  /// YouTube plays a shared link with a time; null without one.
  static Duration? youtubeStart(String text) {
    for (final match in _urlRegex.allMatches(text.trim())) {
      var link = match.group(0)!.replaceFirst(RegExp(r'[)\].,!?]+$'), '');
      if (!link.toLowerCase().startsWith('http')) link = 'https://$link';
      if (_fromUrl(link) == null) continue;
      final uri = Uri.tryParse(link);
      if (uri == null) continue;
      final fragment = Uri.splitQueryString(uri.fragment);
      final t = uri.queryParameters['t'] ?? uri.queryParameters['start'] ?? fragment['t'];
      return t == null ? null : _seconds(t);
    }
    return null;
  }

  static Duration? _seconds(String t) {
    final plain = int.tryParse(t.endsWith('s') ? t.substring(0, t.length - 1) : t);
    if (plain != null) return plain > 0 ? Duration(seconds: plain) : null;
    final m = RegExp(r'^(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?$').firstMatch(t);
    if (m == null || m.group(0)!.isEmpty) return null;
    int n(int g) => int.parse(m.group(g) ?? '0');
    final d = Duration(hours: n(1), minutes: n(2), seconds: n(3));
    return d > Duration.zero ? d : null;
  }

  /// Sites whose posts yt-dlp downloads: a post's link has one of these path parts.
  static const _socialVideoPaths = {
    'instagram.com': {'reel', 'reels', 'p', 'tv'},
    'facebook.com': {'reel', 'videos', 'watch', 'share'},
    'x.com': {'status'},
    'twitter.com': {'status'},
    'threads.net': {'post'},
    'threads.com': {'post'},
    'reddit.com': {'comments', 's'},
    'dailymotion.com': {'video'},
  };

  /// Short-link hosts that are always a video.
  static const _socialVideoHosts = {'fb.watch', 'v.redd.it', 'dai.ly'};

  static const _siteNames = {
    'instagram.com': 'Instagram',
    'facebook.com': 'Facebook',
    'fb.watch': 'Facebook',
    'x.com': 'X',
    'twitter.com': 'X',
    'threads.net': 'Threads',
    'threads.com': 'Threads',
    'reddit.com': 'Reddit',
    'v.redd.it': 'Reddit',
    'vimeo.com': 'Vimeo',
    'dailymotion.com': 'Dailymotion',
    'dai.ly': 'Dailymotion',
  };

  static bool _onSite(String host, String site) => host == site || host.endsWith('.$site');

  /// The first link in [text] to a video post on a site yt-dlp downloads (Instagram, Facebook, X, Threads,
  /// Reddit, Vimeo, Dailymotion).
  static String? socialVideo(String text) {
    for (final m in RegExp(r'https?://\S+', caseSensitive: false).allMatches(text)) {
      final link = m.group(0)!.replaceFirst(RegExp(r'[)\].,!?]+$'), '');
      final uri = Uri.tryParse(link);
      if (uri == null) continue;
      final host = uri.host.toLowerCase();
      if (_socialVideoHosts.contains(host)) return link;
      final segments = uri.pathSegments.where((s) => s.isNotEmpty).map((s) => s.toLowerCase()).toList();
      // vimeo.com/123456789 (and vimeo.com/channels/x/123456789).
      if (_onSite(host, 'vimeo.com') && segments.any((s) => RegExp(r'^\d{5,}$').hasMatch(s))) return link;
      for (final MapEntry(key: site, value: paths) in _socialVideoPaths.entries) {
        if (_onSite(host, site) && segments.any(paths.contains)) return link;
      }
    }
    return null;
  }

  /// "Instagram", "X"… for a link from [socialVideo]; "this site" otherwise.
  static String siteName(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    for (final MapEntry(key: site, value: name) in _siteNames.entries) {
      if (_onSite(host, site)) return name;
    }
    return 'this site';
  }

  static final _listId = RegExp(r'^[A-Za-z0-9_-]{2,}$');
  static const _channelPaths = <String>{'channel', 'user', 'c'};

  static String? youtubeCollection(String text) {
    for (final match in _urlRegex.allMatches(text.trim())) {
      final link = _collectionFromUrl(match.group(0)!);
      if (link != null) return link;
    }
    return null;
  }

  static String? _collectionFromUrl(String raw) {
    var link = raw.replaceFirst(RegExp(r'[)\].,!?]+$'), '');
    if (!link.toLowerCase().startsWith('http')) link = 'https://$link';
    final uri = Uri.tryParse(link);
    if (uri == null || !_ytHosts.contains(uri.host.toLowerCase())) return null;
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return null;
    final first = segments.first;
    final list = uri.queryParameters['list'];
    if (first == 'playlist' && list != null && _listId.hasMatch(list)) {
      // Mixes (RD…) never end; Watch later, Liked and Liked music need the user's account.
      if (list.startsWith('RD') || const {'WL', 'LL', 'LM'}.contains(list)) return null;
      return 'https://www.youtube.com/playlist?list=$list';
    }
    if (first.startsWith('@') && first.length > 1) return 'https://www.youtube.com/$first/videos';
    if (_channelPaths.contains(first) && segments.length >= 2) {
      return 'https://www.youtube.com/$first/${segments[1]}/videos';
    }
    return null;
  }

  static String? _fromUrl(String raw) {
    // Strip trailing punctuation that often sticks to shared links.
    var link = raw.replaceFirst(RegExp(r'[)\].,!?]+$'), '');
    if (!link.toLowerCase().startsWith('http')) link = 'https://$link';
    final uri = Uri.tryParse(link);
    if (uri == null) return null;
    final host = uri.host.toLowerCase();
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();

    String? candidate;
    if (host == 'youtu.be' || host == 'www.youtu.be') {
      candidate = segments.isEmpty ? null : segments.first;
    } else if (_ytHosts.contains(host)) {
      candidate = uri.queryParameters['v'];
      if (candidate == null &&
          segments.length >= 2 &&
          _pathPrefixes.contains(segments.first.toLowerCase())) {
        candidate = segments[1];
      }
    }
    if (candidate != null && _idRegex.hasMatch(candidate)) return candidate;

    // Last resort: the library's own parser.
    return VideoId.parseVideoId(link);
  }
}
