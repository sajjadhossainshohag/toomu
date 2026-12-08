/// A post's title for the Downloads list and its file name: yt-dlp's title on one line, or "X video" when
/// the site gives none worth keeping.
String socialTitle(String title, String site) {
  final t = title.replaceAll(RegExp(r'\s+'), ' ').trim();
  const generic = {'', 'video', 'instagram', 'facebook', 'x', 'twitter', 'threads', 'reddit', 'untitled'};
  return generic.contains(t.toLowerCase()) ? '$site video' : t;
}

/// yt-dlp found the post but it has no video (only pictures or text), so signing in won't help.
bool noVideoIn(Object error) =>
    RegExp(r'No video could be found|There is no video in this', caseSensitive: false).hasMatch('$error');
