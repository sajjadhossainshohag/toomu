import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/mpv_players.dart';

/// SIGSEGV in libmpv under av_log, opening a video after the app was closed and opened again: the player made
/// before the close still called into the Dart that had gone. The crash itself needs a real libmpv; these
/// check which players a new start silences.
void main() {
  late Directory dir;
  late File file;
  final silenced = <int>[];

  MpvPlayers start([String process = '7012 889900']) =>
      MpvPlayers(file, process: process, silence: silenced.add);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('players');
    file = File('${dir.path}/mpv_players');
    silenced.clear();
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('reopening the app silences the players the closed one left, once', () {
    start()
      ..silenceLeftovers()
      ..add(111)
      ..add(222);
    expect(silenced, isEmpty);

    start().silenceLeftovers();
    expect(silenced, [111, 222]);

    silenced.clear();
    start().silenceLeftovers();
    expect(silenced, isEmpty);
  });

  test("another process's players are not touched: their addresses point at nothing now", () {
    start('7012 889900').add(111);
    final next = start('7012 990011'); // the same pid again, a new process
    expect(next.silenceLeftovers(), 0);
    expect(silenced, isEmpty);
    next.add(333);
    expect(file.readAsStringSync(), '7012 990011\n333');
  });

  test('a half-written or missing note is no trouble', () {
    expect(start().silenceLeftovers(), 0);
    file.writeAsStringSync('7012 889900\n111\nnot a number');
    expect(start().silenceLeftovers(), 1);
    expect(silenced, [111]);
  });
}
