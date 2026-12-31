// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:toomu/app/core/theme/app_theme.dart';
import 'package:toomu/app/core/utils/host_os.dart';
import 'package:toomu/app/modules/audio_bridge/audio_bridge_protocol.dart';
import 'package:toomu/app/modules/audio_bridge/audio_bridge_sender.dart';
import 'package:toomu/app/modules/audio_bridge/views/audio_bridge_scan_view.dart';
import 'package:toomu/app/modules/audio_bridge/views/audio_bridge_sheet.dart';
import 'package:toomu/app/services/audio_bridge_service.dart';

/// Audio Bridge as people use it, on the PC and on the phone: the sheet, its service, and what goes on when
/// the sheet is closed. The native side is the `toomu/audio_bridge` channel here.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final invite = AudioBridgeInvite(['192.168.1.20', '10.0.0.5'], 50123, Uint8List(32), Uint8List(16));
  final calls = <MethodCall>[];
  final senders = <_Sender>[];
  var status = <String, Object?>{};
  late AudioBridgeService service;

  void start(String os) {
    HostOs.override = os;
    service = Get.put(AudioBridgeService(startSender: (_, emit) async {
      senders.add(_Sender(emit));
      return senders.last;
    }));
  }

  /// Something tells the phone's screen what the native side does.
  Future<void> phone(WidgetTester tester, String phase, {String pc = 'Desk', String? message, bool quiet = false, bool again = false, int? delay, bool bluetooth = false}) async {
    await messenger.handlePlatformMessage(
      'toomu/audio_bridge',
      const StandardMethodCodec().encodeMethodCall(MethodCall('state', {
        'phase': phase,
        'pc': pc,
        'message': message,
        'quiet': quiet,
        'canReconnect': again,
        'volume': 1.0,
        'delay': delay,
        'bluetooth': bluetooth,
      })),
      (_) {},
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> open(WidgetTester tester, {Size size = const Size(430, 860), ThemeData? theme}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GetMaterialApp(
      theme: theme ?? AppTheme.dark,
      home: const Scaffold(body: Center(child: TextButton(onPressed: AudioBridgeSheet.show, child: Text('open')))),
    ));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> closeSheet(WidgetTester tester) async {
    Get.back<void>();
    await settle(tester);
    expect(find.text('Audio Bridge'), findsNothing);
  }

  /// A walk through the feature; at its end the sheet closes and the sharing ends, as in the app.
  void scenario(String name, Future<void> Function(WidgetTester) walk) => testWidgets(name, (tester) async {
        await walk(tester);
        if (find.text('Audio Bridge').evaluate().isNotEmpty) Get.back<void>();
        await service.stop();
        await settle(tester);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpWidget(const SizedBox());
      });

  Iterable<String> called() => calls.map((c) => c.method).where((m) => m != 'captureStatus');

  setUp(() {
    calls.clear();
    senders.clear();
    status = {'running': true, 'peak': 0.4, 'error': ''};
    messenger.setMockMethodCallHandler(AudioBridgeService.channel, (call) async {
      calls.add(call);
      if (call.method == 'captureStatus') return status;
      if (call.method == 'listEndpoints') {
        return [
          {'id': 'a', 'name': 'Speakers (Realtek)'},
          {'id': 'b', 'name': 'Headphones (USB Audio)'},
        ];
      }
      return null;
    });
  });
  setUp(() => messenger.setMockMethodCallHandler(SystemChannels.platform, (_) async => null)); // the clipboard
  tearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    AudioBridgeService.channel.setMethodCallHandler(null);
    messenger.setMockMethodCallHandler(AudioBridgeService.channel, null);
    Get.reset();
    HostOs.override = null;
  });

  group('PC', () {
    Future<void> shared(WidgetTester tester) async {
      start('windows');
      await open(tester);
      senders.last.emit(BridgeEvent.code, '$invite');
      senders.last.emit(BridgeEvent.asking, 'realme 11');
      await tester.pump();
      await tester.tap(find.text('Allow'));
      await tester.pump();
      expect(senders.last.said, ['approve']);
      senders.last.emit(BridgeEvent.sharing, 'realme 11');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
    }

    scenario('opening it shows the code at once, closing it again stops sharing', (tester) async {
      start('windows');
      await open(tester);
      expect(senders, hasLength(1));
      senders.last.emit(BridgeEvent.code, '$invite');
      await tester.pump();
      expect(find.text('Scan this with your phone'), findsOneWidget);
      await closeSheet(tester);
      expect(senders.last.said, ['close']);
      expect(service.active, isFalse);
    });

    scenario('the sound goes on when the sheet is closed', (tester) async {
      await shared(tester);
      expect(called(), ['listEndpoints', 'startCapture']);
      expect(find.text("Playing this PC's sound"), findsOneWidget);
      await closeSheet(tester);
      expect(senders.last.said, ['approve']);
      expect(service.phase.value, BridgePhase.sharing);

      // Opened again, it shows the phone, and Stop ends it.
      await tester.tap(find.text('open'));
      await settle(tester);
      expect(senders, hasLength(1));
      await tester.tap(find.text('Stop sharing'));
      await settle(tester);
      expect(senders.last.said, ['approve', 'close']);
      expect(called().last, 'stopCapture');
    });

    scenario('a phone that comes back by itself is heard without another Allow', (tester) async {
      await shared(tester);
      await closeSheet(tester);
      senders.last.emit(BridgeEvent.left, 'realme 11');
      senders.last.emit(BridgeEvent.code, '$invite');
      await tester.pump();
      expect(called().last, 'stopCapture');
      senders.last.emit(BridgeEvent.sharing, 'realme 11');
      await tester.pump();
      expect(called().last, 'startCapture');
      expect(find.text('Allow'), findsNothing);
    });

    scenario('a phone that asks while the sheet is closed opens it', (tester) async {
      await shared(tester);
      await closeSheet(tester);
      senders.last.emit(BridgeEvent.left, 'realme 11');
      senders.last.emit(BridgeEvent.code, '$invite');
      senders.last.emit(BridgeEvent.asking, 'Another phone');
      await settle(tester);
      expect(find.text('Another phone'), findsOneWidget);
      await tester.tap(find.text('Decline'));
      expect(senders.last.said.last, 'reject ${BridgeWire.declined}');
    });

    scenario("Windows can't record: the phone isn't left waiting and the person sees why", (tester) async {
      start('windows');
      await open(tester);
      senders.last.emit(BridgeEvent.code, '$invite');
      senders.last.emit(BridgeEvent.asking, 'realme 11');
      messenger.setMockMethodCallHandler(AudioBridgeService.channel, (call) async {
        if (call.method == 'startCapture') throw PlatformException(code: 'start', message: 'No sound output.');
        return null;
      });
      await tester.pump();
      await tester.tap(find.text('Allow'));
      await tester.pump();
      expect(senders.last.said, ['reject ${BridgeWire.noSound}']);
      senders.last.emit(BridgeEvent.code, '$invite');
      await tester.pump();
      expect(find.text('No sound output.'), findsOneWidget);
    });

    scenario('a silent PC says so', (tester) async {
      await shared(tester);
      status = {'running': true, 'peak': 0.0, 'error': ''};
      service.quiet.value = true;
      await tester.pump();
      expect(find.text('Connected. Nothing is playing on this PC.'), findsOneWidget);
    });

    scenario('sound that stops coming from Windows ends it with the reason', (tester) async {
      await shared(tester);
      status = {'running': false, 'peak': 0.0, 'error': 'Windows stopped providing sound.'};
      await settle(tester);
      expect(find.text('Windows stopped providing sound.'), findsOneWidget);
      expect(senders.last.said.last, 'close');
      await tester.tap(find.text('Share again'));
      await tester.pump();
      expect(senders, hasLength(2));
    });

    scenario('another sound output is taken while the phone listens', (tester) async {
      await shared(tester);
      await tester.tap(find.text('Windows default'));
      await settle(tester);
      await tester.tap(find.text('Headphones (USB Audio)'));
      await settle(tester);
      expect(called().skip(2), ['stopCapture', 'startCapture']);
      expect(calls.lastWhere((c) => c.method == 'startCapture').arguments, 'b');
      expect(senders.last.said, ['approve'], reason: 'the phone stays connected');
    });

    scenario('a PC on no network says what to do', (tester) async {
      start('windows');
      await open(tester);
      senders.last.emit(BridgeEvent.code, '');
      await tester.pump();
      expect(find.textContaining("isn't on a network"), findsOneWidget);
    });
  });

  group('phone', () {
    scenario('a pasted code connects, and closing the sheet leaves the sound on', (tester) async {
      start('android');
      await open(tester);
      await tester.tap(find.text('Paste the code instead'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'hello');
      await tester.tap(find.text('Connect'));
      await settle(tester);
      expect(find.textContaining("isn't an Audio Bridge code"), findsOneWidget);
      expect(called(), isNot(contains('connect')));

      await tester.tap(find.text('Paste the code instead'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), '$invite');
      await tester.tap(find.text('Connect'));
      await settle(tester);
      expect(calls.last.method, 'connect');
      expect(calls.last.arguments['addresses'], ['192.168.1.20', '10.0.0.5']);

      await phone(tester, 'waiting');
      expect(find.text('Press Allow on the PC'), findsOneWidget);
      await phone(tester, 'playing');
      expect(find.text("Playing the PC's sound"), findsOneWidget);
      calls.clear();
      await closeSheet(tester);
      expect(calls, isEmpty, reason: 'nothing tells the phone to stop');

      await tester.tap(find.text('open'));
      await settle(tester);
      await tester.tap(find.text('Disconnect'));
      await settle(tester);
      expect(calls.last.method, 'disconnect');
    });

    scenario('a lost connection reconnects by itself, then offers one tap', (tester) async {
      start('android');
      await open(tester);
      await phone(tester, 'reconnecting');
      expect(find.text('Connection lost, reconnecting…'), findsOneWidget);
      await phone(tester, 'off', message: 'The connection to the PC was lost.', again: true);
      expect(find.text('The connection to the PC was lost.'), findsOneWidget);
      await tester.tap(find.text('Reconnect to Desk'));
      expect(calls.last.method, 'reconnect');
      await phone(tester, 'off', message: 'The PC stopped sharing.');
      expect(find.text('Reconnect to Desk'), findsNothing);
      expect(find.text('Scan the code'), findsOneWidget);
    });

    scenario('the phone shows its delay, and that Bluetooth adds to it', (tester) async {
      start('android');
      await open(tester);
      await phone(tester, 'playing');
      expect(find.textContaining('Delay'), findsNothing, reason: 'not measured yet');
      await phone(tester, 'playing', delay: 83);
      expect(find.text('Delay on this phone: about 85 ms'), findsOneWidget);
      expect(find.textContaining('Bluetooth'), findsNothing);
      await phone(tester, 'playing', delay: 141, bluetooth: true);
      expect(find.text('Delay on this phone: about 140 ms'), findsOneWidget);
      expect(find.textContaining('Bluetooth adds its own delay'), findsOneWidget);

      // Nothing plays, so there is nothing to be late.
      await phone(tester, 'playing', delay: 83, quiet: true);
      expect(find.textContaining('Delay on'), findsNothing);
      await phone(tester, 'reconnecting', delay: 83);
      expect(find.textContaining('Delay on'), findsNothing);
    });

    scenario('the code counts anywhere in the picture, other codes only say so', (tester) async {
      start('android');
      _camera(messenger);
      await open(tester);
      await tester.tap(find.text('Scan the code'));
      await settle(tester);
      final scanner = tester.widget<MobileScanner>(find.byType(MobileScanner));
      expect(scanner.scanWindow, isNull, reason: 'a code that fills the picture was ignored by a window');
      BarcodeCapture seen(String text) =>
          BarcodeCapture(barcodes: [Barcode(format: BarcodeFormat.qrCode, rawValue: text)]);

      scanner.onDetect!(seen('https://example.com'));
      await tester.pump();
      expect(find.textContaining("isn't the Audio Bridge code"), findsOneWidget);
      scanner.onDetect!(seen('toomu1|192.168.1.20:5000|x|y'));
      await tester.pump();
      expect(find.text(AudioBridgeScanView.otherVersion), findsOneWidget);
      scanner.onDetect!(seen('$invite'));
      scanner.onDetect!(seen('$invite'));
      await settle(tester);
      expect(find.byType(MobileScanner), findsNothing);
      expect(called().where((m) => m == 'connect'), hasLength(1));
      expect(find.text('Audio Bridge'), findsOneWidget, reason: 'back in the sheet');
    });
  });

  // The smallest phone, the same turned, the Windows window at its smallest.
  for (final size in const [Size(320, 568), Size(568, 320), Size(360, 600)]) {
    scenario('everything fits at ${size.width.toInt()}×${size.height.toInt()}', (tester) async {
      start('windows');
      await open(tester, size: size);
      void fits(String what) => expect(tester.takeException(), isNull, reason: what);
      senders.last.emit(BridgeEvent.code, '');
      await tester.pump();
      fits('no network');
      senders.last.emit(BridgeEvent.code, '$invite');
      service.message.value = 'Some phone with a long name disconnected.';
      await tester.pump(const Duration(milliseconds: 100));
      fits('code');
      senders.last.emit(BridgeEvent.asking, 'A phone with a really long name that goes on');
      await tester.pump();
      fits('asking');
      senders.last.emit(BridgeEvent.sharing, 'A phone with a really long name that goes on');
      await settle(tester);
      fits('sharing');
      service.delay.value = 185;
      service.bluetooth.value = true;
      for (final phase in [BridgePhase.connecting, BridgePhase.playing, BridgePhase.reconnecting, BridgePhase.off]) {
        service.phase.value = phase;
        await tester.pump();
        fits(phase.name);
      }
    });
  }
}

