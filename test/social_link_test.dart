import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/link_parser.dart';
import 'package:toomu/app/core/utils/social_post.dart';

void main() {
  test('Instagram and Facebook video links are found in shared text', () {
    expect(LinkParser.socialVideo('look https://www.instagram.com/reel/C8abc12/?igsh=x).'),
        'https://www.instagram.com/reel/C8abc12/?igsh=x');
    expect(LinkParser.socialVideo('https://instagram.com/p/C8abc12/'), 'https://instagram.com/p/C8abc12/');
    expect(LinkParser.socialVideo('https://www.facebook.com/reel/123456'), 'https://www.facebook.com/reel/123456');
    expect(LinkParser.socialVideo('https://m.facebook.com/someone/videos/123456/'),
        'https://m.facebook.com/someone/videos/123456/');
    expect(LinkParser.socialVideo('https://www.facebook.com/watch/?v=123456'), 'https://www.facebook.com/watch/?v=123456');
    expect(LinkParser.socialVideo('https://www.facebook.com/share/v/1AbCd/'), 'https://www.facebook.com/share/v/1AbCd/');
    expect(LinkParser.socialVideo('https://fb.watch/abc123/'), 'https://fb.watch/abc123/');
  });

  test('profiles, other pages and other sites are not video links', () {
    expect(LinkParser.socialVideo('https://www.instagram.com/someone/'), isNull);
    expect(LinkParser.socialVideo('https://www.facebook.com/someone'), isNull);
    expect(LinkParser.socialVideo('https://notfacebook.com/reel/1'), isNull);
    expect(LinkParser.socialVideo('https://youtu.be/dQw4w9WgXcQ'), isNull);
  });

  test('X, Threads, Reddit, Vimeo and Dailymotion posts are found too, each with its site name', () {
    const links = {
      'https://x.com/someone/status/1790000000000000000?s=20': 'X',
      'https://twitter.com/someone/status/1790000000000000000': 'X',
      'https://mobile.twitter.com/someone/status/1790000000000000000': 'X',
      'https://www.threads.net/@someone/post/C8abc12': 'Threads',
      'https://www.threads.com/@someone/post/C8abc12': 'Threads',
      'https://www.reddit.com/r/videos/comments/1abcd2/some_title/': 'Reddit',
      'https://www.reddit.com/r/videos/s/AbCdEf': 'Reddit',
      'https://v.redd.it/abc123xyz': 'Reddit',
      'https://vimeo.com/76979871': 'Vimeo',
      'https://www.dailymotion.com/video/x8abc12': 'Dailymotion',
      'https://dai.ly/x8abc12': 'Dailymotion',
      'https://fb.watch/abc123/': 'Facebook',
      'https://www.instagram.com/reel/C8abc12/': 'Instagram',
    };
    for (final MapEntry(key: link, value: site) in links.entries) {
      expect(LinkParser.socialVideo('watch this $link'), link, reason: link);
      expect(LinkParser.siteName(link), site, reason: link);
    }
  });

  test('X profiles, the X home page and Vimeo pages are not video links', () {
    expect(LinkParser.socialVideo('https://x.com/someone'), isNull);
    expect(LinkParser.socialVideo('https://x.com/home'), isNull);
    expect(LinkParser.socialVideo('https://vimeo.com/about'), isNull);
    expect(LinkParser.socialVideo('https://www.reddit.com/r/videos/'), isNull);
    expect(LinkParser.socialVideo('https://notx.com/a/status/1'), isNull);
  });

  test('a post without a title is saved as "<site> video", and a long caption stays on one line', () {
    expect(socialTitle('', 'X'), 'X video');
    expect(socialTitle('Instagram', 'Instagram'), 'Instagram video');
    expect(socialTitle('  Sunset\n\nat the beach ', 'X'), 'Sunset at the beach');
  });

  test('a post with only pictures is told apart from a sign-in wall', () {
    expect(noVideoIn(Exception('ERROR: [twitter] 123: No video could be found in this tweet')), isTrue);
    expect(noVideoIn(Exception('ERROR: [Instagram] x: Requested content is not available, login required')), isFalse);
  });
}
