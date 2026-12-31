import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/modules/audio_bridge/audio_bridge_protocol.dart';
import 'package:toomu/app/modules/audio_bridge/audio_bridge_sender.dart';

/// The PC's side of Audio Bridge, walked through by phones over a real TLS connection to this computer.
void main() {
  late AudioBridgeSender pc;
  final events = <String>[];
  final phones = <_Phone>[];
  var recorded = Uint8List(0);
  final spoken = BytesBuilder();
  var networks = ['192.168.1.20'];

  Future<void> share({Duration approval = const Duration(seconds: 20), Duration silence = const Duration(seconds: 8), Duration pump = const Duration(milliseconds: 5)}) async {
    pc = await AudioBridgeSender.start(
      name: 'Desk',
      read: () {
        final now = recorded;
        recorded = Uint8List(0);
        return now;
      },
      play: spoken.add,
      emit: (event, value) => events.add(event == BridgeEvent.code && value.isNotEmpty ? value : '${event.name} $value'.trim()),
      addresses: () async => networks,
      approval: approval,
      silence: silence,
      pump: pump,
      addressCheck: const Duration(milliseconds: 100),
    );
    addTearDown(pc.close);
  }

  AudioBridgeInvite code() => AudioBridgeInvite.parse(events.lastWhere((e) => e.startsWith('toomu2|')))!;

  Future<_Phone> scan([AudioBridgeInvite? invite, String name = 'My phone']) async {
    final phone = await _Phone.connect(invite ?? code(), pc.port, name);
    phones.add(phone);
    return phone;
  }

  Future<void> until(bool Function() ok, String what) async {
    for (int i = 0; i < 300 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ok(), isTrue, reason: '$what; events $events');
  }

  setUp(() {
    events.clear();
    networks = ['192.168.1.20'];
    recorded = Uint8List(0);
    spoken.clear();
  });
  tearDown(() {
    for (final p in phones) {
      p.socket.destroy();
    }
    phones.clear();
  });

  test('a phone scans, the person allows it, and it gets the sound just as recorded', () async {
    await share();
    final phone = await scan();
    await until(() => events.last == 'asking My phone', 'the PC asks');
    await until(() => phone.heard.contains('6:'), 'the phone knows it has to wait');

    recorded = Uint8List.fromList([9, 9, 9, 9]); // from before anyone could hear it
    pc.approve();
    await until(() => phone.accepted, 'accepted');
    expect(events.last, 'sharing My phone');
    final sound = Uint8List.fromList(List.generate(70000, (i) => i % 251));
    recorded = sound;
    await until(() => phone.sound.length >= sound.length, 'the sound arrives');
    expect(phone.sound.takeBytes(), sound);
  });

  Uint8List talk(List<int> samples) =>
      Uint8List.fromList([BridgeWire.phoneTalks, samples.length >> 8, samples.length & 0xff, ...samples]);

  test("the phone's voice arrives whole, however the network cuts it up", () async {
    await share();
    final phone = await scan();
    phone.socket.add(talk([7, 7]));
    await until(() => events.last.startsWith('asking'), 'asked');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(spoken.isEmpty, isTrue, reason: 'nobody allowed it yet');
    pc.approve();
    await until(() => phone.heard.contains('7:\x01'), 'the phone may talk');

    // Samples that look like "alive", "leaves" and "silent".
    final voice = List.generate(960, (i) => [9, 2, 4, 3, 200][i % 5]);
    final said = [...talk(voice), BridgeWire.phoneAlive, ...talk(voice), ...talk([1, 2])];
    for (int at = 0; at < said.length; at += 313) {
      phone.socket.add(said.sublist(at, at + 313 > said.length ? said.length : at + 313));
      await phone.socket.flush();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await until(() => spoken.length >= 1922, 'the voice');
    expect(spoken.takeBytes(), [...voice, ...voice, 1, 2]);
    expect(events.where((e) => e.startsWith('voice')), ['voice on']);
    expect(events, isNot(contains('left My phone')));

    pc.voice(BridgeWire.voiceAlone);
    await until(() => phone.heard.contains('7:\x02'), 'told what became of it');
    phone.socket.add([BridgeWire.phoneSilent, ...talk([5, 6]), BridgeWire.phoneSilent]);
    await until(() => events.where((e) => e.startsWith('voice')).length == 4, 'off, on and off');
    expect(events.last, 'voice off');
  });

  test('a phone that is gone leaves no microphone on', () async {
    await share();
    final phone = await scan();
    await until(() => events.last.startsWith('asking'), 'asked');
    pc.approve();
    await until(() => phone.accepted, 'accepted');
    phone.socket.add(talk([1, 2]));
    await until(() => events.last == 'voice on', 'on');
    // Back over another network before the PC noticed.
    final again = await scan(phone.comeBack);
    await until(() => again.accepted, 'accepted again');
    expect(events.where((e) => e.startsWith('voice')), ['voice on', 'voice off']);
    again.socket.add(talk([3, 4]));
    await until(() => events.last == 'voice on', 'on again');
    again.socket.destroy();
    await until(() => events.contains('left My phone'), 'left');
    expect(events.where((e) => e.startsWith('voice')).last, 'voice off');
  });

  test("sound isn't held back by the PC's slow timers while Toomu is minimized", () async {
    await share(pump: const Duration(seconds: 30)); // Windows 11 slows them down; here they never come
    final phone = await scan();
    await until(() => events.last.startsWith('asking'), 'asked');
    pc.soundIsReady(); // nobody listens yet
    pc.approve();
    await until(() => phone.accepted, 'accepted');
    recorded = Uint8List.fromList([1, 2, 3, 4]);
    pc.soundIsReady();
    await until(() => phone.sound.isNotEmpty, 'the sound goes out as it is recorded');
    expect(phone.sound.takeBytes(), [1, 2, 3, 4]);
    phone.socket.destroy();
    await until(() => events.contains('left My phone'), 'left');
    pc.soundIsReady();
  });

  test('a PC that plays nothing keeps the phone connected, past an hour too', () async {
    await share();
    final phone = await scan();
    await until(() => events.last.startsWith('asking'), 'asked');
    pc.approve();
    await until(() => phone.heard.where((m) => m.startsWith('4:')).length >= 2, 'pings');
    // The first version counted 5 ms steps and hung up at 720,000 of them.
    expect(events.where((e) => e.startsWith('left')), isEmpty);
  });

  test('a Wi-Fi blip needs no new code and no second Allow', () async {
    await share();
    final first = await scan();
    await until(() => events.last.startsWith('asking'), 'asked');
    pc.approve();
    await until(() => first.accepted, 'accepted');

    // Back before the PC noticed that the old connection is dead.
    final again = await scan(first.comeBack);
    await until(() => again.accepted, 'accepted again');
    expect(events.skip(1), ['asking My phone', 'sharing My phone', 'sharing My phone'], reason: 'the recording goes on');
    recorded = Uint8List.fromList([1, 2, 3, 4]);
    await until(() => again.sound.isNotEmpty, 'the sound goes to the new connection');

    // And after it noticed.
    again.socket.destroy();
    await until(() => events.any((e) => e == 'left My phone'), 'left');
    final third = await scan(first.comeBack);
    await until(() => third.accepted, 'accepted a third time');
  });

  test('a phone that says nothing any more is let go', () async {
    await share(silence: const Duration(milliseconds: 600));
    final phone = await scan();
    await until(() => events.last.startsWith('asking'), 'asked');
    pc.approve();
    await until(() => events.contains('left My phone'), 'left');
    expect(events.last, startsWith('toomu2|'), reason: 'and a code is shown again');
    await until(() => phone.over, 'closed');
  });

  test('declining tells the phone and its code is over', () async {
    await share();
    final invite = code();
    final phone = await scan();
    await until(() => events.last.startsWith('asking'), 'asked');
    pc.reject();
    await until(() => phone.over, 'closed');
    expect(phone.heard.last, '2:\x01');
    expect(code().token, isNot(invite.token));

    final again = await scan(invite);
    await until(() => again.over, 'closed');
    expect(again.heard, ['2:\x02']);
    expect(events.where((e) => e.startsWith('asking')), hasLength(1));
  });

  test('nobody at the PC: the phone gets a no after a while', () async {
    await share(approval: const Duration(milliseconds: 300));
    final phone = await scan();
    await until(() => phone.over, 'closed');
    expect(phone.heard.last, '2:\x01');
  });

  test('a phone that gives up while the PC asks takes the question away', () async {
    await share();
    final phone = await scan();
    await until(() => events.last.startsWith('asking'), 'asked');
    phone.socket.destroy();
    await until(() => events.last.startsWith('toomu2|'), 'the code again');
    pc.approve(); // too late: nothing happens
    expect(events.last, startsWith('toomu2|'));
  });

  test('a photo of the used code lets no other phone in', () async {
    await share();
    await scan();
    await until(() => events.last.startsWith('asking'), 'asked');
    pc.approve();
    await until(() => events.last == 'sharing My phone', 'allowed');
    final other = await scan(null, 'Another');
    await until(() => other.over, 'closed');
    expect(other.heard, ['2:\x02'], reason: 'a photo of the code was for the first phone, once');
    expect(events.last, 'sharing My phone');
  });

  test('a phone that scans while the PC asks about another hears that it is taken', () async {
    await share();
    await scan();
    await until(() => events.last.startsWith('asking'), 'asked');
    final other = await scan(null, 'Another');
    await until(() => other.over, 'closed');
    expect(other.heard, ['2:\x03']);
    expect(events.last, 'asking My phone');
  });

  test('stopping tells the phone, so that it does not try to come back', () async {
    await share();
    final phone = await scan();
    await until(() => events.last.startsWith('asking'), 'asked');
    pc.approve();
    await until(() => phone.accepted, 'accepted');
    await pc.close();
    await until(() => phone.over, 'closed');
    expect(phone.heard.last, '5:');
  });

  test('the code follows the PC to another network', () async {
    networks = [];
    await share();
    expect(events, ['code'], reason: 'no network, no code');
    networks = ['192.168.137.1', '10.0.0.5'];
    await until(() => events.last.startsWith('toomu2|'), 'a code');
    expect(code().addresses, networks);
  });

  test('the wrong PC is not trusted', () async {
    await share();
    final invite = code();
    final other = AudioBridgeInvite(invite.addresses, invite.port, Uint8List(32), invite.token);
    await expectLater(_Phone.connect(other, pc.port, 'x'), throwsA(isA<HandshakeException>()));
  });
}

class _Phone {
  _Phone(this.socket, this.invite) {
    socket.listen(_hear, onDone: () => over = true, onError: (Object _) => over = true);
    socket.done.ignore();
  }

  static Future<_Phone> connect(AudioBridgeInvite invite, int port, String name) async {
    final socket = await SecureSocket.connect(
      InternetAddress.loopbackIPv4,
      port,
      onBadCertificate: (c) => base64.encode(sha256.convert(c.der).bytes) == base64.encode(invite.pin),
    );
    final said = utf8.encode(name);
    socket.add([BridgeWire.version, ...invite.token, said.length, ...said]);
    return _Phone(socket, invite);
  }

  final SecureSocket socket;
  final heard = <String>[];
  final sound = BytesBuilder();
  final AudioBridgeInvite invite;
  bool over = false, accepted = false;

  /// What the PC gave it to come back with.
  late AudioBridgeInvite comeBack;
  var _left = <int>[];

  void _hear(Uint8List data) {
    _left = [..._left, ...data];
    while (_left.length >= 3) {
      final length = _left[1] << 8 | _left[2];
      if (_left.length < 3 + length) return;
      final body = _left.sublist(3, 3 + length);
      if (_left[0] == BridgeWire.sound) {
        sound.add(body);
      } else if (_left[0] == BridgeWire.accepted) {
        accepted = true;
        expect(utf8.decode(body.sublist(16)), 'Desk');
        comeBack = AudioBridgeInvite(invite.addresses, invite.port, invite.pin, Uint8List.fromList(body.sublist(0, 16)));
      } else {
        heard.add('${_left[0]}:${utf8.decode(body)}');
      }
      _left = _left.sublist(3 + length);
    }
  }
}