class _Sender implements BridgeSenderHandle {
  _Sender(this.emit);

  final void Function(BridgeEvent, String) emit;
  final said = <String>[];

  @override
  void approve() => said.add('approve');
  @override
  void reject([int reason = BridgeWire.declined]) => said.add('reject $reason');
  @override
  Future<void> close() async => said.add('close');
}

void _camera(TestDefaultBinaryMessenger messenger) {
  const base = 'dev.steenbakker.mobile_scanner/scanner';
  const channels = [MethodChannel('$base/method'), MethodChannel('$base/event'), MethodChannel('$base/deviceOrientation')];
  messenger.setMockMethodCallHandler(channels.first, (call) async => switch (call.method) {
        'state' => 1,
        'start' => {
            'textureId': 1,
            'cameraDirection': CameraFacing.back.rawValue,
            'handlesCropAndRotation': true,
            'naturalDeviceOrientation': 'PORTRAIT_UP',
            'sensorOrientation': 90,
            'size': {'width': 480.0, 'height': 640.0},
          },
        _ => null,
      });
  for (final c in channels.skip(1)) {
    messenger.setMockMethodCallHandler(c, (_) async => null);
  }
  addTearDown(() {
    for (final c in channels) {
      messenger.setMockMethodCallHandler(c, null);
    }
  });
}
