import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../core/theme/brand_colors.dart';
import '../../../core/theme/color_constants.dart';
import '../../../core/theme/design_metrics.dart';
import '../../../core/utils/host_os.dart';
import '../../../services/audio_bridge_service.dart';
import '../../../widgets/app_dialog.dart';
import '../../../widgets/app_snackbar.dart';
import '../../../widgets/gradient_pill.dart';
import '../../../widgets/option_sheet.dart';
import '../../../widgets/outline_pill.dart';
import '../audio_bridge_protocol.dart';
import 'audio_bridge_scan_view.dart';

/// Audio Bridge: the PC shows a code and asks about the phone that scanned it; the phone scans, then plays the
/// PC's sound. Closing the sheet leaves the sound on.
class AudioBridgeSheet extends StatelessWidget {
  const AudioBridgeSheet({super.key});

  static bool _open = false;

  static Future<void> show() async {
    if (_open) return;
    final service = AudioBridgeService.to;
    if (HostOs.isWindows) {
      service.onAsking = show;
      unawaited(service.share()); // the code is what the sheet is opened for
    }
    _open = true;
    try {
      await Get.bottomSheet<void>(const AudioBridgeSheet(), isScrollControlled: true);
    } finally {
      _open = false;
    }
    service.dismiss();
  }

  AudioBridgeService get service => AudioBridgeService.to;

