import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../core/theme/brand_colors.dart';
import '../../../core/theme/color_constants.dart';
import '../../../core/theme/design_metrics.dart';
import '../../../core/utils/host_os.dart';
import '../../../core/utils/lan_http.dart';
import '../../../services/tv_link_service.dart';
import '../../../widgets/app_snackbar.dart';
import '../../../widgets/gradient_pill.dart';
import '../../../widgets/option_sheet.dart';
import '../tv_remote.dart';

/// Play on TV: the address (and QR code) for the TV's browser while waiting, then the remote.
class TvLinkSheet extends StatefulWidget {
  const TvLinkSheet({super.key});

  static Future<void> show() async {
    final service = TvLinkService.to;
    if (!service.active) unawaited(service.start());
    await Get.bottomSheet<void>(const TvLinkSheet(), isScrollControlled: true);
    service.dismiss();
  }

  @override
  State<TvLinkSheet> createState() => _TvLinkSheetState();
}

class _TvLinkSheetState extends State<TvLinkSheet> {
  final service = TvLinkService.to;
  Timer? _clock;
  double? _dragging; // seconds, while the seek bar is held

  @override
  void initState() {
    super.initState();
    // The TV's position moves on between its reports.
    _clock = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted && service.phase.value == TvLinkPhase.connected) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  Future<void> _stop() async {
    final played = service.phase.value == TvLinkPhase.connected;
    Get.back();
    await service.stop();
    if (played) showSnack('Play on TV', 'Playing on this ${HostOs.isWindows ? 'PC' : 'phone'} again');
  }

  @override
  Widget build(BuildContext context) {
    return AppSheet(
      title: 'Play on TV',
      child: Obx(() {
        service.tick.value; // redraw on every TV report
        final body = switch (service.phase.value) {
          TvLinkPhase.off || TvLinkPhase.starting => _starting(context),
          TvLinkPhase.failed => _failed(context),
          TvLinkPhase.waiting => _waiting(context),
          TvLinkPhase.connected => _remote(context, service.remote),
        };
        return SingleChildScrollView(child: body);
      }),
    );
  }

  Color _ink(BuildContext c) => ColorConstants.textOn(c.isDark);
  Color _muted(BuildContext c) => _ink(c).withValues(alpha: 0.65);

