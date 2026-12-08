import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_storage/get_storage.dart';

Future<Directory> useTempStorageDir() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  final dir = await Directory.systemTemp.createTemp('toomu_test_');
  // GetStorage asks path_provider for a folder even when given a path.
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (_) async => dir.path,
  );
  return dir;
}

Future<void> deleteTempStorageDir(Directory dir) async {
  try {
    await dir.delete(recursive: true);
  } on FileSystemException {
    // Windows: a box file may still be open; the OS cleans its temp folder.
  }
}

Future<GetStorage> tempBox(String name, Directory dir) async {
  final box = GetStorage(name, dir.path);
  await box.initStorage;
  return box;
}

/// Waits until [box] has written everything to disk. GetStorage's write()
/// returns before its file is written (the flush runs in a later microtask,
/// then on the box's queue), so a test that deletes the folder right after
/// gets "Cannot create file ….bak" from the late flush.
Future<void> flushBox(GetStorage box) async {
  // Work still ending (a download's last save after a pause, say) can write once more after a flush; its save
  // would then hit the deleted folder (PathNotFoundException on the box's .bak). Flush until the box is quiet.
  var wrote = true;
  final stop = box.listen(() => wrote = true);
  try {
    for (var i = 0; i < 20 && wrote; i++) {
      wrote = false;
      await Future<void>.delayed(Duration.zero); // lets the scheduled flush join the queue
      await box.queue.add(() async {}); // the queue runs jobs in order
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  } finally {
    stop();
  }
}
