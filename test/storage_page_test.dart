import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/modules/settings/views/storage_page.dart';

import 'support/download_harness.dart';

/// Settings → Storage: what Toomu takes up, and the ways to free space.
void main() {
  late DownloadHarness h;

  setUp(() async {
    h = DownloadHarness();
    await h.setUp();
  });
  tearDown(() => h.tearDown());

  void file(String path, int bytes) => File(path)
    ..createSync(recursive: true)
    ..writeAsBytesSync(List.filled(bytes, 1));

  test('downloads are counted per folder, without partial or hidden files', () async {
    final big = await h.service.saveBytes(bytes: List.filled(3000, 1), fileName: 'Big.mp4');
    await h.service.saveBytes(bytes: List.filled(1000, 1), fileName: 'Small.mp4');
    await h.service.saveBytes(bytes: List.filled(500, 1), fileName: 'Song.mp3');
    file('${h.root}/Video/Half.mp4.part', 7000);
    file('${h.root}/Video/.nomedia', 0);
    file('${h.dir.path}/private/secret.mp4', 400);
    file('${h.dir.path}/libCachedImageData/thumb.jpg', 300);

    final u = await StorageUsage.measure();
    expect(u.videos, (bytes: 4000, files: 2));
    expect(u.audio, (bytes: 500, files: 1));
    expect(u.private, (bytes: 400, files: 1));
    expect(u.cache, 300);
    expect(u.leftovers, 7000, reason: 'a .part no download owns is a leftover');
    expect(u.biggest.first.task, big);
    expect(u.biggest.map((b) => b.bytes), [3000, 1000, 500]);
    expect(u.total, 4000 + 500 + 400 + 300 + 7000);
  });

  test('clearing the cache empties the thumbnails and reports what it freed', () async {
    file('${h.dir.path}/libCachedImageData/a.jpg', 300);
    file('${h.dir.path}/libCachedImageData/b.jpg', 200);
    expect(await StorageUsage.clearCache(), 500);
    expect((await StorageUsage.measure()).cache, 0);
  });

  testWidgets('the page shows the sizes and the largest downloads', (tester) async {
    await tester.runAsync(() => h.service.saveBytes(bytes: List.filled(2048, 1), fileName: 'Holiday.mp4'));
    await tester.pumpWidget(const GetMaterialApp(home: StoragePage()));
    expect(find.text('Measuring…'), findsOneWidget);
    for (var i = 0; i < 50 && find.text('Measuring…').evaluate().isNotEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(find.text('2.0 KB used by Toomu'), findsOneWidget);
    expect(find.text('Thumbnails & browser cache'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Holiday'), 200);
    expect(find.text('Holiday'), findsOneWidget);
  });
}
