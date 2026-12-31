import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/utils/host_os.dart';
import '../modules/audio_bridge/audio_bridge_protocol.dart';
import '../modules/audio_bridge/audio_bridge_sender.dart';

enum BridgePhase {
  off,

  // The PC.
  starting,
  code,
  asking,
  sharing,

  // The phone.
  connecting,
  waiting,
  playing,
  reconnecting,
}

/// Audio Bridge: this PC's sound on a phone. It belongs to the app, so it goes on when its sheet is closed;
/// on the phone the native side (`AudioBridge.kt`) also goes on with the screen off.
class AudioBridgeService extends GetxService {
  AudioBridgeService({@visibleForTesting this.startSender = IsolateBridgeSender.start});

  static AudioBridgeService get to =>
      Get.isRegistered<AudioBridgeService>() ? Get.find() : Get.put(AudioBridgeService(), permanent: true);

  static const channel = MethodChannel('toomu/audio_bridge');

  final Future<BridgeSenderHandle> Function(String name, void Function(BridgeEvent, String) emit) startSender;

  final phase = BridgePhase.off.obs;

  /// The phone that listens or asks (on the PC), the PC that plays (on the phone).
  final other = ''.obs;

  /// Why it ended or what went wrong, for the person to read.
  final message = RxnString();

  /// Nothing plays on the PC right now.
  final quiet = false.obs;

  // The PC.

  /// The QR code's text; '' while the PC is on no network.
  final code = ''.obs;
  final level = 0.0.obs;
  final outputs = <String, String>{}.obs;

  /// The sound output that is shared; '' = the one Windows uses.
  final output = ''.obs;
  final allowing = false.obs;

  /// The phone's microphone is on.
  final voiceOn = false.obs;

  /// Where its voice comes out; '' = the output Windows uses.
  final voiceOutput = ''.obs;
  bool _voicePicked = false, _voiceFailed = false;

  /// Other programs have what is played here as their microphone.
  static bool isCable(String name) => RegExp(r'^CABLE(-\w+)? Input\b', caseSensitive: false).hasMatch(name);

  bool get hasCable => outputs.values.any(isCable);

  /// Asks the person about a phone when the sheet is closed.
  VoidCallback? onAsking;

  BridgeSenderHandle? _sender;
  Object? _sharing; // this sharing; a late answer of an earlier one doesn't count
  bool _recording = false;
  Timer? _meter;
  DateTime _heardAt = DateTime.now();

  // The phone.
  final volume = 1.0.obs;

  /// Milliseconds the sound spends on this phone, once measured; the PC and the network come on top.
  final delay = RxnInt();

  /// The sound goes out by Bluetooth, which adds its own delay.
  final bluetooth = false.obs;

  /// The PC can take this phone's voice.
  final canTalk = false.obs;
  final talking = false.obs;

  /// The PC of before still knows this phone, while it goes on sharing.
  final canReconnect = false.obs;

  /// Both: the voice comes out of the output that is shared, so the PC's sound pauses while the microphone is on.
  final voiceAlone = false.obs;

  bool get active => phase.value != BridgePhase.off;

  @override
  void onInit() {
    super.onInit();
    if (HostOs.isAndroid) {
      channel.setMethodCallHandler((call) async {
        if (call.method == 'state') _apply(call.arguments as Map);
      });
      // It may be playing already: Android can close the screen's part of the app and open it again.
      unawaited(channel.invokeMethod<Map>('state').then((s) {
        if (s != null) _apply(s);
      }, onError: (_) {}));
    }
  }

  @override
  void onClose() {
    if (!HostOs.isAndroid) unawaited(stop());
    super.onClose();
  }

  // ------------------------------------------------------------------ the PC

  Future<void> share() async {
    if (active) return;
    final mine = _sharing = Object();
    phase.value = BridgePhase.starting;
    message.value = null;
    unawaited(loadOutputs());
    try {
      final sender = await startSender(Platform.localHostname, (event, value) {
        if (_sharing == mine) _hear(event, value);
      });
      // Stopped while it was starting.
      if (_sharing != mine) return await sender.close();
      _sender = sender;
    } catch (e) {
      if (_sharing == mine) await _end("Sharing couldn't start on this PC.");
    }
  }

  void _hear(BridgeEvent event, String value) {
    switch (event) {
      case BridgeEvent.code:
        code.value = value;
        phase.value = BridgePhase.code;
        unawaited(_stopRecording());
      case BridgeEvent.asking:
        message.value = null;
        other.value = value;
        phase.value = BridgePhase.asking;
        onAsking?.call();
      case BridgeEvent.sharing:
        message.value = null;
        other.value = value;
        phase.value = BridgePhase.sharing;
        // A phone that came back by itself: nobody pressed Allow this time.
        if (!_recording) unawaited(_record().then((ok) => ok ? null : _sender?.reject(BridgeWire.noSound)));
      case BridgeEvent.left:
        message.value = '$value disconnected.';
      case BridgeEvent.voice:
        voiceOn.value = value == 'on';
        voiceAlone.value = false;
        unawaited(voiceOn.value ? _startVoice() : channel.invokeMethod<void>('stopVoice'));
      case BridgeEvent.failed:
        unawaited(_end(value));
    }
  }

  Future<void> allow() async {
    if (allowing.value) return;
    allowing.value = true;
    final ok = await _record();
    allowing.value = false;
    if (phase.value != BridgePhase.asking) {
      await _stopRecording(); // the phone gave up meanwhile
    } else if (ok) {
      _sender?.approve();
    } else {
      _sender?.reject(BridgeWire.noSound);
    }
  }

  void decline() => _sender?.reject();

