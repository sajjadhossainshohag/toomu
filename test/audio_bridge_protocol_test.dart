import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/modules/audio_bridge/audio_bridge_protocol.dart';

void main() {
  final pin = Uint8List.fromList(List.generate(32, (i) => 255 - i));
  final token = Uint8List.fromList(List.generate(16, (i) => i * 7));

  test('a code says where the PC is on each of its networks', () {
    final text = AudioBridgeInvite(['192.168.1.20', '10.0.0.5'], 50123, pin, token).toString();
    final read = AudioBridgeInvite.parse(' $text\n')!;
    expect(read.addresses, ['192.168.1.20', '10.0.0.5']);
    expect(read.port, 50123);
    expect(read.pin, pin);
    expect(read.token, token);
    expect(text.length, lessThan(110), reason: 'a dense code is hard to scan');
  });

  test('anything else is no code', () {
    final good = AudioBridgeInvite(['192.168.1.20'], 50123, pin, token).toString();
    for (final bad in [
      '',
      'https://example.com',
      good.replaceFirst('192.168.1.20', '8.8.8.8'), // not on this network
      good.replaceFirst('192.168.1.20', 'pc.example.com'),
      good.replaceFirst('50123', '0'),
      good.replaceFirst('50123', '70000'),
      good.substring(0, good.length - 3),
      '$good|x',
    ]) {
      expect(AudioBridgeInvite.parse(bad), isNull, reason: bad);
    }
  });

  test('a code of another Toomu version is told apart from a wrong code', () {
    expect(AudioBridgeInvite.isOtherVersion('toomu1|192.168.1.20:50000|a|b'), isTrue);
    expect(AudioBridgeInvite.isOtherVersion(AudioBridgeInvite(['10.0.0.1'], 1, pin, token).toString()), isFalse);
    expect(AudioBridgeInvite.isOtherVersion('https://example.com'), isFalse);
  });
}
