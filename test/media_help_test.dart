import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/error_text.dart';
import 'package:toomu/app/data/models/captured_media.dart';
import 'package:toomu/app/data/providers/ytdlp/ytdlp_bridge.dart';
import 'package:toomu/app/data/models/download_task.dart';
import 'package:toomu/app/modules/browser/media_help.dart';
import 'package:toomu/app/services/crash_report_service.dart';

/// When the browser finds nothing to download, the media sheet says why and the site can be reported.
void main() {
  CapturedMedia media({bool protected = false}) => CapturedMedia(
        url: 'https://cdn.example.com/v.m3u8',
        type: CapturedType.hls,
        kind: DownloadKind.video,
        pageUrl: 'https://example.com/watch',
        headers: const {},
        protected: protected,
      );

  MediaHelp? explain(String page, {List<CapturedMedia> items = const [], String? error}) =>
      MediaHelp.explain(pageUrl: page, items: items, searchError: error);

  test('nothing is explained while something on the page can be downloaded', () {
    expect(explain('https://example.com/watch', items: [media(), media(protected: true)]), isNull);
  });

  test('a page with only DRM videos says they are protected, and is not worth reporting', () {
    final help = explain('https://example.com/watch', items: [media(protected: true)])!;
    expect(help.title, 'This video is protected');
    expect(help.canReport, isFalse);
  });

  test('a streaming service is known to be protected before anything is caught', () {
    expect(explain('https://www.netflix.com/watch/8119')!.canReport, isFalse);
    expect(explain('https://www.chorki.com/videos/1')!.canReport, isFalse);
    expect(explain('https://notnetflix.com/watch')!.canReport, isTrue);
  });

  test('the reason the deep search gave decides the advice', () {
    expect(explain('https://example.com/v', error: 'This video is private. Sign in to view it')!.title, 'Sign in first');
    // As ErrorText shows them.
    expect(explain('https://example.com/v', error: ErrorText.of(YtDlpException('ERROR: HTTP Error 403: Forbidden')))!.title,
        'The site turned the search away');
    expect(explain('https://example.com/v', error: ErrorText.of(YtDlpException('ERROR: [x] 1: Private video')))!.title,
        'Sign in first');
    expect(explain('https://example.com/v', error: ErrorText.of(const SocketException('down')))!.canReport, isFalse);
    final plain = explain('https://example.com/v', error: 'Unsupported URL: https://example.com/v')!;
    expect(plain.title, 'No video found yet');
    expect(plain.message, contains('once it plays'));
    expect(plain.canReport, isTrue);
  });

  test("Toomu's own pages get no advice", () {
    expect(explain('toomu://newtab'), isNull);
    expect(explain('about:blank'), isNull);
  });

  test('a report names the site and path, never the query or fragment', () {
    expect(MediaHelp.reportedPage('https://www.example.com/watch/12?user=me&token=abc#t=3'), 'www.example.com/watch/12');
  });

  group('sending a report', () {
    late HttpServer relay;
    late List<Map<String, dynamic>> got;
    late List<int> answers;

    setUp(() async {
      got = [];
      answers = [];
      relay = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      relay.listen((req) async {
        got.add(jsonDecode(await utf8.decodeStream(req)) as Map<String, dynamic>);
        req.response.statusCode = answers.isEmpty ? 200 : answers.removeAt(0);
        await req.response.close();
      });
    });
    tearDown(() => relay.close(force: true));

    CrashReporter reporter() => CrashReporter(
          dir: Directory.systemTemp,
          endpoint: 'http://127.0.0.1:${relay.port}/report',
          appKey: 'k',
          version: 'v1',
          platform: 'android',
        );

    test('a site report goes to the relay as its own kind', () async {
      expect(await reporter().sendSiteReport(page: 'example.com/watch', details: 'caught: 0'), isTrue);
      expect(got.single['kind'], 'site');
      expect(got.single['message'], 'No video found on example.com/watch');
    });

    test('a relay from before site reports still takes it, one row per page', () async {
      answers = [400];
      expect(await reporter().sendSiteReport(page: 'example.com/watch', details: 'caught: 0'), isTrue);
      expect(got.map((b) => b['kind']), ['site', 'dart']);
      expect(got.last['stack'], startsWith('#0 site example.com/watch'));
    });

    test('a report that does not get through says so', () async {
      answers = [500];
      expect(await reporter().sendSiteReport(page: 'example.com/watch', details: ''), isFalse);
    });
  });
}
