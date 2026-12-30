import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../core/theme/color_constants.dart';
import '../../../core/theme/design_metrics.dart';
import '../../../core/utils/host_os.dart';
import '../../../core/utils/lan_http.dart';
import '../../../widgets/app_header.dart';
import '../audio_bridge_protocol.dart';
import '../audio_bridge_sender.dart';
import 'audio_bridge_capture_view.dart';
import 'audio_bridge_scan_view.dart';

const _channel = MethodChannel('toomu/audio_bridge');

class AudioBridgeView extends StatelessWidget {
  const AudioBridgeView({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          AppHeader(title: 'Audio Bridge', onBack: () => Get.back<void>()),
          Expanded(
            child: SafeArea(
              top: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: HostOs.isWindows
                      ? const _SenderView()
                      : const _ReceiverView(),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SenderView extends StatefulWidget {
  const _SenderView();

  @override
  State<_SenderView> createState() => _SenderViewState();
}

class _SenderViewState extends State<_SenderView> {
  late Future<List<String>> _addresses = LanHttp.ownAddresses();
  late final Future<Map<String, String>> _outputs = _listOutputs();
  String? _address;
  String _output = '';
  String? _invite;
  String? _pair;
  String? _device;
  String? _error;
  ReceivePort? _updates;
  SendPort? _commands;
  Isolate? _worker;
  Timer? _capturePoll;
  bool _capturing = false;
  bool _approving = false;

  Future<Map<String, String>> _listOutputs() async {
    try {
      final outputs = await _channel.invokeListMethod<Map<Object?, Object?>>(
        'listEndpoints',
      );
      return {
        for (final output in outputs ?? [])
          output['id'] as String: output['name'] as String,
      };
    } on PlatformException {
      return {};
    }
  }

  Future<void> _start(String address) async {
    final updates = ReceivePort();
    setState(() {
      _updates = updates;
      _error = null;
    });
    updates.listen((message) {
      if (message is SendPort) {
        _commands = message;
      } else if (message is (String, String)) {
        final (state, value) = message;
        if (state == 'closed') {
          _stop();
          return;
        }
        if (state == 'ready' && _capturing) _stopCapture();
        setState(() {
          _invite = state == 'ready' ? value : null;
          _pair = state == 'pair' ? value : null;
          _device = state == 'streaming' ? value : null;
          if (state == 'error') _error = value;
        });
      }
    });
    try {
      final worker = await Isolate.spawn(runAudioBridgeSender, (
        address,
        updates.sendPort,
      ));
      if (_updates == updates) {
        _worker = worker;
      } else {
        worker.kill();
      }
    } on IsolateSpawnException {
      if (mounted && _updates == updates) {
        _stop();
        setState(() => _error = 'Could not start Audio Bridge.');
      }
    }
  }

  Future<void> _approve() async {
    setState(() => _approving = true);
    _capturing = true;
    try {
      await _channel.invokeMethod<void>('startCapture', _output);
      final status = await _channel.invokeMapMethod<String, Object?>(
        'captureStatus',
      );
      if (!mounted || !_capturing) return;
      if (status?['running'] != true) {
        throw PlatformException(
          code: 'capture',
          message: status?['error'] as String?,
        );
      }
      _commands?.send('approve');
      _capturePoll = Timer.periodic(const Duration(milliseconds: 500), (
        _,
      ) async {
        final status = await _channel.invokeMapMethod<String, Object?>(
          'captureStatus',
        );
        if (!mounted || !_capturing || status?['running'] == true) return;
        _stop();
        setState(
          () => _error =
              status?['error'] as String? ?? 'Windows stopped providing audio.',
        );
      });
    } on PlatformException catch (error) {
      _stopCapture();
      _commands?.send('reject');
      if (mounted) {
        setState(
          () => _error =
              error.message ?? 'Could not start Windows audio capture.',
        );
      }
    } finally {
      if (mounted) setState(() => _approving = false);
    }
  }

  void _stopCapture() {
    _capturePoll?.cancel();
    if (!_capturing) return;
    _capturing = false;
    unawaited(_channel.invokeMethod<void>('stopCapture'));
  }

  void _stop({bool repaint = true}) {
    _stopCapture();
    _commands?.send('close');
    final worker = _worker;
    if (worker != null) Timer(const Duration(seconds: 1), worker.kill);
    _updates?.close();
    _commands = null;
    _worker = null;
    _updates = null;
    _invite = null;
    _pair = null;
    _device = null;
    if (repaint && mounted) setState(() {});
  }

  @override
  void dispose() {
    _stop(repaint: false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sharing = _updates != null;
    final invite = _invite;
    final scale = context.scale;
    final theme = Theme.of(context);
    return FutureBuilder<List<String>>(
      future: _addresses,
      builder: (context, snapshot) {
        final addresses = snapshot.data ?? const <String>[];
        final address = addresses.contains(_address)
            ? _address
            : addresses.firstOrNull;
        return ListView(
          padding: _pagePadding(context),
          children: [
            if (!sharing) ...[
              const _BridgeHeading(
                icon: Icons.spatial_audio_rounded,
                title: 'Share PC audio',
                detail: 'Listen to this PC on a phone connected to the same network.',
              ),
              SizedBox(height: 20 * scale),
              _BridgePanel(
                children: [
                  InputDecorator(
                    decoration: _field('Network address', Icons.wifi_rounded)
                        .copyWith(
                          suffixIcon: IconButton(
                            tooltip: 'Refresh local addresses',
                            onPressed: () => setState(
                              () => _addresses = LanHttp.ownAddresses(),
                            ),
                            icon: const Icon(Icons.refresh_rounded),
                          ),
                        ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        isDense: true,
                        isExpanded: true,
                        value: address,
                        hint: Text(
                          snapshot.hasData
                              ? 'No local address'
                              : 'Finding network…',
                        ),
                        onChanged: addresses.isEmpty
                            ? null
                            : (value) => setState(() => _address = value),
                        items: [
                          for (final ip in addresses)
                            DropdownMenuItem(value: ip, child: Text(ip)),
                        ],
                      ),
                    ),
                  ),
                  if (snapshot.hasData && address == null) ...[
                    SizedBox(height: 8 * scale),
                    Text(
                      'Connect to Wi-Fi, Ethernet or USB tethering, then refresh.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  SizedBox(height: 16 * scale),
                  FutureBuilder<Map<String, String>>(
                    future: _outputs,
                    builder: (context, snapshot) {
                      final outputs = snapshot.data ?? const <String, String>{};
                      return InputDecorator(
                        decoration: _field(
                          'Sound source',
                          Icons.speaker_rounded,
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            isDense: true,
                            isExpanded: true,
                            value: _output,
                            onChanged: (value) =>
                                setState(() => _output = value ?? ''),
                            items: [
                              const DropdownMenuItem(
                                value: '',
                                child: Text(
                                    'Windows default',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              for (final entry in outputs.entries)
                                DropdownMenuItem(
                                  value: entry.key,
                                  child: Text(
                                    entry.value,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
              SizedBox(height: 16 * scale),
              FilledButton.icon(
                style: _primaryButton,
                onPressed: address == null ? null : () => _start(address),
                icon: const Icon(Icons.qr_code_rounded),
                label: const Text('Start Sharing Audio'),
              ),
              if (kDebugMode)
                TextButton(
                  onPressed: () =>
                      Get.to<void>(() => const AudioBridgeCaptureView()),
                  child: const Text('Test Audio Capture'),
                ),
            ] else ...[
              if (_pair case final device?)
                _BridgePanel(
                  children: [
                    const _BridgeHeading(
                      icon: Icons.phone_android_rounded,
                      title: 'Allow this phone to listen?',
                      detail: 'Audio starts after you approve the request.',
                    ),
                    SizedBox(height: 16 * scale),
                    InputDecorator(
                      decoration: _field('Phone address', Icons.wifi_rounded),
                      child: Text(device, style: theme.textTheme.titleSmall),
                    ),
                    SizedBox(height: 16 * scale),
                    FilledButton.icon(
                      style: _primaryButton,
                      onPressed: _approving ? null : _approve,
                      icon: const Icon(Icons.check_rounded),
                      label: Text(
                        _approving ? 'Starting audio…' : 'Allow Audio',
                      ),
                    ),
                    TextButton(
                      onPressed: _approving
                          ? null
                          : () => _commands?.send('reject'),
                      child: const Text('Decline'),
                    ),
                  ],
                )
              else if (_device case final device?)
                _BridgePanel(
                  children: [
                    _BridgeHeading(
                      icon: Icons.graphic_eq_rounded,
                      title: 'Sharing audio',
                      detail: 'Connected to $device',
                    ),
                  ],
                )
              else if (invite != null)
                _BridgePanel(
                  children: [
                    const _BridgeHeading(
                      icon: Icons.qr_code_rounded,
                      title: 'Pair your phone',
                      detail: 'On Android, open Music → Audio Bridge and tap Scan QR Code.',
                    ),
                    SizedBox(height: 16 * scale),
                    Center(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(14 * scale),
                        child: QrImageView(
                          data: invite,
                          size: 208 * scale,
                          padding: EdgeInsets.all(14 * scale),
                          backgroundColor: Colors.white,
                          semanticsLabel: 'Audio Bridge pairing QR code',
                        ),
                      ),
                    ),
                    SizedBox(height: 12 * scale),
                    TextButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: invite));
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Pairing code copied')),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded),
                      label: const Text('Copy Pairing Code'),
                    ),
                  ],
                )
              else if (_error == null)
                const _BridgePanel(
                  children: [
                    _BridgeHeading(
                      icon: Icons.wifi_rounded,
                      title: 'Starting sharing…',
                    ),
                    SizedBox(height: 16),
                    LinearProgressIndicator(),
                  ],
                ),
              SizedBox(height: 16 * scale),
              OutlinedButton.icon(
                onPressed: _stop,
                icon: const Icon(Icons.stop_circle_outlined),
                label: const Text('Stop Sharing'),
              ),
            ],
            if (_error case final error?) ...[
              SizedBox(height: 12 * scale),
              Text(error, style: TextStyle(color: theme.colorScheme.error)),
            ],
          ],
        );
      },
    );
  }
}

class _ReceiverView extends StatefulWidget {
  const _ReceiverView();

  @override
  State<_ReceiverView> createState() => _ReceiverViewState();
}

class _ReceiverViewState extends State<_ReceiverView> {
  final _code = TextEditingController();
  Timer? _poll;
  int _generation = 0;
  bool _active = false;
  bool _manual = false;
  String? _status;
  double _volume = 1;

  Future<void> _scan() async {
    final invite = await Navigator.of(context).push<AudioBridgeInvite>(
      MaterialPageRoute(builder: (_) => const AudioBridgeScanView()),
    );
    if (mounted && invite != null) await _connect(invite);
  }

  Future<void> _connect([AudioBridgeInvite? scanned]) async {
    if (_active) return;
    final invite = scanned ?? AudioBridgeInvite.parse(_code.text);
    if (invite == null) {
      setState(
        () => _status =
            'Paste the pairing code shown in Audio Bridge on your PC.',
      );
      return;
    }
    final generation = ++_generation;
    setState(() {
      _active = true;
      _status = 'Connecting to PC…';
    });
    try {
      await _channel.invokeMethod<void>('connectReceiver', {
        'address': invite.address,
        'port': invite.port,
        'pin': base64Url.encode(invite.pin),
        'token': base64Url.encode(invite.token),
      });
      if (!mounted || generation != _generation) return;
      await _channel.invokeMethod<void>('receiverVolume', _volume);
      _poll = Timer.periodic(const Duration(milliseconds: 350), (_) async {
        final status = await _channel.invokeMapMethod<String, Object?>(
          'receiverStatus',
        );
        if (!mounted || generation != _generation || !_active) return;
        setState(() {
          _status = status?['message'] as String?;
          _active = status?['active'] == true;
        });
        if (!_active) _poll?.cancel();
      });
    } on PlatformException catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _active = false;
        _status = error.message ?? 'Could not connect to the PC.';
      });
    }
  }

  void _disconnect() {
    _generation++;
    _poll?.cancel();
    if (_active) unawaited(_channel.invokeMethod<void>('disconnectReceiver'));
    _active = false;
    _status = 'Disconnected';
  }

  @override
  void dispose() {
    _disconnect();
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final theme = Theme.of(context);
    return ListView(
      padding: _pagePadding(context),
      children: [
        if (_active) ...[
          _BridgePanel(
            children: [
              _BridgeHeading(
                icon: Icons.graphic_eq_rounded,
                title: _status ?? 'Connecting to PC…',
                detail: _status?.startsWith('Waiting for approval') == true
                    ? 'Select Allow Audio in Audio Bridge on your PC.'
                    : null,
              ),
              SizedBox(height: 14 * scale),
              Text('Volume', style: theme.textTheme.labelLarge),
              Slider(
                value: _volume,
                onChanged: (value) {
                  setState(() => _volume = value);
                  unawaited(
                    _channel.invokeMethod<void>('receiverVolume', value),
                  );
                },
                semanticFormatterCallback: (value) =>
                    'Audio Bridge volume ${(value * 100).round()} percent',
              ),
            ],
          ),
          SizedBox(height: 16 * scale),
          OutlinedButton.icon(
            onPressed: () => setState(_disconnect),
            icon: const Icon(Icons.link_off_rounded),
            label: const Text('Disconnect'),
          ),
        ] else ...[
          const _BridgeHeading(
            icon: Icons.headphones_rounded,
            title: 'Connect to your PC',
            detail: 'Start sharing on Windows, then scan its QR code here.',
          ),
          SizedBox(height: 20 * scale),
          FilledButton.icon(
            style: _primaryButton,
            onPressed: _scan,
            icon: const Icon(Icons.qr_code_scanner_rounded),
            label: const Text('Scan QR Code'),
          ),
          TextButton(
            onPressed: () => setState(() => _manual = !_manual),
            child: Text(
              _manual ? 'Hide pairing code entry' : 'Use pairing code instead',
            ),
          ),
          if (_manual) ...[
            SizedBox(height: 8 * scale),
            _BridgePanel(
              children: [
                TextField(
                  controller: _code,
                  autocorrect: false,
                  enableSuggestions: false,
                  onSubmitted: (_) => _connect(),
                  decoration: _field('Pairing code', Icons.key_rounded)
                      .copyWith(
                        suffixIcon: IconButton(
                          tooltip: 'Paste pairing code',
                          icon: const Icon(Icons.content_paste_rounded),
                          onPressed: () async {
                            final text = (await Clipboard.getData(
                              Clipboard.kTextPlain,
                            ))?.text;
                            if (mounted && text != null) _code.text = text;
                          },
                        ),
                      ),
                ),
                SizedBox(height: 12 * scale),
                OutlinedButton(
                  onPressed: _connect,
                  child: const Text('Connect to PC'),
                ),
              ],
            ),
          ],
          if (_status case final status?) ...[
            SizedBox(height: 12 * scale),
            Text(status, style: theme.textTheme.bodyMedium),
          ],
        ],
      ],
    );
  }
}

final _primaryButton = FilledButton.styleFrom(minimumSize: const Size(0, 50));

EdgeInsets _pagePadding(BuildContext context) {
  final scale = context.scale;
  return EdgeInsets.fromLTRB(20 * scale, 18 * scale, 20 * scale, 24 * scale);
}

InputDecoration _field(String label, IconData icon) => InputDecoration(
  labelText: label,
  prefixIcon: Icon(icon),
  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
);

class _BridgePanel extends StatelessWidget {
  const _BridgePanel({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.all(16 * context.scale),
    decoration: BoxDecoration(
      color: ColorConstants.groupOn(context.isDark),
      borderRadius: BorderRadius.circular(20 * context.scale),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );
}

class _BridgeHeading extends StatelessWidget {
  const _BridgeHeading({required this.icon, required this.title, this.detail});

  final IconData icon;
  final String title;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: theme.colorScheme.primary.withValues(alpha: 0.13),
            borderRadius: BorderRadius.circular(14 * scale),
          ),
          child: SizedBox.square(
            dimension: 46 * scale,
            child: Icon(icon, color: theme.colorScheme.primary),
          ),
        ),
        SizedBox(height: 12 * scale),
        Semantics(
          header: true,
          child: Text(title, style: theme.textTheme.titleLarge),
        ),
        if (detail case final text?) ...[
          SizedBox(height: 4 * scale),
          Text(
            text,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}