  Widget _note(BuildContext context, String text, {Color? color, IconData? icon}) {
    final scale = context.scale;
    final style = TextStyle(fontSize: 13.5 * scale, color: color ?? _muted(context), height: 1.35);
    if (icon == null) return Text(text, style: style);
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      Padding(
        padding: EdgeInsets.only(top: 1 * scale, right: 8 * scale),
        child: Icon(icon, size: 18 * scale, color: color ?? _muted(context)),
      ),
      Expanded(child: Text(text, style: style)),
    ]);
  }

  Widget _starting(BuildContext context) {
    final scale = context.scale;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 24 * scale),
      child: Column(children: <Widget>[
        SizedBox.square(dimension: 28 * scale, child: const CircularProgressIndicator(strokeWidth: 2.5)),
        SizedBox(height: 14 * scale),
        _note(context, service.detail.value ?? 'Getting ready…'),
      ]),
    );
  }

  Widget _failed(BuildContext context) {
    final scale = context.scale;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
      _note(context, service.error.value ?? "TV Link couldn't start.",
          icon: Icons.info_outline_rounded, color: _ink(context)),
      SizedBox(height: 18 * scale),
      GradientPill(label: 'Close', onTap: Get.back),
    ]);
  }

  Widget _waiting(BuildContext context) {
    final scale = context.scale;
    final accent = BrandColors.of(context).accent;
    final address = service.address;
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;

    if (address == null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
        _note(
          context,
          "This ${HostOs.isWindows ? 'PC' : 'phone'} isn't on a Wi-Fi network. Connect it to the TV's Wi-Fi (or "
          "turn on this phone's hotspot and connect the TV to it), then try again.",
          icon: Icons.wifi_off_rounded,
          color: _ink(context),
        ),
        SizedBox(height: 16 * scale),
        GradientPill(
          label: 'Try again',
          icon: Icons.refresh_rounded,
          onTap: () async => service.addresses.assignAll(await LanHttp.ownAddresses()),
        ),
        TextButton(onPressed: _stop, child: const Text('Cancel')),
      ]);
    }

    final qr = Container(
      padding: EdgeInsets.all(10 * scale),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14 * scale)),
      child: QrImageView(
        data: address,
        size: (landscape ? 132 : 150) * scale,
        padding: EdgeInsets.zero,
        backgroundColor: Colors.white,
        semanticsLabel: 'QR code for $address',
      ),
    );

    final words = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: <Widget>[
      Text("Open this on your TV's browser:",
          style: TextStyle(fontSize: 15 * scale, fontWeight: FontWeight.w600, color: _ink(context))),
      SizedBox(height: 6 * scale),
      // As big as fits: it is read from across the room and typed with a TV remote.
      FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: SelectableText(
          address,
          style: TextStyle(fontSize: 38 * scale, fontWeight: FontWeight.w800, color: accent, letterSpacing: 0),
        ),
      ),
      if (service.addresses.length > 1) ...[
        SizedBox(height: 4 * scale),
        _note(context, 'Or: ${service.addresses.skip(1).map((a) => 'http://$a:${service.port.value}').join(', ')}'),
      ],
      SizedBox(height: 10 * scale),
      _note(context, 'TV and ${HostOs.isWindows ? 'PC' : 'phone'} on the same Wi-Fi. A laptop or phone can scan the '
          'code instead. The video starts on the TV and this ${HostOs.isWindows ? 'PC' : 'phone'} becomes the remote.',
          icon: Icons.wifi_rounded),
      if (HostOs.isWindows) ...[
        SizedBox(height: 6 * scale),
        _note(context, 'If Windows asks, allow Toomu on private networks.', icon: Icons.shield_outlined),
      ],
    ]);

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
      if (landscape)
        Row(crossAxisAlignment: CrossAxisAlignment.center, children: <Widget>[
          qr,
          SizedBox(width: 18 * scale),
          Expanded(child: words),
        ])
      else ...[
        words,
        SizedBox(height: 14 * scale),
        Center(child: qr),
      ],
      ..._mediaNotes(context),
      SizedBox(height: 14 * scale),
      Row(children: <Widget>[
        SizedBox.square(dimension: 14 * scale, child: const CircularProgressIndicator(strokeWidth: 2)),
        SizedBox(width: 10 * scale),
        Expanded(child: _note(context, 'Waiting for the TV…')),
        TextButton(onPressed: _stop, child: const Text('Stop')),
      ]),
    ]);
  }

  List<Widget> _mediaNotes(BuildContext context) {
    final scale = context.scale;
    return [
      // A video picked later that can't go to the TV (private folder, YouTube without a version for it): the
      // TV keeps the one before.
      if (service.error.value != null) ...[
        SizedBox(height: 12 * scale),
        _note(context, service.error.value!, icon: Icons.info_outline_rounded, color: Colors.red.shade400),
      ],
      if (service.note.value != null) ...[
        SizedBox(height: 12 * scale),
        _note(context, 'Your TV may not play this: ${service.note.value}',
            icon: Icons.warning_amber_rounded, color: Colors.orange.shade700),
      ],
      if (service.detail.value != null) ...[
        SizedBox(height: 10 * scale),
        _note(context, service.detail.value!, icon: Icons.smart_display_outlined),
      ],
    ];
  }

  Widget _remote(BuildContext context, TvRemote? remote) {
    if (remote == null) return const SizedBox.shrink();
    final scale = context.scale;
    final ink = _ink(context);
    final muted = _muted(context);
    final accent = BrandColors.of(context).accent;
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;
    final status = remote.status;
    final duration = remote.duration;
    final position = remote.position;
    final total = duration.inMilliseconds / 1000;
    final at = _dragging ?? (total > 0 ? (position.inMilliseconds / 1000).clamp(0, total).toDouble() : 0.0);

    final String state;
    Color stateColor = muted;
    if (status?.error != null) {
      state = status!.error!;
      stateColor = Colors.red.shade400;
    } else if (status?.needsPress ?? false) {
      state = 'Press OK on the TV remote (or click the page) to start';
      stateColor = Colors.orange.shade700;
    } else if (status == null || status.buffering) {
      state = 'Loading on the TV…';
    } else if (status.ended) {
      state = 'Ended on the TV';
    } else {
      state = remote.playing ? 'Playing on the TV' : 'Paused on the TV';
    }

    Widget round(IconData icon, String tip, VoidCallback onTap, {double size = 48, bool on = false}) => IconButton(
          onPressed: onTap,
          tooltip: tip,
          iconSize: size * 0.52 * scale,
          constraints: BoxConstraints.tightFor(width: size * scale, height: size * scale),
          style: IconButton.styleFrom(backgroundColor: ink.withValues(alpha: 0.07)),
          icon: Icon(icon, color: on ? accent : ink),
        );

    final playButton = GestureDetector(
      onTap: remote.togglePlay,
      child: Semantics(
        button: true,
        label: remote.playing ? 'Pause' : 'Play',
        child: Container(
          width: 68 * scale,
          height: 68 * scale,
          decoration: BoxDecoration(shape: BoxShape.circle, gradient: BrandColors.of(context).pillGradient),
          child: Icon(remote.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 38 * scale),
        ),
      ),
    );

    final info = Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: <Widget>[
      Row(children: <Widget>[
        Icon(Icons.tv_rounded, size: 20 * scale, color: accent),
        SizedBox(width: 8 * scale),
        Expanded(
          child: Text(remote.server.media?.title ?? '',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 15 * scale, fontWeight: FontWeight.w700, color: ink)),
        ),
      ]),
      SizedBox(height: 4 * scale),
      Text(state, style: TextStyle(fontSize: 13 * scale, color: stateColor)),
      ..._mediaNotes(context),
      SizedBox(height: 6 * scale),
      Slider(
        value: total > 0 ? at.clamp(0, total).toDouble() : 0,
        max: total > 0 ? total : 1,
        onChanged: total > 0 ? (v) => setState(() => _dragging = v) : null,
        onChangeEnd: (v) {
          remote.seek(Duration(milliseconds: (v * 1000).round()));
          setState(() => _dragging = null);
        },
      ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: 22 * scale),
        child: Row(children: <Widget>[
          Text(_fmt(Duration(milliseconds: (at * 1000).round())), style: TextStyle(fontSize: 12.5 * scale, color: muted)),
          Expanded(
            child: Text(remote.chapter?.title ?? '',
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5 * scale, color: ink)),
          ),
          Text(_fmt(duration), style: TextStyle(fontSize: 12.5 * scale, color: muted)),
        ]),
      ),
    ]);

    final buttons = Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
      FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(mainAxisSize: MainAxisSize.min, children: <Widget>[
          if (remote.hasChapters) round(Icons.skip_previous_rounded, 'Previous chapter', remote.previousChapter),
          SizedBox(width: 10 * scale),
          round(Icons.replay_10_rounded, 'Back 10 seconds', () => remote.skip(-TvRemote.skipStep), size: 52),
          SizedBox(width: 14 * scale),
          playButton,
          SizedBox(width: 14 * scale),
          round(Icons.forward_10_rounded, 'Forward 10 seconds', () => remote.skip(TvRemote.skipStep), size: 52),
          SizedBox(width: 10 * scale),
          if (remote.hasChapters) round(Icons.skip_next_rounded, 'Next chapter', remote.nextChapter),
        ]),
      ),
      SizedBox(height: 14 * scale),
      FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(mainAxisSize: MainAxisSize.min, children: <Widget>[
          if (remote.hasSubtitles) ...[
            round(remote.subtitlesOn ? Icons.subtitles_rounded : Icons.subtitles_off_rounded,
                remote.subtitlesOn ? 'Subtitles off' : 'Subtitles on', remote.toggleSubtitles,
                size: 44, on: remote.subtitlesOn),
            SizedBox(width: 18 * scale),
          ],
          round(remote.muted ? Icons.volume_off_rounded : Icons.volume_mute_rounded,
              remote.muted ? 'Sound on' : 'Sound off', remote.toggleMute, size: 44, on: remote.muted),
          SizedBox(width: 6 * scale),
          round(Icons.volume_down_rounded, 'Volume down', remote.volumeDown, size: 44),
          SizedBox(
            width: 52 * scale,
            child: Text('${(remote.volume * 100).round()}%',
                textAlign: TextAlign.center, style: TextStyle(fontSize: 13 * scale, color: muted)),
          ),
          round(Icons.volume_up_rounded, 'Volume up', remote.volumeUp, size: 44),
        ]),
      ),
    ]);

    final stop = GradientPill(label: 'Stop playing on TV', icon: HostOs.isWindows ? Icons.laptop_rounded : Icons.phone_android_rounded, onTap: _stop);

    if (landscape) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
        Row(crossAxisAlignment: CrossAxisAlignment.center, children: <Widget>[
          Expanded(flex: 5, child: info),
          SizedBox(width: 12 * scale),
          Expanded(flex: 4, child: buttons),
        ]),
        SizedBox(height: 12 * scale),
        stop,
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
      info,
      SizedBox(height: 10 * scale),
      buttons,
      SizedBox(height: 18 * scale),
      stop,
    ]);
  }

  static String _fmt(Duration d) {
    final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
  }
}
