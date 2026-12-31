import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart' show CryptoUtils, ECPrivateKey, ECPublicKey, X509Utils;
import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import '../../core/utils/lan_http.dart';
import 'audio_bridge_protocol.dart';

final _random = Random.secure();
Uint8List _randomBytes(int count) => Uint8List.fromList(List.generate(count, (_) => _random.nextInt(256)));

/// A certificate for this sharing only; the phone knows it by the fingerprint in the QR code.
({SecurityContext context, Uint8List pin}) createAudioBridgeTlsIdentity() {
  final keys = CryptoUtils.generateEcKeyPair();
  final privateKey = keys.privateKey as ECPrivateKey;
  final csr = X509Utils.generateEccCsrPem({'CN': 'Toomu Audio Bridge'}, privateKey, keys.publicKey as ECPublicKey);
  final cert = X509Utils.generateSelfSignedCertificate(privateKey, csr, 3650);
  final der = base64.decode(cert.replaceAll(RegExp(r'-----[^-]+-----|\s'), ''));
  final context = SecurityContext()
    ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2
    ..useCertificateChainBytes(utf8.encode(cert))
    ..usePrivateKeyBytes(utf8.encode(CryptoUtils.encodeEcPrivateKeyToPem(privateKey)));
  return (context: context, pin: Uint8List.fromList(sha256.convert(der).bytes));
}

/// What the sender tells the screen.
enum BridgeEvent {
  /// Waiting for a phone; the QR code's text, '' while the PC is on no network.
  code,

  /// The phone with this name asks to listen.
  asking,

  /// The phone with this name listens now.
  sharing,

  /// The phone with this name is gone (left, or its network is).
  left,

  /// The phone's microphone was turned 'on' or 'off'.
  voice,

  /// It couldn't go on, and why.
  failed,
}

/// The PC's side: a small TLS server that asks about a phone holding the current code, then sends it the PC's
/// sound as it is recorded. The code is for one phone, once; an allowed phone gets its own token to come back
/// with (a Wi-Fi blip, Reconnect), until the PC stops sharing.
class AudioBridgeSender {
  AudioBridgeSender._(this._server, this._pin, this._name, this._read, this._addresses, this._emit, this._approval, this._silence, this._pumpEvery, this._play);

  static Future<AudioBridgeSender> start({
    required String name,

    /// The sound recorded since the last call.
    required Uint8List Function() read,
    required void Function(BridgeEvent event, String value) emit,
    /// The phone's voice as it comes in (48 kHz, mono, 16 bit).
    void Function(Uint8List samples)? play,
    Future<List<String>> Function() addresses = LanHttp.ownAddresses,
    @visibleForTesting Duration approval = const Duration(seconds: 60),
    @visibleForTesting Duration silence = const Duration(seconds: 8),
    @visibleForTesting Duration addressCheck = const Duration(seconds: 5),
    @visibleForTesting Duration pump = const Duration(milliseconds: 5),
  }) async {
    final identity = createAudioBridgeTlsIdentity();
    // Every network of the PC: the phone finds out which one it shares.
    final server = await SecureServerSocket.bind(InternetAddress.anyIPv4, 0, identity.context);
    final sender = AudioBridgeSender._(server, identity.pin, name, read, addresses, emit, approval, silence, pump, play);
    server.listen(sender._accept, onError: (Object _) {}); // a phone with an old code, a port scanner
    await sender._lookUp();
    sender._emitCode();
    sender._watch = Timer.periodic(addressCheck, (_) async {
      // Connected to Wi-Fi only now, or to another one: the code on the screen follows.
      if (await sender._lookUp() && sender._phone == null) sender._emitCode();
    });
    return sender;
  }

  final SecureServerSocket _server;
  final Uint8List _pin;
  final String _name;
  final Uint8List Function() _read;
  final Future<List<String>> Function() _addresses;
  final void Function(BridgeEvent, String) _emit;
  final Duration _approval, _silence, _pumpEvery;
  final void Function(Uint8List samples)? _play;

