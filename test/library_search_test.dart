import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/library_search.dart';
import 'package:toomu/app/data/models/download_task.dart';

import 'support/counted_folders.dart';

/// Downloads search: titles and channels, and the words said in downloaded videos (their subtitles).
void main() {
  DownloadTask task(String id, String title, {String author = '', DownloadStatus status = DownloadStatus.completed}) =>
      DownloadTask(
        id: id,
        title: title,
        author: author,
        kind: DownloadKind.video,
        extension: 'mp4',
        filePath: '/d/$id.mp4',
        createdAt: DateTime(2026),
        status: status,
      );

  test('SRT and WebVTT lines are read with their start times, without tags or repeats', () {
    const srt = '1\r\n00:00:01,500 --> 00:00:03,000\r\nHello <i>there</i>\r\nfriend\r\n\r\n'
        '2\r\n00:01:02,000 --> 00:01:04,000\r\nHow to cook biriyani\r\n';
    expect(LibrarySearch.parseCues(srt), [
      (start: const Duration(seconds: 1, milliseconds: 500), text: 'Hello there friend'),
      (start: const Duration(minutes: 1, seconds: 2), text: 'How to cook biriyani'),
    ]);
    const vtt = 'WEBVTT\n\n01:00:05.25 --> 01:00:06.000 align:start\n<c>rice</c> first\n\n'
        '01:00:06.000 --> 01:00:07.000\nrice first\n\n01:00:07.000 --> 01:00:08.000\n\n';
    expect(LibrarySearch.parseCues(vtt), [
      (start: const Duration(hours: 1, seconds: 5, milliseconds: 250), text: 'rice first'),
    ]);
  });

  test('every word of the search must be in the title or channel, in any case and order', () {
    final a = task('a', 'Chicken Biriyani at home', author: 'Rumki Kitchen');
    final b = task('b', 'Football highlights');
    expect(LibrarySearch.search('biriyani rumki', [a, b], const {}).map((h) => h.task), [a]);
    expect(LibrarySearch.search('  ', [a, b], const {}), isEmpty);
  });

  test('a video is found by a line said in it, at that moment; title matches come first', () {
    final a = task('a', 'Cooking show');
    final b = task('b', 'Dal recipe');
    final said = {
      'a': SaidLines([
        (start: const Duration(seconds: 5), text: 'Welcome back'),
        (start: const Duration(minutes: 3), text: 'Now add the DAL and stir'),
        (start: const Duration(minutes: 4), text: 'more dal'),
      ]),
    };
    final hits = LibrarySearch.search('dal', [a, b], said);
    expect(hits.map((h) => h.task), [b, a]);
    expect(hits.last.at, const Duration(minutes: 3));
    expect(hits.last.line, 'Now add the DAL and stir');
    expect(hits.first.at, isNull);
    // The first and the last line too, and never words of two lines together.
    expect(LibrarySearch.search('welcome', [a], said).single.at, const Duration(seconds: 5));
    expect(LibrarySearch.search('MORE dal', [a], said).single.line, 'more dal');
    expect(LibrarySearch.search('back now', [a], said), isEmpty);
    expect(LibrarySearch.search('stirmore', [a], said), isEmpty);
  });

  test('lines whose lower case is longer (Turkish İ) are still found at their own time', () {
    final said = {
      'a': SaidLines([
        (start: const Duration(seconds: 1), text: 'İİİİİİİİİİ'),
        (start: const Duration(seconds: 2), text: 'merhaba'),
        (start: const Duration(seconds: 3), text: 'son'),
      ]),
    };
    final hit = LibrarySearch.search('merhaba', [task('a', 'x')], said).single;
    expect(hit.at, const Duration(seconds: 2));
    expect(hit.line, 'merhaba');
  });

  test("subtitles saved beside a downloaded video are read for search", () async {
    final dir = await Directory.systemTemp.createTemp('toomu_lib_');
    addTearDown(() => dir.delete(recursive: true));
    File('${dir.path}/Show.mp4').writeAsStringSync('x');
    File('${dir.path}/Show.en.srt').writeAsStringSync('1\n00:00:09,000 --> 00:00:10,000\nsecret ingredient\n');
    File('${dir.path}/Other.mp4').writeAsStringSync('x');
    final cues = LibrarySearch.readCues([
      (id: 's', path: '${dir.path}/Show.mp4'),
      (id: 'o', path: '${dir.path}/Other.mp4'),
    ]);
    expect(cues.keys, ['s']);
    expect(cues['s']!.cues.single.text, 'secret ingredient');
  });

  test('reading the subtitles of many downloads lists their folder once, not once per video', () async {
    final dir = await Directory.systemTemp.createTemp('toomu_lib_');
    addTearDown(() => dir.delete(recursive: true));
    for (var i = 0; i < 40; i++) {
      File('${dir.path}/Show $i.mp4').writeAsStringSync('x');
      File('${dir.path}/Show $i.en.srt').writeAsStringSync('1\n00:00:09,000 --> 00:00:10,000\nline $i\n');
    }
    late Map<String, SaidLines> cues;
    final listed = foldersListed(
      () => cues = LibrarySearch.readCues([for (var i = 0; i < 40; i++) (id: '$i', path: '${dir.path}/Show $i.mp4')]),
    );
    expect(listed, 1);
    expect(cues, hasLength(40));
    expect(cues['7']!.cues.single.text, 'line 7');
  });
}
