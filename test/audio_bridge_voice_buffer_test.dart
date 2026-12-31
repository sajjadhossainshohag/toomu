@TestOn('linux || mac-os')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The Windows side's buffer for the phone's voice has no Windows in it, so it is built and tried here.
void main() {
  test("the phone's voice plays on the PC without gaps, clicks or a growing delay", () {
    final dir = Directory.systemTemp.createTempSync('toomu_voice_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final built = Process.runSync(
        'c++', ['-std=c++17', '-O2', '-Wall', '-Werror', '-o', '${dir.path}/t', 'test/native/voice_buffer_test.cpp']);
    expect(built.exitCode, 0, reason: '${built.stderr}');
    final run = Process.runSync('${dir.path}/t', const []);
    expect(run.exitCode, 0, reason: '${run.stdout}');
  });
}
