import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/host_os.dart';
import 'package:toomu/app/modules/audio_bridge/audio_bridge_protocol.dart';
import 'package:toomu/app/modules/audio_bridge/views/audio_bridge_view.dart';

void main() {
  testWidgets('Android accepts a local pairing code and can disconnect', (
    tester,
  ) async {
    HostOs.override = 'android';
    addTearDown(() => HostOs.override = null);
    const channel = MethodChannel('toomu/audio_bridge');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'receiverStatus') {
        return {'active': true, 'message': 'Waiting for approval on the PC…'};
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(const MaterialApp(home: AudioBridgeView()));
    await tester.tap(find.text('Connect to PC'));
    await tester.pump();
    expect(calls, isEmpty);

    final invite = AudioBridgeInvite(
      '192.168.1.20',
      43210,
      Uint8List(32),
      Uint8List(16),
    );
    await tester.enterText(find.byType(TextField), invite.toString());
    await tester.tap(find.text('Connect to PC'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(calls.first.method, 'connectReceiver');
    expect(calls.first.arguments['address'], '192.168.1.20');
    expect(find.text('Waiting for approval on the PC…'), findsOneWidget);

    await tester.tap(find.text('Disconnect'));
    await tester.pump();
    expect(calls.last.method, 'disconnectReceiver');
    expect(find.text('Connect to PC'), findsOneWidget);
  });
}
