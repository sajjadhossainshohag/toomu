import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../core/theme/design_metrics.dart';
import '../../../widgets/app_header.dart';
import '../audio_bridge_protocol.dart';

class AudioBridgeScanView extends StatefulWidget {
  const AudioBridgeScanView({super.key});

  @override
  State<AudioBridgeScanView> createState() => _AudioBridgeScanViewState();
}

class _AudioBridgeScanViewState extends State<AudioBridgeScanView>
    with WidgetsBindingObserver {
  final _camera = MobileScannerController(formats: [BarcodeFormat.qrCode]);
  bool _finished = false;
  bool _differentCode = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_camera.value.hasCameraPermission || _finished) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(_camera.start());
    } else {
      unawaited(_stopCamera());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_camera.dispose());
    super.dispose();
  }

  Future<void> _stopCamera() async {
    try {
      await _camera.stop();
    } on PlatformException {
      // Disposal will release the platform camera session when this page closes.
    }
  }

  Future<void> _detect(BarcodeCapture capture) async {
    if (_finished || ModalRoute.of(context)?.isCurrent != true) return;
    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;
      if (barcode.format != BarcodeFormat.qrCode || value == null) continue;
      final invite = AudioBridgeInvite.parse(value);
      if (invite == null) {
        if (!_differentCode) setState(() => _differentCode = true);
        continue;
      }
      _finished = true;
      await _stopCamera();
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(invite);
      }
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scale = context.scale;
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppHeader(
            title: 'Scan QR Code',
            onBack: () => Navigator.of(context).pop(),
          ),
          Expanded(
            child: SafeArea(
              top: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: ListView(
                    padding: EdgeInsets.all(20 * scale),
                    children: [
                      Text(
                        _differentCode
                            ? 'Scan the Toomu Audio Bridge code shown on your PC.'
                            : 'Point your camera at the QR code in Audio Bridge on your PC.',
                        style: _differentCode
                            ? theme.textTheme.bodyLarge?.copyWith(
                                color: theme.colorScheme.error,
                              )
                            : theme.textTheme.bodyLarge,
                      ),
                      SizedBox(height: 16 * scale),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(24 * scale),
                        child: AspectRatio(
                          aspectRatio: 1,
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final size = constraints.biggest;
                              final side = size.shortestSide * 0.72;
                              final window = Rect.fromCenter(
                                center: size.center(Offset.zero),
                                width: side,
                                height: side,
                              );
                              return MobileScanner(
                                controller: _camera,
                                scanWindow: window,
                                tapToFocus: true,
                                onDetect: _detect,
                                overlayBuilder: (context, _) => Stack(
                                  children: [
                                    Positioned.fromRect(
                                      rect: window,
                                      child: IgnorePointer(
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            border: Border.all(
                                              color: Colors.white,
                                              width: 2,
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              18 * scale,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                errorBuilder: (context, error) {
                                  final denied =
                                      error.errorCode ==
                                      MobileScannerErrorCode.permissionDenied;
                                  return ColoredBox(
                                    color: theme.colorScheme.surfaceContainer,
                                    child: Center(
                                      child: SingleChildScrollView(
                                        padding: EdgeInsets.all(20 * scale),
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const Icon(
                                              Icons.no_photography_outlined,
                                              size: 32,
                                            ),
                                            const SizedBox(height: 12),
                                            Text(
                                              denied
                                                  ? 'Allow camera access to scan the QR code.'
                                                  : 'The camera is unavailable. You can paste a pairing code instead.',
                                              textAlign: TextAlign.center,
                                            ),
                                            if (denied)
                                              TextButton(
                                                onPressed: () async {
                                                  Navigator.of(context).pop();
                                                  await openAppSettings();
                                                },
                                                child: const Text(
                                                  'Open App Settings',
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
