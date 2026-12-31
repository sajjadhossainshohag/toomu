import 'dart:convert';
import 'dart:typed_data';

import '../../core/utils/lan_http.dart';

/// Audio Bridge's language, inside one TLS connection from the phone to the PC (the phone's end is
/// `BridgeLink.kt`). The phone says hello (version, token, name), then [phoneAlive] every 2 s, its voice
/// ([phoneTalks] once the PC said [voice], [phoneSilent] at its end) and [phoneLeaves]; the PC answers with messages of a type, a 16-bit length and data.
abstract final class BridgeWire {
  static const int version = 2;

  // PC → phone.
  static const int accepted = 1; // 16 bytes to come back with (the code is for once), then the PC's name
  static const int refused = 2; // one of the reasons below
  static const int sound = 3; // 16-bit little-endian samples, stereo, 48 kHz
  static const int ping = 4; // nothing plays on the PC
  static const int ended = 5; // the PC stopped sharing
  static const int waiting = 6; // the PC asks its user
  static const int voice = 7; // it takes the phone's voice: one of the voice… below; an older phone ignores it

  static const int declined = 1, oldCode = 2, busy = 3, noSound = 4;

  static const int voiceFailed = 0, voiceReady = 1;

  /// The voice comes out of the output that is shared, which is silent for the phone meanwhile: it would hear
  /// itself, and that again.
  static const int voiceAlone = 2;

  // Phone → PC, after its hello.
  static const int phoneAlive = 2, phoneLeaves = 9;
  static const int phoneTalks = 3; // a 16-bit length, then 16-bit little-endian samples, mono, 48 kHz
  static const int phoneSilent = 4;

  static Uint8List message(int type, [List<int> data = const []]) => Uint8List(3 + data.length)
    ..[0] = type
    ..[1] = data.length >> 8
    ..[2] = data.length & 0xff
    ..setRange(3, 3 + data.length, data);
}

/// What the PC's QR code says: its addresses (the phone tries each: a PC can be on Wi-Fi and cable at once),
/// the fingerprint of its certificate and a token for one phone.
class AudioBridgeInvite {
  const AudioBridgeInvite(this.addresses, this.port, this.pin, this.token);

  final List<String> addresses;
  final int port;
  final Uint8List pin;
  final Uint8List token;

  static const _start = 'toomu';

  /// A code of another Toomu version: one side needs an update.
  static bool isOtherVersion(String text) =>
      RegExp('^$_start\\d+\\|').hasMatch(text.trim()) && !text.trim().startsWith('$_start${BridgeWire.version}|');

  static AudioBridgeInvite? parse(String text) {
    final fields = text.trim().split('|');
    if (text.length > 400 || fields.length != 5 || fields.first != '$_start${BridgeWire.version}') return null;
    final addresses = fields[1].split(',');
    final port = int.tryParse(fields[2]);
    if (!addresses.every(LanHttp.isLocal) || port == null || port < 1 || port > 65535) return null;
    try {
      final pin = base64Url.decode(base64.normalize(fields[3]));
      final token = base64Url.decode(base64.normalize(fields[4]));
      if (pin.length != 32 || token.length != 16) return null;
      return AudioBridgeInvite(addresses, port, pin, token);
    } on FormatException {
      return null;
    }
  }

  @override
  String toString() => [
        '$_start${BridgeWire.version}',
        addresses.join(','),
        port,
        base64Url.encode(pin).replaceAll('=', ''),
        base64Url.encode(token).replaceAll('=', ''),
      ].join('|');
}
