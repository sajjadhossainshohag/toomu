// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/host_os.dart';
import 'package:toomu/app/modules/audio_bridge/views/audio_bridge_view.dart';

void main() {
  testWidgets('Windows sharing setup fits a narrow window', (tester) async {
    HostOs.override = 'windows';
    addTearDown(() => HostOs.override = null);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 620);
    addTearDown(tester.view.reset);

    const channel = MethodChannel('toomu/audio_bridge');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'listEndpoints') {
        return [
          {
            'id': 'headphones',
            'name': 'Wireless headphones with a long descriptive Windows label',
          },
        ];
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(const MaterialApp(home: AudioBridgeView()));
    await tester.pump();
    expect(find.text('Network address'), findsOneWidget);
    expect(find.text('Sound source'), findsOneWidget);
    expect(find.byTooltip('Refresh local addresses'), findsOneWidget);
    expect(find.text('Start Sharing Audio'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
