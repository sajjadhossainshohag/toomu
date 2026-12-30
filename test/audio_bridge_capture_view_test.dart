// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/modules/audio_bridge/views/audio_bridge_capture_view.dart';

void main() {
  const channel = MethodChannel('toomu/audio_bridge');

  void mockCapture(Future<Object?> Function(MethodCall) handler) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, handler);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  testWidgets('selects an output, shows the native capture status and stops', (
    tester,
  ) async {
    String? startedWith;
    var running = false;
    mockCapture((call) async {
      switch (call.method) {
        case 'listEndpoints':
          return [
            {'id': 'speakers', 'name': 'Speakers'},
          ];
        case 'startCapture':
          startedWith = call.arguments as String;
          running = true;
          return null;
        case 'captureStatus':
          return {
            'running': running,
            'endpoint': 'speakers',
            'frames': 240,
            'peak': 0.5,
            'error': '',
          };
        case 'stopCapture':
          running = false;
          return null;
      }
      throw MissingPluginException(call.method);
    });
    await tester.pumpWidget(const MaterialApp(home: AudioBridgeCaptureView()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Default Windows output'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speakers').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Test Audio Capture'));
    await tester.pumpAndSettle();

    expect(startedWith, 'speakers');
    expect(find.text('Capturing Windows audio'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.5,
    );

    await tester.tap(find.text('Stop Capture'));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(running, isFalse);
    expect(find.text('Test Audio Capture'), findsOneWidget);
  });

  testWidgets(
    'uses the system default and stops capture when the page closes',
    (tester) async {
      final actions = <String>[];
      mockCapture((call) async {
        switch (call.method) {
          case 'listEndpoints':
            return [];
          case 'startCapture':
            actions.add('start:${call.arguments}');
            return null;
          case 'captureStatus':
            return {'running': true, 'frames': 0, 'peak': 0.0};
          case 'stopCapture':
            actions.add('stop');
            return null;
        }
        throw MissingPluginException(call.method);
      });

      await tester.pumpWidget(
        const MaterialApp(home: AudioBridgeCaptureView()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Test Audio Capture'));
      await tester.pumpAndSettle();
      expect(actions, ['start:']);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 250));
      expect(actions, ['start:', 'stop']);
    },
  );

  testWidgets('shows the endpoint error and allows another capture attempt', (
    tester,
  ) async {
    var attempts = 0;
    mockCapture((call) async {
      switch (call.method) {
        case 'listEndpoints':
          return [];
        case 'startCapture':
          attempts++;
          return null;
        case 'captureStatus':
          return {
            'running': false,
            'error': 'Enable a Windows sound output, then try again',
          };
      }
      throw MissingPluginException(call.method);
    });

    await tester.pumpWidget(const MaterialApp(home: AudioBridgeCaptureView()));
    await tester.pumpAndSettle();
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('Test Audio Capture'));
      await tester.pumpAndSettle();
      expect(
        find.text('Enable a Windows sound output, then try again'),
        findsOneWidget,
      );
    }
    expect(attempts, 2);
  });
}
