import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/json_off_thread.dart';
import 'package:toomu/app/data/providers/ytdlp/ytdlp_bridge.dart';
import 'package:toomu/app/services/ytdlp_service.dart';

String _big(Map<String, Object?> json) => jsonEncode({...json, 'pad': 'x' * (offThreadJsonChars + 10)});

Map<String, dynamic> _parse(String text) => {'length': text.length, ...jsonDecode(text) as Map<String, dynamic>};

void main() {
  test('small and large JSON decode to the same thing, wherever it runs', () async {
    expect(await decodeJsonOffThread('{"a":[1,2]}'), {
      'a': [1, 2],
    });
    final big = await decodeJsonOffThread(_big({'a': 1})) as Map<String, dynamic>;
    expect(big['a'], 1);
    expect(big['pad'], hasLength(offThreadJsonChars + 10));
  });

  test('a parser runs on the large text too', () async {
    final text = _big({'id': 'abc'});
    final out = await parseOffThread(text, _parse);
    expect(out['id'], 'abc');
    expect(out['length'], text.length);
  });

  test('bad JSON fails the future, small or large', () async {
    await expectLater(decodeJsonOffThread('{nope'), throwsFormatException);
    await expectLater(decodeJsonOffThread('{nope${' ' * offThreadJsonChars}'), throwsFormatException);
  });

  test("yt-dlp's HD check reads a several-MB lookup off the UI thread with the same answer", () async {
    final hd = YtDlpResult(exitCode: 0, out: _big({
      'formats': [
        {'vcodec': 'avc1', 'acodec': 'none'},
        {'vcodec': 'none', 'acodec': 'mp4a'},
      ],
    }), err: '');
    final combined = YtDlpResult(exitCode: 0, out: _big({
      'formats': [
        {'vcodec': 'avc1', 'acodec': 'mp4a'},
      ],
    }), err: '');
    expect(await YtDlpService.hasAdaptiveVideoOffThread(hd), isTrue);
    expect(await YtDlpService.hasAdaptiveVideoOffThread(combined), isFalse);
    expect(await YtDlpService.hasAdaptiveVideoOffThread(const YtDlpResult(exitCode: 0, out: 'nope', err: '')), isFalse);
  });
}
