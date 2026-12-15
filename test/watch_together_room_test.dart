import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/modules/watch_together/room.dart';

/// Watch together, nearby: a host phone's room and a guest's link to it, over real sockets on this machine.
void main() {
  Future<T> next<T>(Stream<T> s) => s.first.timeout(const Duration(seconds: 5));

  Future<(RoomHost, RoomGuest)> room() async {
    final host = RoomHost('HONOR ELI-AN00');
    final port = await host.start(port: 0);
    final guest = await RoomGuest.join('127.0.0.1', port, name: 'Redmi Note 13');
    addTearDown(() async {
      await guest.leave();
      await host.stop();
    });
    return (host, guest);
  }

  test('a friend who joins gets what plays and where, and the host sees who joined', () async {
    final (host, guest) = await room();
    while (host.guestNames.value.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(host.guestNames.value, ['Redmi Note 13']);
    final loads = next(guest.loads), states = next(guest.states);
    host.load(const WatchMedia.youtube('dQw4w9WgXcQ', 'A song'));
    host.sendState(PlayState(playing: true, position: const Duration(minutes: 1), at: DateTime.now().millisecondsSinceEpoch));
    expect((await loads).id, 'dQw4w9WgXcQ');
    final s = await states;
    expect(s.playing, isTrue);
    expect(guest.hostName.value, 'HONOR ELI-AN00');
  });

  test('a friend joining later still gets the video and position already playing', () async {
    final host = RoomHost('Host');
    final port = await host.start(port: 0);
    addTearDown(host.stop);
    host.load(const WatchMedia.youtube('abcdefghijk', 'Already on'));
    host.sendState(PlayState(playing: false, position: const Duration(seconds: 42), at: 0));
    final guest = await RoomGuest.join('127.0.0.1', port, name: 'Late');
    addTearDown(guest.leave);
    expect((await next(guest.loads)).id, 'abcdefghijk');
    expect((await next(guest.states)).position, const Duration(seconds: 42));
  });

  test("a friend's pause and seek reach the host as requests", () async {
    final (host, guest) = await room();
    final cmd = next(host.commands);
    guest.request(playing: false, position: const Duration(seconds: 90));
    final c = await cmd;
    expect(c.playing, isFalse);
    expect(c.position, const Duration(seconds: 90));
  });

  test("the host's downloaded movie streams to the friend, seekable (HTTP ranges)", () async {
    final dir = await Directory.systemTemp.createTemp('toomu_together_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/Movie.mkv')..writeAsBytesSync(List.generate(1000, (i) => i % 256));
    final (host, guest) = await room();
    final loads = next(guest.loads);
    host.load(const WatchMedia.file('', 'Movie'), filePath: file.path);
    final media = await loads;
    expect(media.path, startsWith(WatchTogether.mediaPath));

    final client = HttpClient();
    addTearDown(client.close);
    final req = await client.getUrl(Uri.parse(guest.fileUrl(media)));
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=100-199');
    final res = await req.close();
    final bytes = (await res.toList()).expand((b) => b).toList();
    expect(res.statusCode, HttpStatus.partialContent);
    expect(res.headers.value(HttpHeaders.contentRangeHeader), 'bytes 100-199/1000');
    expect(bytes, List.generate(100, (i) => (100 + i) % 256));

    // Only the room's current file, by its random link: nothing else on the phone.
    final other = await (await client.getUrl(Uri.parse('http://127.0.0.1:${host.port}${WatchTogether.mediaPath}guess'))).close();
    await other.drain<void>();
    expect(other.statusCode, HttpStatus.notFound);
  });

  test('friends are told when the host ends the room', () async {
    final host = RoomHost('Host');
    final port = await host.start(port: 0);
    final guest = await RoomGuest.join('127.0.0.1', port, name: 'Guest');
    await host.stop();
    await guest.ended.timeout(const Duration(seconds: 5));
  });

  test('friends are told the host ended the room, not that the connection was lost', () async {
    final host = RoomHost('Host');
    final port = await host.start(port: 0);
    final guest = await RoomGuest.join('127.0.0.1', port, name: 'Guest');
    await host.stop();
    await guest.ended.timeout(const Duration(seconds: 5));
    expect(guest.endReason, RoomEnd.host);
  });

  group('a Wi-Fi blip', () {
    setUp(() {
      final before = RoomGuest.reconnectDelays;
      RoomGuest.reconnectDelays = const [Duration(milliseconds: 50), Duration(milliseconds: 100), Duration(milliseconds: 200)];
      addTearDown(() => RoomGuest.reconnectDelays = before);
    });

    test("a friend's short Wi-Fi blip doesn't end the room: it gets back in as the same member, in step", () async {
      final host = RoomHost('Host', kind: RoomKind.speaker);
      final port = await host.start(port: 0);
      addTearDown(host.stop);
      final guest = await RoomGuest.join('127.0.0.1', port, name: 'Redmi', kind: RoomKind.speaker);
      addTearDown(guest.leave);
      while (host.members.value.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final id = host.members.value.single.id;
      host.load(const WatchMedia.youtube('abcdefghijk', 'Song'));
      host.sendState(const PlayState(playing: true, position: Duration(seconds: 5), at: 1000));
      await next(guest.states);
      final media = guest.media;
      var reloads = 0;
      final sub = guest.loads.skip(1).listen((_) => reloads++);
      addTearDown(sub.cancel);

      await host.dropLinks();
      while (host.members.value.isEmpty || guest.reconnecting.value) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(guest.endReason, isNull, reason: 'still in the room');
      expect(host.members.value.single.id, id, reason: 'the same member as before the blip');
      expect(guest.media, media);
      expect(reloads, 0, reason: 'the same song is not opened again');

      // Changes made after the blip reach it.
      final states = next(guest.states.skip(1));
      host.sendState(const PlayState(playing: false, position: Duration(seconds: 9), at: 2000));
      expect((await states).position, const Duration(seconds: 9));
    });

    test("a friend who can't get back in is told the connection was lost, not that the host ended the room",
        () async {
      final host = RoomHost('Host');
      final port = await host.start(port: 0);
      addTearDown(host.stop);
      final guest = await RoomGuest.join('127.0.0.1', port, name: 'Guest');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await host.vanish();
      await guest.ended.timeout(const Duration(seconds: 10));
      expect(guest.endReason, RoomEnd.lost);
      expect(roomEndedText(guest.endReason, 'Galaxy A54'), "Lost the connection to Galaxy A54's room.");
      expect(roomEndedText(RoomEnd.host, 'Galaxy A54'), 'Galaxy A54 ended the room.');
    });

    test('leaving the room on purpose does not try to get back in', () async {
      final host = RoomHost('Host');
      final port = await host.start(port: 0);
      addTearDown(host.stop);
      final guest = await RoomGuest.join('127.0.0.1', port, name: 'Guest');
      while (host.members.value.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await guest.leave();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(guest.endReason, RoomEnd.left);
      expect(host.members.value, isEmpty);
    });
  });

  test('rooms on the network are found by asking the addresses around', () async {
    final host = RoomHost('Living room TV phone');
    final port = await host.start(port: 0);
    addTearDown(host.stop);
    host.load(const WatchMedia.youtube('abcdefghijk', 'Cartoon'));
    final found = await RoomFinder.scan(hosts: ['127.0.0.1'], ports: [port]);
    expect(found.single.name, 'Living room TV phone');
    expect(found.single.title, 'Cartoon');
  });

  test('Jora Speaker rooms are listed apart from watch-together rooms', () async {
    final watch = RoomHost('Movie phone');
    final speaker = RoomHost('Party phone', kind: RoomKind.speaker);
    final ports = [await watch.start(port: 0), await speaker.start(port: 0)];
    addTearDown(watch.stop);
    addTearDown(speaker.stop);
    final videos = await RoomFinder.scan(hosts: ['127.0.0.1'], ports: ports, kind: RoomKind.watch);
    final songs = await RoomFinder.scan(hosts: ['127.0.0.1'], ports: ports, kind: RoomKind.speaker);
    expect(videos.single.name, 'Movie phone');
    expect(songs.single.name, 'Party phone');
    expect(songs.single.kind, RoomKind.speaker);
  });

  test('a phone looking for a video room is turned away by a speaker room', () async {
    final speaker = RoomHost('Party phone', kind: RoomKind.speaker);
    final port = await speaker.start(port: 0);
    addTearDown(speaker.stop);
    final guest = await RoomGuest.join('127.0.0.1', port, name: 'Movie fan');
    await guest.ended.timeout(const Duration(seconds: 5));
    expect(speaker.members.value, isEmpty);
  });

  test('the host can tell one friend something the others do not get, and hear back from it', () async {
    final host = RoomHost('Host', kind: RoomKind.speaker);
    final port = await host.start(port: 0);
    addTearDown(host.stop);
    final a = await RoomGuest.join('127.0.0.1', port, name: 'A', kind: RoomKind.speaker);
    final b = await RoomGuest.join('127.0.0.1', port, name: 'B', kind: RoomKind.speaker);
    addTearDown(a.leave);
    addTearDown(b.leave);
    while (host.members.value.length < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final idOfB = host.members.value.firstWhere((m) => m.name == 'B').id;
    final toB = next(b.messages);
    var aHeard = false;
    final sub = a.messages.listen((_) => aHeard = true);
    addTearDown(sub.cancel);
    host.send({'t': 'channel', 'ch': 'right'}, to: idOfB);
    expect((await toB)['ch'], 'right');
    expect(aHeard, isFalse);

    final fromB = next(host.messages);
    b.send({'t': 'report', 'err': 12});
    final m = await fromB;
    expect(m.from, idOfB);
    expect(m.message['err'], 12);
  });

  test("a friend's clock is ready after a few quick pings, and close to the host's", () async {
    final (host, guest) = await room();
    await guest.clockReady.timeout(const Duration(seconds: 2));
    // The same machine: the host's clock and the friend's are the same clock.
    expect((guest.hostNow() - RoomClock.now()).abs(), lessThan(5));
    expect(host.port, isNotNull);
  });

  test("a web page in a browser on the Wi-Fi can't join a room or reach it by a site's name", () async {
    final host = RoomHost('Host');
    final port = await host.start(port: 0);
    addTearDown(host.stop);
    host.load(const WatchMedia.youtube('abcdefghijk', 'Private evening'));
    // A browser's WebSocket says which page opened it: no web page may sit in the room (and steer the host).
    await expectLater(
      WebSocket.connect('ws://127.0.0.1:$port${WatchTogether.syncPath}', headers: {'origin': 'http://ads.example'}),
      throwsA(isA<WebSocketException>()),
    );
    // DNS rebinding: a web site's own name pointed at the phone's address.
    final client = HttpClient();
    addTearDown(client.close);
    final req = await client.getUrl(Uri.parse('http://127.0.0.1:$port${WatchTogether.roomPath}'));
    req.headers.host = 'ads.example';
    final res = await req.close();
    await res.drain<void>();
    expect(res.statusCode, HttpStatus.forbidden);
    // Toomu itself still finds and joins it.
    expect(await RoomFinder.scan(hosts: ['127.0.0.1'], ports: [port]), hasLength(1));
    final guest = await RoomGuest.join('127.0.0.1', port, name: 'Friend');
    addTearDown(guest.leave);
    expect((await next(guest.loads)).id, 'abcdefghijk');
  });

  test("the host's song streams to friends as audio", () async {
    final dir = await Directory.systemTemp.createTemp('toomu_speaker_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/Song.mp3')..writeAsBytesSync(List.filled(64, 1));
    final (host, guest) = await room();
    final loads = next(guest.loads);
    host.load(const WatchMedia.file('', 'Song'), filePath: file.path);
    final client = HttpClient();
    addTearDown(client.close);
    final res = await (await client.getUrl(Uri.parse(guest.fileUrl(await loads)))).close();
    await res.drain<void>();
    expect(res.headers.contentType?.mimeType, 'audio/mpeg');
  });

  group('sync rules', () {
    test('a guest far from the host jumps to it; a small difference is left alone', () {
      expect(SyncRules.correction(const Duration(seconds: 10), const Duration(seconds: 13)), const Duration(seconds: 13));
      expect(SyncRules.correction(const Duration(seconds: 10), const Duration(milliseconds: 10800)), isNull);
    });

    test("the host's position moves on while it plays, not while paused", () {
      const playing = PlayState(playing: true, position: Duration(seconds: 60), at: 1000);
      expect(playing.positionAt(4000), const Duration(seconds: 63));
      expect(const PlayState(playing: false, position: Duration(seconds: 60), at: 1000).positionAt(4000),
          const Duration(seconds: 60));
      expect(const PlayState(playing: true, position: Duration.zero, at: 0, rate: 2).positionAt(1000),
          const Duration(seconds: 2));
    });

    test('a seek is told from playing on', () {
      expect(
          SyncRules.isJump(
              before: const Duration(seconds: 10), after: const Duration(seconds: 11), elapsed: const Duration(seconds: 1), playing: true),
          isFalse);
      expect(
          SyncRules.isJump(
              before: const Duration(seconds: 10), after: const Duration(seconds: 40), elapsed: const Duration(seconds: 1), playing: true),
          isTrue);
      expect(
          SyncRules.isJump(
              before: const Duration(seconds: 10), after: const Duration(seconds: 13), elapsed: const Duration(seconds: 3), playing: false),
          isTrue);
    });

    test("the host's clock is worked out from a ping's round trip", () {
      // Sent at 1000 (guest clock), answered 5000 (host clock), back at 1100: host is ~3950 ms ahead.
      expect(SyncRules.clockOffset(sent: 1000, hostTime: 5000, received: 1100), 3950);
    });

    test('only addresses of home, office and hotspot networks are searched', () {
      expect(RoomFinder.isLocal('192.168.0.5'), isTrue);
      expect(RoomFinder.isLocal('10.12.0.3'), isTrue);
      expect(RoomFinder.isLocal('172.20.10.2'), isTrue);
      expect(RoomFinder.isLocal('100.64.1.2'), isFalse); // mobile carrier NAT
      expect(RoomFinder.neighbours('192.168.43.17'), hasLength(253));
      expect(RoomFinder.neighbours('192.168.43.17'), isNot(contains('192.168.43.17')));
    });
  });
}