  @override
  Widget build(BuildContext context) {
    return AppSheet(
      title: 'Audio Bridge',
      trailing: Icon(Icons.graphic_eq_rounded, color: BrandColors.of(context).primary),
      child: SingleChildScrollView(
        child: Obx(() => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: switch (service.phase.value) {
                BridgePhase.off => HostOs.isWindows ? _pcOff(context) : _phoneOff(context),
                BridgePhase.starting => _busy(context, 'Getting the code ready…'),
                BridgePhase.code => _code(context),
                BridgePhase.asking => _asking(context),
                BridgePhase.sharing => _sharing(context),
                BridgePhase.connecting => _connecting(context, 'Connecting to the PC…'),
                BridgePhase.waiting => _connecting(context, 'Press Allow on the PC'),
                BridgePhase.playing || BridgePhase.reconnecting => _playing(context),
              },
            )),
      ),
    );
  }

  // ------------------------------------------------------------------ pieces

  Widget _gap(BuildContext context, double height) => SizedBox(height: height * context.scale);

  Widget _note(BuildContext context, String text, {IconData? icon, bool problem = false}) {
    final scale = context.scale;
    final color = problem ? ColorConstants.error : ColorConstants.textOn(context.isDark).withValues(alpha: 0.6);
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      if (icon != null)
        Padding(
          padding: EdgeInsets.only(top: 1 * scale, right: 8 * scale),
          child: Icon(icon, size: 18 * scale, color: color),
        ),
      Expanded(child: Text(text, style: TextStyle(fontSize: 13.5 * scale, color: color, height: 1.35))),
    ]);
  }

  List<Widget> _problem(BuildContext context) => [
        if (service.message.value case final text?) ...[
          _note(context, text, icon: Icons.info_outline_rounded, problem: true),
          _gap(context, 14),
        ],
      ];

  List<Widget> _busy(BuildContext context, String text) => [
        _gap(context, 18),
        Center(
          child: SizedBox.square(
            dimension: 28 * context.scale,
            child: const CircularProgressIndicator(strokeWidth: 2.5),
          ),
        ),
        _gap(context, 14),
        Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 15 * context.scale,
            fontWeight: FontWeight.w600,
            color: ColorConstants.textOn(context.isDark),
          ),
        ),
        _gap(context, 18),
      ];

  /// The other device, and what happens with it.
  Widget _card(BuildContext context, {required IconData icon, required String title, required String line, Widget? child}) {
    final scale = context.scale;
    final dark = context.isDark;
    final ink = ColorConstants.textOn(dark);
    return Container(
      padding: EdgeInsets.all(14 * scale),
      decoration: BoxDecoration(color: ColorConstants.groupOn(dark), borderRadius: BorderRadius.circular(20 * scale)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
        Row(children: <Widget>[
          Container(
            width: 44 * scale,
            height: 44 * scale,
            decoration: BoxDecoration(
              gradient: BrandColors.of(context).pillGradient,
              borderRadius: BorderRadius.circular(12 * scale),
            ),
            child: Icon(icon, color: ColorConstants.white, size: 24 * scale),
          ),
          SizedBox(width: 12 * scale),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
              Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 15.5 * scale, fontWeight: FontWeight.w700, color: ink)),
              SizedBox(height: 2 * scale),
              Text(line, style: TextStyle(fontSize: 12.5 * scale, color: ink.withValues(alpha: 0.6))),
            ]),
          ),
        ]),
        ?child,
      ]),
    );
  }

  // ------------------------------------------------------------------ the PC

  List<Widget> _pcOff(BuildContext context) => [
        ..._problem(context),
        GradientPill(label: 'Share again', icon: Icons.refresh_rounded, onTap: service.share),
      ];

  List<Widget> _code(BuildContext context) {
    final scale = context.scale;
    final code = service.code.value;
    if (code.isEmpty) {
      return [
        _note(context, "This PC isn't on a network. Connect it to the same Wi-Fi as your phone, or to your phone's hotspot.",
            icon: Icons.wifi_off_rounded),
        ..._busy(context, 'Waiting for a network…'),
      ];
    }
    return [
      ..._problem(context),
      Text(
        'Scan this with your phone',
        style: TextStyle(
          fontSize: 15 * scale,
          fontWeight: FontWeight.w700,
          color: ColorConstants.textOn(context.isDark),
        ),
      ),
      _gap(context, 4),
      _note(context, "In Toomu on your phone: Music → Audio Bridge → Scan. This PC's sound then plays on the phone."),
      _gap(context, 14),
      Center(
        child: Container(
          padding: EdgeInsets.all(12 * scale),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14 * scale)),
          child: QrImageView(
            data: code,
            size: 196 * scale,
            padding: EdgeInsets.zero,
            backgroundColor: Colors.white,
            semanticsLabel: 'Audio Bridge QR code',
          ),
        ),
      ),
      _gap(context, 14),
      _note(context, 'The phone and this PC need the same Wi-Fi.', icon: Icons.wifi_rounded),
      _gap(context, 6),
      _note(context, 'If Windows asks, allow Toomu on the network.', icon: Icons.shield_outlined),
      _gap(context, 8),
      _source(context),
      Row(children: <Widget>[
        SizedBox.square(dimension: 14 * scale, child: const CircularProgressIndicator(strokeWidth: 2)),
        SizedBox(width: 10 * scale),
        Expanded(child: _note(context, 'Waiting for the phone…')),
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: code));
            showSnack('Audio Bridge', 'Code copied. Paste it in Audio Bridge on your phone.');
          },
          child: const Text('Copy code'),
        ),
      ]),
    ];
  }

  List<Widget> _asking(BuildContext context) => [
        _card(
          context,
          icon: Icons.phone_android_rounded,
          title: service.other.value,
          line: "wants to play this PC's sound",
        ),
        _gap(context, 16),
        GradientPill(
          label: 'Allow',
          icon: Icons.check_rounded,
          busy: service.allowing.value,
          onTap: service.allow,
        ),
        _gap(context, 10),
        OutlinePill(label: 'Decline', onTap: service.allowing.value ? null : service.decline),
      ];

  List<Widget> _sharing(BuildContext context) {
    final scale = context.scale;
    return [
      ..._problem(context),
      _card(
        context,
        icon: Icons.graphic_eq_rounded,
        title: service.other.value,
        line: service.quiet.value ? 'Connected. Nothing is playing on this PC.' : "Playing this PC's sound",
        child: Padding(
          padding: EdgeInsets.only(top: 14 * scale),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3 * scale),
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: service.level.value),
              duration: const Duration(milliseconds: 250),
              builder: (_, value, _) => LinearProgressIndicator(
                value: value,
                minHeight: 6 * scale,
                semanticsLabel: 'Sound level',
              ),
            ),
          ),
        ),
      ),
      _gap(context, 8),
      _source(context),
      _note(context, "You can close this; the sound goes on. Mute this PC if you want it on the phone only."),
      _gap(context, 16),
      OutlinePill(
        label: 'Stop sharing',
        icon: Icons.close_rounded,
        tone: ColorConstants.error,
        onTap: () {
          Get.back<void>();
          unawaited(service.stop());
        },
      ),
    ];
  }

  Widget _source(BuildContext context) {
    final scale = context.scale;
    final ink = ColorConstants.textOn(context.isDark);
    // Nothing to pick from with one output.
    if (service.outputs.length < 2) return const SizedBox.shrink();
    return InkWell(
      onTap: _pickOutput,
      borderRadius: BorderRadius.circular(12 * scale),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: 12 * scale),
        child: Row(children: <Widget>[
          Icon(Icons.speaker_rounded, size: 20 * scale, color: ink.withValues(alpha: 0.6)),
          SizedBox(width: 10 * scale),
          Text('Sound of', style: TextStyle(fontSize: 14 * scale, color: ink)),
          SizedBox(width: 12 * scale),
          Expanded(
            child: Text(
              service.outputs[service.output.value] ?? 'Windows default',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
              style: TextStyle(fontSize: 13.5 * scale, color: ink.withValues(alpha: 0.6)),
            ),
          ),
          Icon(Icons.chevron_right_rounded, size: 20 * scale, color: ink.withValues(alpha: 0.6)),
        ]),
      ),
    );
  }

  Future<void> _pickOutput() async {
    final picked = await showOptionSheet<String>(
      title: 'Share the sound of',
      selected: service.output.value,
      options: [
        const SheetOption(value: '', label: 'Windows default', subtitle: 'Follows the output Windows plays on'),
        for (final MapEntry(:key, :value) in service.outputs.entries) SheetOption(value: key, label: value),
      ],
    );
    if (picked != null) await service.pickOutput(picked);
  }

  // --------------------------------------------------------------- the phone

  List<Widget> _phoneOff(BuildContext context) => [
        ..._problem(context),
        _note(context, "Hear your PC on this phone: its videos, music and games, in your earphones. Open Toomu on the "
            'PC, go to Music → Audio Bridge, and scan the code it shows.'),
        _gap(context, 16),
        if (service.canReconnect.value) ...[
          GradientPill(
            label: 'Reconnect to ${service.other.value}',
            icon: Icons.refresh_rounded,
            onTap: service.reconnect,
          ),
          _gap(context, 10),
          OutlinePill(label: 'Scan a new code', icon: Icons.qr_code_scanner_rounded, onTap: _scan),
        ] else
          GradientPill(label: 'Scan the code', icon: Icons.qr_code_scanner_rounded, onTap: _scan),
        _gap(context, 4),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(onPressed: _paste, child: const Text('Paste the code instead')),
        ),
      ];

  Future<void> _scan() async {
    final invite = await Get.to<AudioBridgeInvite>(() => const AudioBridgeScanView());
    if (invite != null) await service.connect(invite);
  }

  Future<void> _paste() async {
    final copied = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    final text = TextEditingController(text: AudioBridgeInvite.parse(copied) == null ? '' : copied.trim());
    final code = await showAppDialog<String>(
      title: "The PC's code",
      child: TextField(
        controller: text,
        autocorrect: false,
        enableSuggestions: false,
        decoration: const InputDecoration(hintText: 'toomu2|192.168…'),
        onSubmitted: (v) => Get.back(result: v),
      ),
      actions: (_) => <Widget>[
        Expanded(child: GradientPill(label: 'Connect', height: 40, onTap: () => Get.back(result: text.text))),
      ],
    );
    if (code == null || code.trim().isEmpty) return;
    final invite = AudioBridgeInvite.parse(code);
    if (invite != null) return service.connect(invite);
    service.message.value = AudioBridgeInvite.isOtherVersion(code)
        ? AudioBridgeScanView.otherVersion
        : "That isn't an Audio Bridge code. Use Copy code on the PC.";
  }

  List<Widget> _connecting(BuildContext context, String text) => [
        ..._busy(context, text),
        OutlinePill(label: 'Cancel', onTap: () => unawaited(service.stop())),
      ];

  List<Widget> _playing(BuildContext context) {
    final scale = context.scale;
    final ink = ColorConstants.textOn(context.isDark);
    final lost = service.phase.value == BridgePhase.reconnecting;
    final sounding = !lost && !service.quiet.value;
    return [
      _card(
        context,
        icon: lost ? Icons.wifi_off_rounded : Icons.headphones_rounded,
        title: service.other.value,
        line: lost
            ? 'Connection lost, reconnecting…'
            : service.quiet.value
                ? 'Connected. Nothing is playing on the PC.'
                : "Playing the PC's sound",
        child: Padding(
          padding: EdgeInsets.only(top: 8 * scale),
          child: Row(children: <Widget>[
            Icon(Icons.volume_up_rounded, size: 20 * scale, color: ink.withValues(alpha: 0.6)),
            Expanded(
              child: Slider(
                value: service.volume.value,
                onChanged: service.setVolume,
                semanticFormatterCallback: (v) => 'Volume ${(v * 100).round()} percent',
              ),
            ),
          ]),
        ),
      ),
      _gap(context, 12),
      if (service.delay.value case final ms? when sounding) ...[
        _note(context, 'Delay on this phone: about ${(ms / 5).round() * 5} ms', icon: Icons.timer_outlined),
        _gap(context, 6),
      ],
      if (service.bluetooth.value && sounding) ...[
        _note(
          context,
          "Bluetooth adds its own delay. For videos and games, use the phone's speaker or wired earphones.",
          icon: Icons.bluetooth_rounded,
        ),
        _gap(context, 6),
      ],
      _note(context, 'You can close this or turn the screen off; the sound goes on.'),
      _gap(context, 16),
      OutlinePill(
        label: 'Disconnect',
        icon: Icons.close_rounded,
        tone: ColorConstants.error,
        onTap: () {
          Get.back<void>();
          unawaited(service.stop());
        },
      ),
    ];
  }
}