  List<String> _own = const [];
  Uint8List _token = _randomBytes(16);
  final Set<String> _allowed = {};
  _Phone? _phone;
  Timer? _watch, _pump;
  void Function()? _forward;
  bool _closed = false;

  @visibleForTesting
  int get port => _server.port;

  Future<bool> _lookUp() async {
    // The first few: a PC full of virtual machines would make a code too dense to scan.
    final now = (await _addresses()).take(4).toList();
    if (listEquals(now, _own)) return false;
    _own = now;
    return true;
  }

  void _emitCode() {
    if (_closed) return;
    _emit(BridgeEvent.code, _own.isEmpty ? '' : AudioBridgeInvite(_own, _server.port, _pin, _token).toString());
  }

  void _accept(SecureSocket socket) {
    final remote = socket.remoteAddress;
    if (_closed || !(remote.isLoopback || LanHttp.isLocal(remote.address))) return socket.destroy();
    socket.setOption(SocketOption.tcpNoDelay, true);
    final phone = _Phone(socket)..timer = Timer(_silence, socket.destroy);
    // Writing to a phone that is gone fails here; its onDone below is what counts.
    unawaited(socket.done.then<void>((_) {}, onError: (Object _) => _gone(phone)));
    socket.listen(
      (data) => _hear(phone, data),
      onError: (Object _) => _gone(phone),
      onDone: () => _gone(phone),
      cancelOnError: true,
    );
  }

  void _hear(_Phone phone, Uint8List data) {
    if (phone.name == null) {
      phone.hello.add(data);
      final hello = phone.hello.toBytes();
      if (hello.isNotEmpty && hello[0] != BridgeWire.version || hello.length > 300) {
        return phone.refuse(BridgeWire.oldCode);
      }
      if (hello.length < 18 || hello.length < 18 + hello[17]) return;
      final name = utf8.decode(hello.sublist(18, 18 + hello[17]), allowMalformed: true).trim();
      phone
        ..name = name.isEmpty ? phone.socket.remoteAddress.address : name
        ..token = Uint8List.sublistView(hello, 1, 17);
      phone.timer?.cancel();
      return _greet(phone);
    }
    if (phone != _phone) return;
    if (phone.listening) _heard(phone);
    phone.inbox.add(data);
    final bytes = phone.inbox.takeBytes();
    int at = 0;
    while (at < bytes.length) {
      switch (bytes[at]) {
        case BridgeWire.phoneLeaves:
          phone.socket.destroy();
          return _gone(phone);
        case BridgeWire.phoneTalks:
          final from = at + 3;
          final to = from > bytes.length ? from : from + (bytes[at + 1] << 8 | bytes[at + 2]);
          if (to > bytes.length) return phone.inbox.add(Uint8List.sublistView(bytes, at)); // the rest is to come
          if (phone.listening) {
            if (!phone.talking) {
              phone.talking = true;
              _emit(BridgeEvent.voice, 'on');
            }
            _play?.call(Uint8List.sublistView(bytes, from, to));
          }
          at = to;
        case BridgeWire.phoneSilent:
          _hush(phone);
          at++;
        default:
          at++; // it is still there
      }
    }
  }

  void _hush(_Phone phone) {
    if (!phone.talking) return;
    phone.talking = false;
    _emit(BridgeEvent.voice, 'off');
  }

  /// What became of the voice ([BridgeWire.voiceFailed]…), for the phone to show.
  void voice(int state) {
    if (_phone case final phone? when phone.listening) phone.say(BridgeWire.voice, [state]);
  }

  void _greet(_Phone phone) {
    final other = _phone;
    if (_allowed.contains(base64.encode(phone.token))) {
      if (other != null && !_same(other.token, phone.token)) return phone.refuse(BridgeWire.busy);
      // Its old connection may not have noticed yet that the Wi-Fi was gone.
      _pump?.cancel();
      _phone = phone; // first: ending the other says so at once
      other?.end();
      if (other != null) _hush(other);
      return _listen(phone);
    }
    if (!_same(phone.token, _token)) return phone.refuse(BridgeWire.oldCode);
    if (other != null) return phone.refuse(BridgeWire.busy);
    _phone = phone;
    phone.say(BridgeWire.waiting);
    phone.timer = Timer(_approval, reject);
    _emit(BridgeEvent.asking, phone.name!);
  }

