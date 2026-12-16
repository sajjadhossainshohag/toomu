// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/modules/private_folder/views/pin_keypad.dart';

/// The private folder's PIN pad: big keys that fill the screen under the title, no empty gap below them.
void main() {
  Future<void> pumpPad(WidgetTester tester, Size screen) async {
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: <Widget>[
            const SizedBox(height: 260), // header, lock icon, title, dots and message
            Expanded(child: PinKeypad(onDigit: (_) {}, onBackspace: () {})),
          ],
        ),
      ),
    ));
  }

  testWidgets('PIN keypad keys are big and reach the bottom of a phone screen, no gap under them', (tester) async {
    await pumpPad(tester, const Size(400, 860));
    final one = tester.getRect(find.byKey(const ValueKey('pin-key-1')));
    final zero = tester.getRect(find.byKey(const ValueKey('pin-key-0')));
    expect(one.width, greaterThanOrEqualTo(90), reason: 'keys use the width of the screen');
    expect(one.height, greaterThanOrEqualTo(80), reason: 'keys use the height left under the title');
    expect(860 - zero.bottom, lessThan(40), reason: 'the last row sits at the bottom, not above an empty gap');
  });

  testWidgets('PIN keypad fits a short window without overflowing', (tester) async {
    await pumpPad(tester, const Size(430, 600)); // Windows' smallest window
    expect(tester.takeException(), isNull);
    expect(tester.getRect(find.byKey(const ValueKey('pin-key-0'))).bottom, lessThanOrEqualTo(600));
  });

  testWidgets('PIN keypad keys stay a sensible size on a wide window', (tester) async {
    await pumpPad(tester, const Size(1400, 1000));
    expect(tester.getRect(find.byKey(const ValueKey('pin-key-5'))).width, lessThanOrEqualTo(160));
  });

  testWidgets('PIN keypad digits and delete reach the controller', (tester) async {
    final typed = <String>[];
    var deleted = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PinKeypad(onDigit: typed.add, onBackspace: () => deleted++)),
    ));
    await tester.tap(find.text('7'));
    await tester.tap(find.text('0'));
    await tester.tap(find.byTooltip('Delete digit'));
    expect(typed, ['7', '0']);
    expect(deleted, 1);
  });
}
