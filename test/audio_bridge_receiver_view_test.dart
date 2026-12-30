// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:toomu/app/core/utils/host_os.dart';
import 'package:toomu/app/modules/audio_bridge/audio_bridge_protocol.dart';
import 'package:toomu/app/modules/audio_bridge/views/audio_bridge_view.dart';

void main() {
  testWidgets('scanning a Toomu QR code connects without entering it', (
    tester,
  ) async {
    HostOs.override = 'android';
    addTearDown(() => HostOs.override = null);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const receiver = MethodChannel('toomu/audio_bridge');
    const scanner = MethodChannel(
      'dev.steenbakker.mobile_scanner/scanner/method',
    );
    const events = MethodChannel(
      'dev.steenbakker.mobile_scanner/scanner/event',
    );
    const orientation = MethodChannel(
      'dev.steenbakker.mobile_scanner/scanner/deviceOrientation',
    );
    final calls = <MethodCall>[];
    final cameraCalls = <String>[];
    messenger.setMockMethodCallHandler(receiver, (call) async {
      calls.add(call);
      if (call.method == 'receiverStatus') {
        return {'active': true, 'message': 'Waiting for approval on the PC…'};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(scanner, (call) async {
      cameraCalls.add(call.method);
      if (call.method == 'state') return 1;
      if (call.method == 'start') {
        return {
          'textureId': 1,
          'cameraDirection': CameraFacing.back.rawValue,
          'handlesCropAndRotation': true,
          'naturalDeviceOrientation': 'PORTRAIT_UP',
          'sensorOrientation': 90,
          'size': {'width': 480.0, 'height': 640.0},
        };
      }
      return null;
    });
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(orientation, (_) async => null);
    addTearDown(() {
      for (final channel in [receiver, scanner, events, orientation]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });

    await tester.pumpWidget(const MaterialApp(home: AudioBridgeView()));
    expect(cameraCalls, isEmpty);
    await tester.tap(find.text('Scan QR Code'));
    await tester.pumpAndSettle();
    expect(cameraCalls, contains('start'));
    final detect = tester
        .widget<MobileScanner>(find.byType(MobileScanner))
        .onDetect!;
    detect(
      const BarcodeCapture(
        barcodes: [
          Barcode(
            format: BarcodeFormat.qrCode,
            rawValue: 'https://example.com',
          ),
        ],
      ),
    );
    await tester.pump();
    expect(calls, isEmpty);
    expect(
      find.text('Scan the Toomu Audio Bridge code shown on your PC.'),
      findsOneWidget,
    );

    final invite = AudioBridgeInvite(
      '192.168.1.20',
      43210,
      Uint8List(32),
      Uint8List(16),
    );
    final capture = BarcodeCapture(
      barcodes: [
        Barcode(format: BarcodeFormat.qrCode, rawValue: invite.toString()),
      ],
    );
    detect(capture);
    detect(capture);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(find.byType(MobileScanner), findsNothing);
    expect(
      calls.where((call) => call.method == 'connectReceiver'),
      hasLength(1),
    );
    expect(calls.first.arguments['address'], '192.168.1.20');
    expect(
      cameraCalls.skip(cameraCalls.indexOf('start') + 1),
      contains('stop'),
    );
    await tester.tap(find.text('Disconnect'));
    await tester.pump();
  });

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
    expect(find.text('Scan QR Code'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('Use pairing code instead'));
    await tester.pump();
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