  static bool _same(Uint8List a, Uint8List b) {
    int differ = a.length ^ b.length;
    for (int i = 0; i < min(a.length, b.length); i++) {
      differ |= a[i] ^ b[i];
    }
    return differ == 0;
  }

  void approve() {
    final phone = _phone;
    if (phone == null || phone.listening) return;
    phone.token = _randomBytes(16);
    _allowed.add(base64.encode(phone.token));
    _token = _randomBytes(16);
    _listen(phone);
  }

  /// Not this phone: declined, nobody answered, or ([reason]) the PC's sound can't be recorded.
  void reject([int reason = BridgeWire.declined]) {
    final phone = _phone;
    if (phone == null) return;
    _drop(phone);
    phone.refuse(reason);
    if (!phone.listening) _token = _randomBytes(16);
    _emitCode();
  }

  /// The recorder has something new. Without this it waits for [_pump]'s next turn, and Windows 11 slows a
  /// program's timers down while its window is minimized.
  void soundIsReady() => _forward?.call();

  void _listen(_Phone phone) {
    phone
      ..listening = true
      ..say(BridgeWire.accepted, [...phone.token, ...utf8.encode(_name)])
      ..say(BridgeWire.voice, [BridgeWire.voiceReady]);
    _heard(phone);
    _emit(BridgeEvent.sharing, phone.name!);
    _read(); // what was recorded before it could be heard
    var last = Stopwatch()..start();
    // Sent as it is recorded: the PC's sound card sets the pace, not a clock of ours that would run apart
    // from it. The phone evens it out (SoundBuffer.kt).
    void forward() {
      final sound = _read();
      if (sound.isNotEmpty) {
        for (int at = 0; at < sound.length; at += 32768) {
          phone.say(BridgeWire.sound, Uint8List.sublistView(sound, at, min(at + 32768, sound.length)));
        }
        last.reset();
      } else if (last.elapsedMilliseconds >= 500) {
        phone.say(BridgeWire.ping);
        last.reset();
      }
    }

    _forward = forward;
    _pump = Timer.periodic(_pumpEvery, (_) => forward());
  }

  void _heard(_Phone phone) {
    phone.timer?.cancel();
    phone.timer = Timer(_silence, () {
      phone.socket.destroy();
      _gone(phone);
    });
  }

  void _drop(_Phone phone) {
    _hush(phone);
    phone.timer?.cancel();
    _pump?.cancel();
    _forward = null;
    _phone = null;
  }

  void _gone(_Phone phone) {
    phone.timer?.cancel();
    if (phone != _phone) return;
    _drop(phone);
    if (phone.listening) _emit(BridgeEvent.left, phone.name!);
    _emitCode();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _watch?.cancel();
    final phone = _phone;
    if (phone != null) {
      _drop(phone);
      await phone.farewell(BridgeWire.ended);
    }
    await _server.close();
  }
}

class _Phone {
  _Phone(this.socket);

  final SecureSocket socket;
  final hello = BytesBuilder(), inbox = BytesBuilder();
  String? name;
  Uint8List token = Uint8List(0);
  bool listening = false, talking = false;
  Timer? timer;
  bool _over = false;

  void say(int type, [List<int> data = const []]) {
    if (!_over) socket.add(BridgeWire.message(type, data));
  }

  void refuse(int reason) => unawaited(farewell(BridgeWire.refused, [reason]));

  /// Its last message, then the connection ends.
  Future<void> farewell(int type, [List<int> data = const []]) async {
    say(type, data);
    _over = true;
    timer?.cancel();
    try {
      await socket.flush().timeout(const Duration(seconds: 1));
      await socket.close().timeout(const Duration(seconds: 1));
    } catch (_) {
      // Gone already.
    }
    socket.destroy();
  }

