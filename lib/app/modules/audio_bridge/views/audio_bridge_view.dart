import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../core/theme/design_metrics.dart';
import '../../../core/utils/host_os.dart';
import '../../../core/utils/lan_http.dart';
import '../../../widgets/app_header.dart';
import '../audio_bridge_protocol.dart';
import '../audio_bridge_sender.dart';
import 'audio_bridge_capture_view.dart';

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
            child: HostOs.isWindows
                ? const _SenderView()
                : const _ReceiverView(),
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
    return FutureBuilder<List<String>>(
      future: _addresses,
      builder: (context, snapshot) {
        final addresses = snapshot.data ?? const <String>[];
        final address = addresses.contains(_address)
            ? _address
            : addresses.firstOrNull;
        return ListView(
          padding: EdgeInsets.all(DesignMetrics.gutter * scale),
          children: [
            const Text('Share Windows audio with Toomu on your Android phone.'),
            if (!sharing && snapshot.hasData && address == null)
              const Text(
                'Connect this PC to a local network or enable USB tethering.',
              ),
            if (address != null)
              DropdownButton<String>(
                isExpanded: true,
                value: address,
                onChanged: sharing
                    ? null
                    : (value) => setState(() => _address = value),
                items: [
                  for (final ip in addresses)
                    DropdownMenuItem(value: ip, child: Text(ip)),
                ],
              ),
            FutureBuilder<Map<String, String>>(
              future: _outputs,
              builder: (context, snapshot) {
                final outputs = snapshot.data ?? const <String, String>{};
                return DropdownButton<String>(
                  isExpanded: true,
                  value: _output,
                  onChanged: sharing
                      ? null
                      : (value) => setState(() => _output = value ?? ''),
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('Default Windows audio output'),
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
                );
              },
            ),
            if (_error case final error?) Text(error),
            if (_pair case final device?) ...[
              Text('Android device at $device is requesting audio.'),
              FilledButton(
                onPressed: _approving ? null : _approve,
                child: const Text('Approve and Start Audio'),
              ),
              TextButton(
                onPressed: _approving ? null : () => _commands?.send('reject'),
                child: const Text('Decline'),
              ),
            ] else if (_device case final device?) ...[
              Text('Sharing system audio with $device'),
            ] else if (invite != null) ...[
              const Text(
                'Scan with your phone’s camera and copy the code into Audio Bridge.',
              ),
              Center(
                child: QrImageView(
                  data: invite,
                  size: 192,
                  backgroundColor: Colors.white,
                ),
              ),
              OutlinedButton(
                onPressed: () => Clipboard.setData(ClipboardData(text: invite)),
                child: const Text('Copy Pairing Code'),
              ),
            ] else if (sharing && _error == null)
              const Text('Starting sharing…'),
            if (sharing)
              FilledButton(onPressed: _stop, child: const Text('Stop Sharing'))
            else ...[
              FilledButton(
                onPressed: address == null ? null : () => _start(address),
                child: const Text('Start Sharing Audio'),
              ),
              TextButton(
                onPressed: () =>
                    setState(() => _addresses = LanHttp.ownAddresses()),
                child: const Text('Refresh Local Addresses'),
              ),
              if (kDebugMode)
                TextButton(
                  onPressed: () =>
                      Get.to<void>(() => const AudioBridgeCaptureView()),
                  child: const Text('Test Audio Capture'),
                ),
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
  String? _status;
  double _volume = 1;

  Future<void> _connect() async {
    final invite = AudioBridgeInvite.parse(_code.text);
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
    return ListView(
      padding: EdgeInsets.all(DesignMetrics.gutter * scale),
      children: [
        const Text(
          'Open Audio Bridge on your PC, start sharing, and paste its pairing code.',
        ),
        SizedBox(height: 12 * scale),
        TextField(
          controller: _code,
          enabled: !_active,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: 'Pairing code'),
        ),
        if (_status case final status?) ...[
          SizedBox(height: 12 * scale),
          Text(status),
        ],
        SizedBox(height: 12 * scale),
        FilledButton(
          onPressed: _active ? () => setState(_disconnect) : _connect,
          child: Text(_active ? 'Disconnect' : 'Connect to PC'),
        ),
        if (_active)
          Slider(
            value: _volume,
            onChanged: (value) {
              setState(() => _volume = value);
              unawaited(_channel.invokeMethod<void>('receiverVolume', value));
            },
            semanticFormatterCallback: (value) =>
                'Audio Bridge volume ${(value * 100).round()} percent',
          ),
      ],
    );
  }
}
