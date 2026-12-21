import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/modules/browser/address.dart';
import 'package:toomu/app/modules/browser/tab_session.dart';

/// The in-app browser as people use it: what they type in the address bar and where Go takes them, and how
/// tabs behave as they open links, switch and close them.
void main() {
  bool searches(String typed) => addressTarget(typed).startsWith('https://www.google.com/search?q=');

  group('typing in the address bar', () {
    test('sites open, with or without https://, www, a path, a port or capitals', () {
      for (final typed in [
        'youtube.com',
        'YouTube.com',
        '  facebook.com  ',
        'www.prothomalo.com',
        'bit.ly/3abc',
        'en.wikipedia.org/wiki/Dhaka',
        'bbc.co.uk',
        'example.com:8080/x',
        'shop.example.com.bd',
        'http://192.168.0.1',
        '192.168.0.1',
        'localhost:3000',
        'https://example.museum',
        'readme.md',
      ]) {
        expect(searches(typed), isFalse, reason: '"$typed" should open as a site, not search');
      }
      expect(addressTarget('youtube.com'), 'https://youtube.com');
      expect(addressTarget('http://192.168.0.1'), 'http://192.168.0.1');
    });

    test('numbers and words with a dot search instead of opening a page that does not exist', () {
      for (final typed in ['3.14', '2.50', 'v1.2.3', 'node.js', 'mr.bean', 'file.pdf', 'song.mp3', 'Dr.Zakir']) {
        expect(searches(typed), isTrue, reason: '"$typed" opened https://$typed, a page that does not exist');
      }
    });

    test('words, questions and Bangla search Google', () {
      for (final typed in ['how to cook rice', 'বাংলা গান', 'c++ tutorial', 'weather', 'what is 2.5 kg in lb']) {
        expect(searches(typed), isTrue, reason: typed);
      }
      expect(addressTarget('বাংলা গান'), contains(Uri.encodeQueryComponent('বাংলা গান')));
    });

    test('on a YouTube page, words search YouTube; on another site with "youtube.com" in its name, Google', () {
      expect(addressTarget('lofi', currentUrl: 'https://m.youtube.com/watch?v=x'), startsWith('https://m.youtube.com/results'));
      expect(addressTarget('lofi', currentUrl: 'https://music.youtube.com/'), startsWith('https://m.youtube.com/results'));
      expect(addressTarget('lofi', currentUrl: 'https://notyoutube.com/'), startsWith('https://www.google.com/search'));
      expect(addressTarget('lofi', currentUrl: 'https://youtube.com.example.net/'),
          startsWith('https://www.google.com/search'));
    });

    test('while not typing, the bar shows the site, or the search words on a Google page', () {
      expect(displayAddress('https://www.prothomalo.com/bangladesh/abc?x=1'), 'prothomalo.com');
      expect(displayAddress(newTabUrl), '');
      expect(searchQueryOf('https://www.google.com/search?q=dhaka+weather&sca=1'), 'dhaka weather');
    });

    test('the first suggestion is what was typed, opening where Go would', () {
      for (final typed in ['3.14', 'youtube.com', 'how to cook rice']) {
        final first = mergeSuggestions(typed).first;
        expect(first.kind, SuggestionKind.typed);
        expect(first.url, addressTarget(typed));
      }
    });
  });

  group('tabs', () {
    test('links opened from one page sit next to it, in the order opened; closing one goes back to the page', () {
      final tabs = TabSession();
      tabs.open('news');
      tabs.open('other');
      tabs.activate('news');
      tabs.open('story1', opener: 'news', background: true);
      tabs.open('story2', opener: 'news', background: true);
      expect(tabs.ids, ['news', 'story1', 'story2', 'other']);
      tabs.activate('story2');
      expect(tabs.close('story2'), 'news');
    });

    test('closing the shown tab with no opener shows the one to its left, or the first', () {
      final tabs = TabSession();
      for (final id in ['a', 'b', 'c']) {
        tabs.open(id);
      }
      tabs.activate('b');
      expect(tabs.close('b'), 'a');
      tabs.activate('a');
      expect(tabs.close('a'), 'c');
      expect(tabs.close('c'), isNull);
      expect(tabs.length, 0);
    });

    test('closing a tab in the background leaves the shown one shown', () {
      final tabs = TabSession();
      tabs.open('a');
      tabs.open('b');
      expect(tabs.close('a'), 'b');
      expect(tabs.activeId, 'b');
    });

    test('only the last pages shown stay loaded; the shown one never drops', () {
      final tabs = TabSession(maxLive: 2);
      tabs.open('a');
      tabs.open('b');
      final dropped = tabs.open('c');
      expect(dropped, ['a']);
      expect(tabs.isLive('c'), isTrue);
      expect(tabs.activate('a'), ['b']);
      expect(tabs.isLive('a'), isTrue);
    });

    test('after a restart, the newest tabs come back with the one that was shown', () {
      final kept = newestTabs(['t1', 't2', 't3', 't4', 't5'], 4, 3);
      expect(kept.tabs, ['t3', 't4', 't5']);
      expect(kept.active, 2);
      final shownDropped = newestTabs(['t1', 't2', 't3'], 0, 2);
      expect(shownDropped.tabs, ['t2', 't3']);
      expect(shownDropped.active, 0);
    });
  });
}