  void end() {
    _over = true;
    timer?.cancel();
    socket.destroy();
  }
}

/// What the screen's side holds of a running sender.
abstract interface class BridgeSenderHandle {
  void approve();
  void reject([int reason]);
  void voice(int state);
  Future<void> close();
}

/// An [AudioBridgeSender] on its own isolate, so that a busy screen never makes the sound stutter. The sound
/// comes from the Windows runner (`windows/runner/audio_bridge`), read directly.
class IsolateBridgeSender implements BridgeSenderHandle {
  IsolateBridgeSender._(this._isolate, this._commands, this._events);

  static Future<BridgeSenderHandle> start(String name, void Function(BridgeEvent, String) emit) async {
    final events = ReceivePort();
    final commands = Completer<SendPort>();
    events.listen((message) {
      if (message is SendPort) {
        commands.complete(message);
      } else if (message is (BridgeEvent, String)) {
        emit(message.$1, message.$2);
      }
    });
    final isolate = await Isolate.spawn(_run, (name, events.sendPort));
    return IsolateBridgeSender._(isolate, await commands.future, events);
  }

  final Isolate _isolate;
  final SendPort _commands;
  final ReceivePort _events;

  @override
  void approve() => _commands.send(('approve', 0));

  @override
  void reject([int reason = BridgeWire.declined]) => _commands.send(('reject', reason));

  @override
  void voice(int state) => _commands.send(('voice', state));

  @override
  Future<void> close() async {
    _commands.send(('close', 0));
    _events.close();
    Timer(const Duration(seconds: 4), _isolate.kill); // it ends by itself, unless something hangs
  }

  static Future<void> _run((String, SendPort) args) async {
    final (name, events) = args;
    final commands = ReceivePort();
    events.send(commands.sendPort);
    const frames = 4800; // 100 ms, more than ever waits between two reads
    final memory = calloc<Uint8>(frames * 4);
    const most = 65536; // of the voice at a time: its length has 16 bits
    final said = calloc<Uint8>(most);
    AudioBridgeSender? sender;
    void Function()? deaf;
    try {
      final runner = DynamicLibrary.executable();
      final read = runner
          .lookupFunction<UintPtr Function(Pointer<Uint8>, UintPtr), int Function(Pointer<Uint8>, int)>('ToomuAudioBridgeRead');
      final play = runner.lookupFunction<Void Function(Pointer<Uint8>, UintPtr), void Function(Pointer<Uint8>, int)>(
          'ToomuAudioBridgeVoice');
      sender = await AudioBridgeSender.start(
        name: name,
        read: () => memory.asTypedList(read(memory, frames) * 4),
        play: (samples) {
          said.asTypedList(most).setAll(0, samples);
          play(said, samples.length ~/ 2);
        },
        emit: (event, value) => events.send((event, value)),
      );
      final listen = runner.lookupFunction<Void Function(Pointer<NativeFunction<Void Function()>>, Bool),
          void Function(Pointer<NativeFunction<Void Function()>>, bool)>('ToomuAudioBridgeListen');
      final ready = NativeCallable<Void Function()>.listener(sender.soundIsReady);
      listen(ready.nativeFunction, true);
      deaf = () {
        listen(ready.nativeFunction, false); // the recorder never calls it after this returns
        ready.close();
      };
      await for (final (command, reason) in commands.cast<(String, int)>()) {
        if (command == 'approve') sender.approve();
        if (command == 'reject') sender.reject(reason);
        if (command == 'voice') sender.voice(reason);
        if (command == 'close') break;
      }
    } catch (e) {
      events.send((BridgeEvent.failed, "Sharing couldn't start on this PC ($e)."));
    }
    deaf?.call();
    await sender?.close();
    commands.close();
    calloc
      ..free(memory)
      ..free(said);
  }
}
