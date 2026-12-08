import '../../data/models/captured_media.dart';

/// Why the media sheet has nothing to download, in words the user can act on.
class MediaHelp {
  const MediaHelp(this.title, this.message, {this.canReport = true});

  final String title;
  final String message;

  /// Worth telling the developer about (a site Toomu might learn); not for DRM services, which no app may save.
  final bool canReport;

  /// Streaming services whose videos are always DRM-protected.
  static const drmSites = {
    'netflix.com',
    'primevideo.com',
    'amazon.com',
    'disneyplus.com',
    'hotstar.com',
    'hulu.com',
    'max.com',
    'hbomax.com',
    'tv.apple.com',
    'spotify.com',
    'chorki.com',
    'hoichoi.tv',
    'bongobd.com',
    'zee5.com',
    'sonyliv.com',
    'jiocinema.com',
    'crunchyroll.com',
    'paramountplus.com',
    'peacocktv.com',
  };

  static bool isDrmSite(String pageUrl) {
    final host = Uri.tryParse(pageUrl)?.host.toLowerCase() ?? '';
    return drmSites.any((s) => host == s || host.endsWith('.$s'));
  }

  static const _drm = MediaHelp(
    'This video is protected',
    'The site locks its videos with DRM (Widevine), as Netflix and other streaming services do, so no app '
        "can save them. Videos on other sites aren't affected.",
    canReport: false,
  );

  /// Null while something can be downloaded (or the page isn't a web page).
  static MediaHelp? explain({required String pageUrl, required List<CapturedMedia> items, String? searchError}) {
    final scheme = Uri.tryParse(pageUrl)?.scheme ?? '';
    if (scheme != 'http' && scheme != 'https') return null;
    if (items.any((m) => !m.protected)) return null;
    if (items.isNotEmpty || isDrmSite(pageUrl)) return _drm;
    final error = searchError ?? '';
    if (RegExp(r'No internet|Network error|timed out', caseSensitive: false).hasMatch(error)) {
      return const MediaHelp(
        'No connection',
        'The page could not be searched. Check your connection, then tap Try again.',
        canReport: false,
      );
    }
    if (RegExp(r'sign.?in|log.?in|cookies|private|members|age.restricted|confirm your age', caseSensitive: false)
        .hasMatch(error)) {
      return const MediaHelp(
        'Sign in first',
        'This video is only shown to signed-in users. Sign in on the page, start the video, then open this again.',
      );
    }
    if (RegExp(r'HTTP Error 40[39]|HTTP Error 429|\(40[39]\)|\(429\)|refused|forbidden|blocked|captcha|cloudflare|too many',
            caseSensitive: false)
        .hasMatch(error)) {
      return const MediaHelp(
        'The site turned the search away',
        'Start the video on the page instead: Toomu catches it while it plays. If the page asks you to prove '
            "you're human, do that first.",
      );
    }
    return const MediaHelp(
      'No video found yet',
      'Most sites load the video only once it plays. Start it, let it run a few seconds, then open this again. '
          "If the video plays in a player from another site, open that site's page.",
    );
  }

  /// What a report says about the page: the site and path only, no query (it can hold names or tokens).
  static String reportedPage(String pageUrl) {
    final uri = Uri.tryParse(pageUrl);
    if (uri == null) return '';
    final path = uri.path.length > 120 ? uri.path.substring(0, 120) : uri.path;
    return '${uri.host}$path';
  }
}
