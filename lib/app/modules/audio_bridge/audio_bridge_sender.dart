import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart' show CryptoUtils, X509Utils;
import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:pointycastle/export.dart' show ECPrivateKey, ECPublicKey;

import '../../core/utils/lan_http.dart';
import 'audio_bridge_protocol.dart';

final _random = Random.secure();
Uint8List _randomBytes(int count) =>
    Uint8List.fromList(List.generate(count, (_) => _random.nextInt(256)));

({SecurityContext context, Uint8List pin}) createAudioBridgeTlsIdentity() {
  final keys = CryptoUtils.generateEcKeyPair();
  final privateKey = keys.privateKey as ECPrivateKey;
  final csr = X509Utils.generateEccCsrPem(
    {'CN': 'Toomu Audio Bridge'},
    privateKey,
    keys.publicKey as ECPublicKey,
  );
  final cert = X509Utils.generateSelfSignedCertificate(privateKey, csr, 1);
  final der = base64.decode(cert.replaceAll(RegExp(r'-----[^-]+-----|\s'), ''));
  final context = SecurityContext()
    ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2
    ..useCertificateChainBytes(utf8.encode(cert))
    ..usePrivateKeyBytes(
      utf8.encode(CryptoUtils.encodeEcPrivateKeyToPem(privateKey)),
    );
  return (context: context, pin: Uint8List.fromList(sha256.convert(der).bytes));
}

/// Invoked in an isolate so certificate creation, PCM reads, encryption and UDP stay off the UI thread.
Future<void> runAudioBridgeSender((String, SendPort) args) async {
  final (address, updates) = args;
  final commands = ReceivePort();
  updates.send(commands.sendPort);
  try {
    final identity = createAudioBridgeTlsIdentity();
    final read = DynamicLibrary.executable()
        .lookupFunction<
          UintPtr Function(Pointer<Uint8>, UintPtr),
          int Function(Pointer<Uint8>, int)
        >('ToomuAudioBridgeRead');
    final host = InternetAddress(address);
    final server = await SecureServerSocket.bind(host, 0, identity.context);
    try {
      final udp = await RawDatagramSocket.bind(host, 0);
      try {
        final sender = _Sender(updates, server, udp, read, identity.pin);
        try {
          sender.listen();
          await for (final command in commands) {
            if (command == 'close') break;
            if (command == 'approve') sender.approve();
            if (command == 'reject') sender.disconnect(reject: true);
          }
        } finally {
          sender.dispose();
        }
      } finally {
        udp.close();
      }
    } finally {
      await server.close();
    }
  } catch (_) {
    updates.send((
      'error',
      'Could not start sharing. Check the selected network and Windows sound output.',
    ));
  } finally {
    commands.close();
    updates.send(('closed', ''));
  }
}

class _Sender {
  _Sender(this.updates, this.server, this.udp, this.read, this.pin);

  final SendPort updates;
  final SecureServerSocket server;
  final RawDatagramSocket udp;
  final int Function(Pointer<Uint8>, int) read;
  final Uint8List pin;
  final bytes = calloc<Uint8>(pcmBytes);
  Uint8List token = _randomBytes(16);
  SecureSocket? peer;
  int port = 0;
  Timer? timer;
  Timer? deadline;
  StreamSubscription<SecureSocket>? listener;
  DateTime? lastAttempt;
  bool streaming = false;

  void _invite() => updates.send((
    'ready',
    AudioBridgeInvite(
      server.address.address,
      server.port,
      pin,
      token,
    ).toString(),
  ));

  void listen() {
    _invite();
    listener = server.listen(
      _accept,
      onError: (Object error) {
        if (error is HandshakeException) return;
        updates.send((
          'error',
          'The local sharing connection was interrupted. Start sharing again.',
        ));
      },
    );
  }

  void _accept(SecureSocket socket) {
    final now = DateTime.now();
    if (peer != null ||
        !LanHttp.isLocal(socket.remoteAddress.address) ||
        (lastAttempt != null &&
            now.difference(lastAttempt!) < const Duration(seconds: 1))) {
      socket.destroy();
      return;
    }
    lastAttempt = now;
    peer = socket;
    unawaited(
      socket.done.then<void>(
        (_) {},
        onError: (Object _) {
          if (peer == socket) disconnect();
        },
      ),
    );
    final hello = Uint8List(19);
    int received = 0;
    deadline = Timer(const Duration(seconds: 8), disconnect);
    socket.listen(
      (chunk) {
        if (peer != socket) return;
        if (streaming) {
          if (chunk.length > 16 || chunk.any((byte) => byte != 2)) {
            disconnect();
          } else {
            _heartbeat();
          }
          return;
        }
        if (chunk.length > hello.length - received) {
          disconnect();
          return;
        }
        hello.setRange(received, received + chunk.length, chunk);
        received += chunk.length;
        if (received != hello.length) return;
        int mismatch = hello[0] ^ 1;
        for (int i = 0; i < token.length; i++) {
          mismatch |= hello[i + 1] ^ token[i];
        }
        final proposedPort = ByteData.sublistView(hello).getUint16(17);
        if (mismatch != 0 || proposedPort == 0) {
          disconnect(reject: true);
          return;
        }
        port = proposedPort;
        deadline?.cancel();
        deadline = Timer(
          const Duration(seconds: 45),
          () => disconnect(reject: true),
        );
        updates.send(('pair', socket.remoteAddress.address));
      },
      onError: (Object _) {
        if (peer == socket) disconnect();
      },
      onDone: () {
        if (peer == socket) disconnect();
      },
    );
  }

  void _heartbeat() {
    deadline?.cancel();
    deadline = Timer(const Duration(seconds: 8), disconnect);
  }

  void approve() {
    final socket = peer;
    if (socket == null || port == 0 || streaming) return;
    streaming = true;
    final key = _randomBytes(32);
    final session = _randomBytes(8);
    final destination = socket.remoteAddress;
    socket.add([1, ...key, ...session]);
    _heartbeat();
    updates.send(('streaming', destination.address));
    final clock = Stopwatch()..start();
    int sequence = 0;
    timer = Timer.periodic(const Duration(milliseconds: 5), (_) {
      final due = clock.elapsedMicroseconds ~/ 5000;
      if (due >= 720000) {
        disconnect();
        return;
      }
      if (due - sequence > 4) sequence = due - 4;
      while (sequence < due) {
        final count = read(bytes, pcmFrames);
        final pcm = bytes.asTypedList(pcmBytes)
          ..fillRange(count * 4, pcmBytes, 0);
        final packet = sealAudioBridgePacket(
          key: key,
          session: session,
          sequence: sequence++,
          pcm: pcm,
        );
        try {
          udp.send(packet, destination, port);
        } on SocketException {
          disconnect();
          return;
        }
      }
    });
  }

  void disconnect({bool reject = false}) {
    timer?.cancel();
    deadline?.cancel();
    final socket = peer;
    final used = port != 0;
    peer = null;
    port = 0;
    streaming = false;
    if (socket != null) {
      if (reject) {
        socket.add([0]);
        unawaited(
          socket
              .flush()
              .timeout(const Duration(seconds: 1))
              .whenComplete(socket.destroy)
              .catchError((Object _) {}),
        );
      } else {
        socket.destroy();
      }
    }
    if (used) token = _randomBytes(16);
    _invite();
  }

  void dispose() {
    unawaited(listener?.cancel());
    disconnect();
    calloc.free(bytes);
  }
}