  Future<void> loadOutputs() async {
    try {
      final list = await channel.invokeListMethod<Map>('listEndpoints') ?? const [];
      outputs.assignAll({for (final o in list) o['id'] as String: o['name'] as String});
      if (!outputs.containsKey(output.value)) output.value = '';
      final before = voiceOutput.value;
      if (!outputs.containsKey(before)) voiceOutput.value = '';
      // Somebody who installed a cable did it for this.
      if (!_voicePicked) voiceOutput.value = outputs.keys.where((id) => isCable(outputs[id]!)).firstOrNull ?? '';
      if (voiceOn.value && voiceOutput.value != before) await _startVoice();
    } catch (_) {
      // The output Windows uses still works.
    }
  }

  Future<void> pickOutput(String id) async {
    if (id == output.value) return;
    output.value = id;
    if (!_recording) return;
    await _stopRecording();
    if (phase.value == BridgePhase.sharing) await _record();
  }

  Future<void> pickVoiceOutput(String id) async {
    _voicePicked = true;
    if (id == voiceOutput.value && !_voiceFailed) return;
    voiceOutput.value = id;
    if (voiceOn.value) await _startVoice();
  }

  Future<void> _startVoice() async {
    _voiceFailed = false;
    message.value = null;
    try {
      await channel.invokeMethod<void>('startVoice', voiceOutput.value);
    } on PlatformException {
      _noVoice();
    }
  }

  void _noVoice() {
    _voiceFailed = true;
    message.value = "The phone's voice couldn't be played. Pick another output for it.";
    _sender?.voice(BridgeWire.voiceFailed); // it turns its microphone off
  }

  Future<bool> _record() async {
    message.value = null;
    try {
      await channel.invokeMethod<void>('startCapture', output.value);
    } on PlatformException catch (e) {
      message.value = e.message ?? "The PC's sound couldn't be recorded.";
      return false;
    }
    _recording = true;
    _heardAt = DateTime.now();
    quiet.value = false;
    _meter?.cancel();
    _meter = Timer.periodic(const Duration(milliseconds: 250), (_) => _measure());
    return true;
  }

  Future<void> _measure() async {
    final status = await channel.invokeMapMethod<String, Object?>('captureStatus');
    if (!_recording || status == null) return;
    if (status['running'] != true) {
      final error = status['error'] as String? ?? '';
      return _end(error.isEmpty ? 'Windows stopped providing sound.' : error);
    }
    level.value = (status['peak'] as double? ?? 0).clamp(0, 1);
    final now = DateTime.now();
    if (level.value > 0.0005) _heardAt = now;
    if (voiceOn.value && !_voiceFailed) {
      if (status['voiceFailed'] == true) {
        _noVoice();
      } else if (voiceAlone.value != (status['voiceHere'] == true)) {
        voiceAlone.toggle();
        _sender?.voice(voiceAlone.value ? BridgeWire.voiceAlone : BridgeWire.voiceReady);
      }
    }
    if (voiceAlone.value) _heardAt = now; // left out, not silent
    quiet.value = now.difference(_heardAt) > const Duration(seconds: 3);
  }

  Future<void> _stopRecording() async {
    _meter?.cancel();
    if (!_recording) return;
    _recording = false;
    level.value = 0;
    await channel.invokeMethod<void>('stopCapture');
  }

  // --------------------------------------------------------------- the phone

  Future<void> connect(AudioBridgeInvite invite) async {
    message.value = null;
    await channel.invokeMethod<void>('connect', {
      'addresses': invite.addresses,
      'port': invite.port,
      'pin': invite.pin,
      'token': invite.token,
    });
  }

  Future<void> reconnect() => channel.invokeMethod<void>('reconnect');

  /// The phone's microphone, for the PC.
  Future<void> talk(bool on) async {
    if (on) {
      message.value = null;
      if (!(await Permission.microphone.request()).isGranted) {
        message.value = "Allow the microphone for Toomu in the phone's settings, then turn it on again.";
        return;
      }
    }
    await channel.invokeMethod<void>('talk', on);
  }

  void setVolume(double v) {
    volume.value = v;
    unawaited(channel.invokeMethod<void>('volume', v));
  }

  void _apply(Map state) {
    final next = BridgePhase.values.asNameMap()[state['phase']] ?? BridgePhase.off;
    canReconnect.value = state['canReconnect'] == true;
    phase.value = next;
    if ((state['pc'] as String? ?? '').isNotEmpty) other.value = state['pc'] as String;
    quiet.value = state['quiet'] == true;
    volume.value = (state['volume'] as num? ?? volume.value).toDouble();
    delay.value = state['delay'] as int?;
    bluetooth.value = state['bluetooth'] == true;
    canTalk.value = state['voice'] != null;
    talking.value = state['talking'] == true;
    voiceAlone.value = state['voice'] == BridgeWire.voiceAlone;
    message.value = state['message'] as String?;
  }

  // ------------------------------------------------------------------- both

  Future<void> stop() => HostOs.isAndroid ? channel.invokeMethod<void>('disconnect') : _end(null);

  Future<void> _end(String? why) async {
    final sender = _sender;
    _sender = null;
    _sharing = null;
    phase.value = BridgePhase.off;
    message.value = why;
    quiet.value = false;
    if (voiceOn.value) {
      voiceOn.value = voiceAlone.value = false;
      await channel.invokeMethod<void>('stopVoice');
    }
    await _stopRecording();
    await sender?.close();
  }

  /// The sheet was closed: a PC that plays on a phone goes on, one that only shows its code stops.
  void dismiss() {
    if (HostOs.isAndroid || phase.value == BridgePhase.sharing) return;
    // The phone's connection dropped a moment ago: it comes back by itself.
    if (phase.value == BridgePhase.code && message.value != null) return;
    unawaited(stop());
  }
}
