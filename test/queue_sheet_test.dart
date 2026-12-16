import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/data/models/track.dart';
import 'package:toomu/app/modules/player/views/widgets/queue_sheet.dart';
import 'package:toomu/app/services/audio_player_service.dart';
import 'package:toomu/app/services/storage_service.dart';

import 'support/temp_storage.dart';

void main() {
  late Directory dir;

  setUpAll(() async => dir = await useTempStorageDir());
  tearDownAll(() => deleteTempStorageDir(dir));

  testWidgets('the next song starting while the queue is open moves the "now playing" mark to it', (tester) async {
    late AudioPlayerService audio;
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('queue_main', dir)));
      Get.put(StorageService(await tempBox('queue_queue', dir)), tag: StorageService.queueBox);
      audio = Get.put(AudioPlayerService());
    });
    addTearDown(Get.reset);
    audio.queue.assignAll([
      for (var i = 0; i < 3; i++) Track(id: 'local:$i', title: 'Song $i', uri: 'file:///m/$i.mp3'),
    ]);
    audio.currentIndex.value = 0;
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: QueueSheet()))),
    );
    double markAt() => tester.getCenter(find.byIcon(Icons.graphic_eq_rounded)).dy;
    expect(markAt(), closeTo(tester.getCenter(find.text('Song 0')).dy, 24));

    audio.currentIndex.value = 1; // the song ended, the next one plays
    await tester.pump();
    expect(markAt(), closeTo(tester.getCenter(find.text('Song 1')).dy, 24));
  });

  testWidgets('dragging a song one row down puts it right after the next one', (tester) async {
    late _MovesAudio audio;
    await tester.runAsync(() async {
      Get.put(StorageService(await tempBox('queue_main2', dir)));
      Get.put(StorageService(await tempBox('queue_queue2', dir)), tag: StorageService.queueBox);
      audio = Get.put<AudioPlayerService>(_MovesAudio()) as _MovesAudio;
    });
    addTearDown(Get.reset);
    audio.queue.assignAll([
      for (var i = 0; i < 3; i++) Track(id: 'local:$i', title: 'Song $i', uri: 'file:///m/$i.mp3'),
    ]);
    audio.currentIndex.value = 2;
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: QueueSheet()))),
    );
    final rowHeight = tester.getCenter(find.text('Song 1')).dy - tester.getCenter(find.text('Song 0')).dy;
    final drag = await tester.startGesture(tester.getCenter(find.byIcon(Icons.drag_handle_rounded).first));
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await drag.moveBy(Offset(0, rowHeight * 0.2));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await drag.up();
    await tester.pumpAndSettle();

    expect(audio.moves, [(0, 1)]); // Song 1, Song 0, Song 2
  });
}

/// Records the moves the sheet asks for (the test's player has no songs to move).
class _MovesAudio extends AudioPlayerService {
  final moves = <(int, int)>[];

  @override
  Future<void> move(int from, int to) async => moves.add((from, to));
}
