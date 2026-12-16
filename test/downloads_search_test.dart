import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/data/models/download_task.dart';
import 'package:toomu/app/modules/downloads/controllers/downloads_controller.dart';
import 'package:toomu/app/modules/downloads/views/downloads_view.dart';
import 'package:toomu/app/modules/home/controllers/home_controller.dart';
import 'package:toomu/app/services/download_service.dart';
import 'package:toomu/app/services/remote_config_service.dart';
import 'package:toomu/app/services/settings_service.dart';
import 'package:toomu/app/services/storage_service.dart';

import 'support/temp_storage.dart';

class _Home extends HomeController {
  @override
  // ignore: must_call_super
  void onReady() {}
}

void main() {
  late Directory dir;
  var n = 0;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  testWidgets('Downloads search finds a video by its title and by a line said in it', (tester) async {
    late DownloadsController c;
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('dls_${n++}', dir)));
      for (final tag in [StorageService.downloadsBox, StorageService.logsBox, StorageService.positionsBox]) {
        Get.put(StorageService(await tempBox('dls_${n++}', dir)), tag: tag);
      }
      Get.put(SettingsService().init());
      Get.put(RemoteConfigService());
      Get.put(DownloadService());
      File('${dir.path}/Cooking.mp4').writeAsStringSync('x');
      File('${dir.path}/Cooking.en.srt').writeAsStringSync('1\n00:02:10,000 --> 00:02:12,000\nadd the secret masala\n');
    });
    addTearDown(Get.reset);
    Get.put<HomeController>(_Home());
    c = Get.put(DownloadsController());
    DownloadService.to.tasks.addAll([
      for (final (id, title) in [('1', 'Cooking'), ('2', 'Football final')])
        DownloadTask(
          id: id,
          title: title,
          kind: DownloadKind.video,
          extension: 'mp4',
          filePath: '${dir.path}/$title.mp4',
          createdAt: DateTime(2026),
          status: DownloadStatus.completed,
        ),
    ]);
    await tester.pumpWidget(const GetMaterialApp(home: Scaffold(body: DownloadsView())));

    await tester.tap(find.byTooltip('Search downloads'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500))); // subtitles read

    await tester.enterText(find.byType(TextField), 'football');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Football final'), findsOneWidget);
    expect(find.text('Cooking'), findsNothing);

    await tester.enterText(find.byType(TextField), 'secret masala');
    await tester.pump(const Duration(milliseconds: 300));
    expect(c.hits.single.at, const Duration(minutes: 2, seconds: 10));
    expect(find.text('Cooking'), findsOneWidget);
    expect(find.textContaining('add the secret masala'), findsOneWidget);

    await tester.tap(find.byTooltip('Close search'));
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Completed (2)'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1)); // the search's debounce
  });
}
