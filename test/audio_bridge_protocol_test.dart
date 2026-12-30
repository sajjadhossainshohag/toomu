import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';
import 'package:toomu/app/modules/audio_bridge/audio_bridge_protocol.dart';
import 'package:toomu/app/modules/audio_bridge/audio_bridge_sender.dart';

void main() {
  test('pairing codes round trip and reject non-local addresses', () {
    final invite = AudioBridgeInvite(
      '192.168.1.20',
      43210,
      Uint8List(32),
      Uint8List(16),
    );
    expect(
      AudioBridgeInvite.parse(invite.toString()).toString(),
      invite.toString(),
    );
    expect(
      AudioBridgeInvite.parse(
        invite.toString().replaceFirst('192.168.1.20', '8.8.8.8'),
      ),
      isNull,
    );
    expect(
      AudioBridgeInvite.parse(invite.toString().replaceFirst('43210', '65536')),
      isNull,
    );
    expect(
      AudioBridgeInvite.parse('toomu1|192.168.1.20:43210|invalid|invalid'),
      isNull,
    );
  });

  test(
    'PCM packets have a network-order header and authenticate their data',
    () {
      final key = Uint8List(32);
      final session = Uint8List(8)..[0] = 42;
      final pcm = Uint8List(pcmBytes)..[0] = 71;
      final packet = sealAudioBridgePacket(
        key: key,
        session: session,
        sequence: 7,
        pcm: pcm,
      );
      final header = ByteData.sublistView(packet, 0, audioBridgeHeaderBytes);
      expect(packet.length, 997);
      expect(header.getUint32(11), 7);
      expect(header.getUint32(15), 7 * pcmFrames);
      expect(header.getUint16(19), pcmBytes);

      Uint8List open() =>
          (GCMBlockCipher(AESEngine())..init(
                false,
                AEADParameters(
                  KeyParameter(key),
                  128,
                  Uint8List.sublistView(packet, 3, 15),
                  Uint8List.sublistView(packet, 0, audioBridgeHeaderBytes),
                ),
              ))
              .process(Uint8List.sublistView(packet, audioBridgeHeaderBytes));

      expect(open(), pcm);
      packet[2] = 1;
      expect(open, throwsA(isA<InvalidCipherTextException>()));
    },
  );

  test(
    'the generated TLS identity matches the pin over a real handshake',
    () async {
      final identity = createAudioBridgeTlsIdentity();
      final server = await SecureServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
        identity.context,
      );
      addTearDown(server.close);
      final connections = server.listen((peer) async {
        peer.add([42]);
        await peer.flush();
        peer.destroy();
      }, onError: (Object _) {});
      addTearDown(connections.cancel);
      final socket = await SecureSocket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
        onBadCertificate: (cert) =>
            sha256.convert(cert.der).bytes.toString() ==
            identity.pin.toString(),
      );
      addTearDown(socket.destroy);
      expect(await socket.first, [42]);
      await expectLater(
        SecureSocket.connect(
          InternetAddress.loopbackIPv4,
          server.port,
          onBadCertificate: (_) => false,
        ),
        throwsA(isA<HandshakeException>()),
      );
    },
  );
}
