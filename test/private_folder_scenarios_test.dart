import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:toomu/app/modules/private_folder/controllers/private_folder_controller.dart';
import 'package:toomu/app/services/private_vault.dart';
import 'package:toomu/app/services/storage_service.dart';

import 'support/temp_storage.dart';

/// The private folder's screen as people use it: the first PIN (typed twice), unlocking, a wrong PIN,
/// changing the PIN, a forgotten PIN on a phone without a fingerprint. The phone has no fingerprint here
/// (local_auth isn't there), so only the PIN opens it.
void main() {
  late Directory dir;
  var n = 0;

  setUp(() async {
    dir = await useTempStorageDir();
    Get.testMode = true;
    Get.put(StorageService(await tempBox('pf_${n++}', dir)));
  });
  tearDown(() async {
    Get.reset();
    await deleteTempStorageDir(dir);
  });

  Future<PrivateFolderController> openScreen() async {
    if (Get.isRegistered<PrivateFolderController>()) Get.delete<PrivateFolderController>(force: true);
    final c = Get.put(PrivateFolderController());
    for (var i = 0; i < 100 && c.stage.value == PrivateStage.loading; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return c;
  }

  Future<void> type(PrivateFolderController c, String digits) async {
    for (final d in digits.split('')) {
      c.press(d);
    }
    // The PIN is checked (hashed) off the key press.
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  File privateFile(String name) =>
      File('${dir.path}/private/$name')..createSync(recursive: true)..writeAsStringSync('x');

  test('the first time: a PIN typed differently the second time is asked again; the same one opens it', () async {
    final c = await openScreen();
    expect(c.stage.value, PrivateStage.create);
    await type(c, '1234');
    expect(c.stage.value, PrivateStage.confirm);
    await type(c, '1243');
    expect(c.stage.value, PrivateStage.create);
    expect(c.error.value, contains("didn't match"));
    await type(c, '1234');
    await type(c, '1234');
    expect(c.stage.value, PrivateStage.open);
    expect(c.error.value, isNull);
  });

  test('next time it is locked; a wrong PIN says so, the right one shows the files', () async {
    var c = await openScreen();
    await type(c, '2580');
    await type(c, '2580');
    privateFile('Secret.mp4');
    c = await openScreen();
    expect(c.stage.value, PrivateStage.locked);
    expect(c.files, isEmpty);
    await type(c, '1111');
    expect(c.stage.value, PrivateStage.locked);
    expect(c.error.value, 'Wrong PIN');
    c.press('2');
    expect(c.error.value, isNull, reason: 'typing again clears the message');
    await type(c, '580');
    expect(c.stage.value, PrivateStage.open);
    expect(c.files.map(PrivateFolderController.nameOf), ['Secret.mp4']);
  });

  test('backspace takes back a wrong digit before the PIN is complete', () async {
    var c = await openScreen();
    await type(c, '2580');
    await type(c, '2580');
    c = await openScreen();
    await type(c, '259');
    c.backspace();
    await type(c, '80');
    expect(c.stage.value, PrivateStage.open);
  });

  test('five wrong PINs make it wait, and the right PIN does not open it meanwhile', () async {
    var c = await openScreen();
    await type(c, '2580');
    await type(c, '2580');
    c = await openScreen();
    for (var i = 0; i < PrivateVault.maxTries; i++) {
      await type(c, '0000');
    }
    expect(c.error.value, startsWith('Too many tries'));
    await type(c, '2580');
    expect(c.stage.value, PrivateStage.locked);
  });

  test('a changed PIN opens it next time, the old one no longer does', () async {
    var c = await openScreen();
    await type(c, '1234');
    await type(c, '1234');
    c.changePin();
    expect(c.files, isEmpty);
    await type(c, '9876');
    await type(c, '9876');
    expect(c.stage.value, PrivateStage.open);
    c = await openScreen();
    await type(c, '1234');
    expect(c.stage.value, PrivateStage.locked);
    await type(c, '9876');
    expect(c.stage.value, PrivateStage.open);
  });

  test('a forgotten PIN on a phone without a fingerprint cannot be reset', () async {
    var c = await openScreen();
    await type(c, '1234');
    await type(c, '1234');
    c = await openScreen();
    await c.forgotPin();
    expect(c.stage.value, PrivateStage.locked);
    expect(c.error.value, contains("can't be opened"));
  });
}
