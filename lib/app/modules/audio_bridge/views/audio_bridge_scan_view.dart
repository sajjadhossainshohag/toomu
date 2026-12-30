import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../core/theme/color_constants.dart';
import '../../../core/theme/design_metrics.dart';
import '../../../widgets/app_header.dart';
import '../../../widgets/gradient_pill.dart';
import '../audio_bridge_protocol.dart';

/// The camera, until it sees the PC's code; gives back the [AudioBridgeInvite].
class AudioBridgeScanView extends StatefulWidget {
  const AudioBridgeScanView({super.key});

  static const otherVersion = 'The PC has another version of Toomu. Update Toomu on both, then try again.';

  @override
  State<AudioBridgeScanView> createState() => _AudioBridgeScanViewState();
}

class _AudioBridgeScanViewState extends State<AudioBridgeScanView> {
  // MobileScanner starts and stops it with the page and the app.
  final _camera = MobileScannerController(formats: [BarcodeFormat.qrCode]);
  bool _found = false;
  String? _problem;

  @override
  void dispose() {
    unawaited(_camera.dispose());
    super.dispose();
  }

  void _detect(BarcodeCapture capture) {
    if (_found) return;
    for (final text in capture.barcodes.map((b) => b.rawValue).nonNulls) {
      final invite = AudioBridgeInvite.parse(text);
      if (invite != null) {
        _found = true;
        return Navigator.of(context).pop(invite);
      }
      final problem = AudioBridgeInvite.isOtherVersion(text)
          ? AudioBridgeScanView.otherVersion
          : "That isn't the Audio Bridge code. Scan the one Toomu shows on the PC.";
      if (problem != _problem) setState(() => _problem = problem);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final dark = context.isDark;
    final ink = ColorConstants.textOn(dark);
    return Scaffold(
      backgroundColor: ColorConstants.pageOn(dark),
      body: Column(children: <Widget>[
        AppHeader(title: 'Scan the code', onBack: () => Get.back<void>()),
        Expanded(
          child: SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                  DesignMetrics.gutter * scale, 8 * scale, DesignMetrics.gutter * scale, 16 * scale),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
                Text(
                  _problem ?? 'On the PC, open Music → Audio Bridge and point the camera at the code.',
                  style: TextStyle(
                    fontSize: 13.5 * scale,
                    height: 1.35,
                    color: _problem == null ? ink.withValues(alpha: 0.6) : ColorConstants.error,
                  ),
                ),
                SizedBox(height: 14 * scale),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(20 * scale),
                    // The code counts anywhere in the picture: a scan window would ask for all of it inside.
                    child: MobileScanner(
                      controller: _camera,
                      onDetect: _detect,
                      placeholderBuilder: (_) => ColoredBox(color: ColorConstants.groupOn(dark)),
                      errorBuilder: (_, error) => _noCamera(context, error),
                    ),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _noCamera(BuildContext context, MobileScannerException error) {
    final scale = context.scale;
    final ink = ColorConstants.textOn(context.isDark);
    final denied = error.errorCode == MobileScannerErrorCode.permissionDenied;
    return ColoredBox(
      color: ColorConstants.groupOn(context.isDark),
      child: Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(20 * scale),
          child: Column(children: <Widget>[
            Icon(Icons.no_photography_outlined, size: 32 * scale, color: ink.withValues(alpha: 0.6)),
            SizedBox(height: 12 * scale),
            Text(
              denied
                  ? 'Toomu needs the camera to scan the code.'
                  : "The camera didn't start. Go back and paste the code instead.",
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14 * scale, color: ink),
            ),
            if (denied) ...[
              SizedBox(height: 16 * scale),
              GradientPill(
                label: 'Open settings',
                compact: true,
                height: 44,
                onTap: () {
                  Get.back<void>();
                  unawaited(openAppSettings());
                },
              ),
            ],
          ]),
        ),
      ),
    );
  }
}
