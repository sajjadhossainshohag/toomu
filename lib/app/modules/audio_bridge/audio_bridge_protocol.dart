import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import '../../core/utils/lan_http.dart';

const pcmFrames = 240;
const pcmBytes = pcmFrames * 4;
const audioBridgeHeaderBytes = 21;

/// The pairing token and TLS certificate pin travel out of band with the local address.
class AudioBridgeInvite {
  const AudioBridgeInvite(this.address, this.port, this.pin, this.token);

  final String address;
  final int port;
  final Uint8List pin;
  final Uint8List token;

  static AudioBridgeInvite? parse(String text) {
    if (text.length > 140) return null;
    final fields = text.trim().split('|');
    if (fields.length != 4 || fields.first != 'toomu1') return null;
    final host = fields[1].split(':');
    if (host.length != 2 ||
        InternetAddress.tryParse(host.first) == null ||
        !LanHttp.isLocal(host.first)) {
      return null;
    }
    final port = int.tryParse(host.last);
    if (port == null || port < 1 || port > 65535) return null;
    try {
      final pin = base64Url.decode(fields[2]);
      final token = base64Url.decode(fields[3]);
      if (pin.length != 32 || token.length != 16) return null;
      return AudioBridgeInvite(host.first, port, pin, token);
    } on FormatException {
      return null;
    }
  }

  @override
  String toString() =>
      'toomu1|$address:$port|${base64Url.encode(pin)}|${base64Url.encode(token)}';
}

Uint8List sealAudioBridgePacket({
  required Uint8List key,
  required Uint8List session,
  required int sequence,
  required Uint8List pcm,
}) {
  final packet = Uint8List(audioBridgeHeaderBytes + pcmBytes + 16);
  final header = Uint8List.sublistView(packet, 0, audioBridgeHeaderBytes);
  ByteData.sublistView(header)
    ..setUint8(0, 1)
    ..setUint8(1, 1)
    ..setUint32(11, sequence)
    ..setUint32(15, (sequence * pcmFrames) & 0xffffffff)
    ..setUint16(19, pcmBytes);
  header.setRange(3, 11, session);
  final nonce = Uint8List.sublistView(header, 3, 15);
  final cipher = GCMBlockCipher(AESEngine())
    ..init(true, AEADParameters(KeyParameter(key), 128, nonce, header));
  final sealed = cipher.process(pcm);
  packet.setRange(audioBridgeHeaderBytes, packet.length, sealed);
  return packet;
}
