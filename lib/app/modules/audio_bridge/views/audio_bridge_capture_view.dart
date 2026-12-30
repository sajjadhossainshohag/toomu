import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../../core/theme/design_metrics.dart';
import '../../../widgets/app_header.dart';

/// Windows-only diagnostic while the Audio Bridge transport is in development.
class AudioBridgeCaptureView extends StatefulWidget {
  const AudioBridgeCaptureView({super.key});

  @override
  State<AudioBridgeCaptureView> createState() => _AudioBridgeCaptureViewState();
}

class _AudioBridgeCaptureViewState extends State<AudioBridgeCaptureView> {
  static const _channel = MethodChannel('toomu/audio_bridge');
  Map<String, String> _outputs = {};
  String _output = '';
  String _active = '';
  String? _error;
  int _frames = 0;
  double _peak = 0;
  bool _loading = false;
  bool _capturing = false;
  bool _stopping = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await _channel.invokeListMethod<Map<Object?, Object?>>(
        'listEndpoints',
      );
      if (!mounted) return;
      setState(() {
        _outputs = {
          for (final item in list ?? [])
            item['id'] as String: item['name'] as String,
        };
        if (!_outputs.containsKey(_output)) _output = '';
      });
    } on PlatformException catch (error) {
      if (mounted) {
        setState(
          () =>
              _error = error.message ?? 'Could not list Windows sound outputs.',
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _start() async {
    setState(() {
      _capturing = true;
      _active = '';
      _error = null;
      _frames = 0;
      _peak = 0;
    });
    try {
      await _channel.invokeMethod<void>('startCapture', _output);
      while (mounted && _capturing) {
        final status =
            await _channel.invokeMapMethod<String, Object?>('captureStatus') ??
            {};
        if (!mounted) return;
        setState(() {
          _capturing = status['running'] == true;
          _active = status['endpoint'] as String? ?? '';
          _frames = status['frames'] as int? ?? 0;
          _peak = status['peak'] as double? ?? 0;
          final error = status['error'] as String?;
          if (error != null && error.isNotEmpty) _error = error;
          if (!_capturing) _stopping = false;
        });
        if (_capturing) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _capturing = false;
        _stopping = false;
        _error = error.message ?? 'Windows audio capture failed.';
      });
    }
  }

  Future<void> _stop() async {
    setState(() {
      _stopping = true;
      _error = null;
    });
    try {
      await _channel.invokeMethod<void>('stopCapture');
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _stopping = false;
        _error = error.message ?? 'Could not stop Windows audio capture.';
      });
    }
  }

  @override
  void dispose() {
    if (_capturing && !_stopping) {
      unawaited(_channel.invokeMethod<void>('stopCapture'));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    return Scaffold(
      body: Column(
        children: [
          AppHeader(title: 'Audio Bridge', onBack: () => Get.back<void>()),
          Expanded(
            child: ListView(
              padding: EdgeInsets.all(DesignMetrics.gutter * scale),
              children: [
                const Text(
                  'Play audio in any Windows app to test system capture.',
                ),
                SizedBox(height: 16 * scale),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButton<String>(
                        isExpanded: true,
                        value: _output,
                        onChanged: _loading || _capturing
                            ? null
                            : (id) => setState(() => _output = id!),
                        items: [
                          const DropdownMenuItem(
                            value: '',
                            child: Text('Default Windows output'),
                          ),
                          for (final output in _outputs.entries)
                            DropdownMenuItem(
                              value: output.key,
                              child: Text(
                                output.value,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Refresh sound outputs',
                      onPressed: _loading || _capturing ? null : _refresh,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  ],
                ),
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                SizedBox(height: 12 * scale),
                FilledButton(
                  onPressed: _loading || _stopping
                      ? null
                      : (_capturing ? _stop : _start),
                  child: Text(
                    _capturing ? 'Stop Capture' : 'Test Audio Capture',
                  ),
                ),
                if (_capturing) ...[
                  SizedBox(height: 12 * scale),
                  Text(
                    _stopping
                        ? 'Stopping capture…'
                        : _active.isEmpty
                        ? 'Starting capture…'
                        : 'Capturing Windows audio',
                  ),
                  if (_outputs[_active] case final name?) Text(name),
                  SizedBox(height: 8 * scale),
                  LinearProgressIndicator(
                    value: _peak,
                    semanticsLabel: 'Captured audio level',
                  ),
                  Text('$_frames frames · 48 kHz stereo PCM'),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
