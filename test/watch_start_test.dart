import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/data/models/yt_info.dart';
import 'package:toomu/app/data/providers/youtube_provider.dart';
import 'package:toomu/app/modules/youtube/controllers/youtube_controller.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';
import 'package:toomu/app/services/ytdlp_service.dart';

import 'support/temp_storage.dart';

YtInfo _info(String id) => YtInfo.fromJson({
  'id': id,
  'title': 'T',
  'formats': [
    {'format_id': '140', 'ext': 'm4a', 'vcodec': 'none', 'acodec': 'mp4a.40.2', 'abr': 129.5, 'url': 'https://a/140'},
    {'format_id': '137', 'ext': 'mp4', 'vcodec': 'avc1.640028', 'acodec': 'none', 'height': 1080, 'url': 'https://v/137'},
  ],
});

class _YtDlp extends YtDlpService {
  final asked = <String>[];
  final answers = <String, Completer<YtInfo>>{};

  @override
  Future<YtInfo> info(String url) {
    final id = Uri.parse(url).queryParameters['v']!;
    asked.add(id);
    return (answers[id] ??= Completer<YtInfo>()).future;
  }

  @override
  YtInfo? cachedInfo(String url) => null;
}

/// YouTube refused every quick lookup's links (403) for a while: each video waited ~10 s for three quick
/// lookups to fail before yt-dlp even started, ~15 s in all.
void main() {
  late Directory dir;
  late _YtDlp ytdlp;
  late Map<String, Completer<FastLinks?>> fast;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  setUp(() async {
    Get.put(StorageService(await tempBox('ws_${DateTime.now().microsecondsSinceEpoch}', dir)));
    Get.put(SettingsService().init());
    ytdlp = Get.put<YtDlpService>(_YtDlp()) as _YtDlp;
    fast = {};
    YoutubeProvider.forgetFastLookups();
    YoutubeProvider.lookUpForTest = (id, signal) => (fast[id] = Completer<FastLinks?>()).future;
  });
  tearDown(() {
    YoutubeProvider.lookUpForTest = null;
    YoutubeProvider.forgetFastLookups();
    Get.reset();
  });

  test('once quick lookups fail, the next video starts yt-dlp at once instead of after them', () async {
    final yt = YoutubeController();
    final first = yt.resolveStream('aaaaaaaaaaa', 'A');
    await pumpEventQueue();
    expect(ytdlp.asked, isEmpty, reason: 'quick lookups work as a rule: yt-dlp waits for them');
    fast['aaaaaaaaaaa']!.complete(null); // all refused
    await pumpEventQueue();
    expect(ytdlp.asked, ['aaaaaaaaaaa']);
    ytdlp.answers['aaaaaaaaaaa']!.complete(_info('aaaaaaaaaaa'));
    await first;

    final second = yt.resolveStream('bbbbbbbbbbb', 'B');
    await pumpEventQueue();
    expect(ytdlp.asked, ['aaaaaaaaaaa', 'bbbbbbbbbbb'], reason: 'started alongside the quick lookup');
    ytdlp.answers['bbbbbbbbbbb']!.complete(_info('bbbbbbbbbbb'));
    final item = await second.timeout(const Duration(seconds: 1));
    expect(item.uri, contains('137'), reason: "plays yt-dlp's links without waiting for the quick lookup to fail");
  });

  test('while quick lookups fail they are not tried for every video, only again every 2 minutes', () async {
    var now = DateTime(2026, 12, 19, 23);
    YoutubeProvider.clock = () => now;
    addTearDown(() => YoutubeProvider.clock = DateTime.now);
    final yt = YoutubeController();
    final first = yt.resolveStream('aaaaaaaaaaa', 'A');
    await pumpEventQueue();
    fast['aaaaaaaaaaa']!.complete(null);
    await pumpEventQueue();
    ytdlp.answers['aaaaaaaaaaa']!.complete(_info('aaaaaaaaaaa'));
    await first;

    now = now.add(const Duration(seconds: 30));
    final second = yt.resolveStream('bbbbbbbbbbb', 'B');
    await pumpEventQueue();
    expect(fast.keys, ['aaaaaaaaaaa'], reason: 'three refused lookups ran beside yt-dlp for every video (14 s start)');
    ytdlp.answers['bbbbbbbbbbb']!.complete(_info('bbbbbbbbbbb'));
    await second;

    now = now.add(const Duration(minutes: 2));
    final third = yt.resolveStream('ccccccccccc', 'C');
    await pumpEventQueue();
    expect(fast.keys, contains('ccccccccccc'), reason: 'tried again now and then, in case they work again');
    ytdlp.answers['ccccccccccc']!.complete(_info('ccccccccccc'));
    await third;
    fast['ccccccccccc']!.complete(null);
  });

  test('a quick lookup that works again makes yt-dlp wait for it again', () async {
    final yt = YoutubeController();
    final first = yt.resolveStream('aaaaaaaaaaa', 'A');
    await pumpEventQueue();
    fast['aaaaaaaaaaa']!.complete(null);
    await pumpEventQueue();
    ytdlp.answers['aaaaaaaaaaa']!.complete(_info('aaaaaaaaaaa'));
    await first;

    YoutubeProvider.clock = () => DateTime.now().add(const Duration(minutes: 3));
    addTearDown(() => YoutubeProvider.clock = DateTime.now);
    final second = yt.resolveStream('bbbbbbbbbbb', 'B');
    await pumpEventQueue();
    fast['bbbbbbbbbbb']!.complete(FastLinks(_info('bbbbbbbbbbb'), 'visionos', full: true));
    await second;
    final third = yt.resolveStream('ccccccccccc', 'C');
    await pumpEventQueue();
    expect(ytdlp.asked, isNot(contains('ccccccccccc')));
    fast['ccccccccccc']!.complete(FastLinks(_info('ccccccccccc'), 'visionos', full: true));
    await third;
  });
}
