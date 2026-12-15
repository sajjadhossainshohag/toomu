import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

/// The small HTTP server pieces shared by Toomu's servers on the Wi-Fi: watch together's room
/// (modules/watch_together/room.dart) and TV Link's page for a TV's browser (modules/tv_link/tv_server.dart).
abstract final class LanHttp {
  /// A server on the first free port of [ports] (or [port], for tests: 0 = any), on every IPv4 address.
  static Future<HttpServer> bind(
    List<int> ports,
    void Function(HttpRequest req) handle, {
    int? port,
    String tag = 'LAN',
  }) async {
    Object? last;
    for (final p in port == null ? ports : [port]) {
      try {
        final server = await HttpServer.bind(InternetAddress.anyIPv4, p);
        server.listen(handle, onError: (Object e) => debugPrint('[$tag] server: $e'));
        return server;
      } on SocketException catch (e) {
        last = e;
      }
    }
    throw last ?? StateError('no port');
  }

  /// [bytes] random bytes as hex: the part of a link nobody can guess.
  static String token([int bytes = 16]) {
    final r = Random.secure();
    return List.generate(bytes, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  /// A link may be closing (a friend leaving, the TV turned off): that is no error.
  static void send(WebSocket ws, String text) {
    try {
      if (ws.closeCode == null) ws.add(text);
    } catch (_) {}
  }

  /// A JSON object from a WebSocket message or request body; null for anything else.
  static Map? decode(Object? data) {
    if (data is! String) return null;
    try {
      final m = jsonDecode(data);
      return m is Map ? m : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> notFound(HttpRequest req, [int status = HttpStatus.notFound]) async {
    req.response.statusCode = status;
    await req.response.close();
  }

  /// `Range` header → (start, end, is-partial) of a [total]-byte file; null when unsatisfiable.
  static (int, int, bool)? parseRange(String? header, int total) {
    final m = header == null ? null : RegExp(r'^\s*bytes=(\d*)-(\d*)').firstMatch(header);
    if (m == null || (m[1]!.isEmpty && m[2]!.isEmpty)) return (0, total - 1, false);
    // Digits past what an int holds (anyone on the network can send them) mean "beyond the end".
    int number(String digits) => int.tryParse(digits) ?? (1 << 62);
    int start, end = total - 1;
    if (m[1]!.isEmpty) {
      start = max(0, total - number(m[2]!)); // last N bytes
    } else {
      start = number(m[1]!);
      if (m[2]!.isNotEmpty) end = min(number(m[2]!), total - 1);
    }
    if (start >= total || start > end) return null;
    return (start, end, true);
  }

  /// [file] with HTTP ranges: players read it piece by piece and seek in it.
  static Future<void> serveFile(HttpRequest req, File file) async {
    final res = req.response;
    final length = await file.length();
    res.headers
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..contentType = contentType(file.path);
    final range = parseRange(req.headers.value(HttpHeaders.rangeHeader), length);
    if (range == null) {
      res
        ..statusCode = HttpStatus.requestedRangeNotSatisfiable
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$length');
      await res.close();
      return;
    }
    final (start, end, partial) = range;
    if (partial) {
      res
        ..statusCode = HttpStatus.partialContent
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$length');
    }
    res.contentLength = end - start + 1;
    if (req.method == 'HEAD' || length == 0) {
      await res.close();
      return;
    }
    await res.addStream(file.openRead(start, end + 1));
    await res.close();
  }

  /// Passes [req] (with its range) on to [upstream] and its answer back: a TV's browser reads a YouTube
  /// video through the phone's stream proxy this way.
  static Future<void> relay(
    HttpRequest req,
    Uri upstream, {
    Map<String, String> headers = const {},
    required HttpClient client,
  }) async {
    final res = req.response;
    final out = await client.openUrl(req.method == 'HEAD' ? 'HEAD' : 'GET', upstream);
    headers.forEach((name, value) {
      final n = name.toLowerCase();
      if (n != 'range' && n != 'host' && n != 'accept-encoding') out.headers.set(name, value);
    });
    out.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    final range = req.headers.value(HttpHeaders.rangeHeader);
    if (range != null) out.headers.set(HttpHeaders.rangeHeader, range);
    final up = await out.close();
    res.statusCode = up.statusCode;
    for (final h in [HttpHeaders.contentTypeHeader, HttpHeaders.contentRangeHeader, HttpHeaders.acceptRangesHeader]) {
      final v = up.headers.value(h);
      if (v != null) res.headers.set(h, v);
    }
    if (up.contentLength >= 0) res.contentLength = up.contentLength;
    // The TV seeking hangs up mid-file: that cancels the upstream read too.
    await res.addStream(up);
    await res.close();
  }

  static ContentType contentType(String path) {
    final ext = path.split('.').last.toLowerCase();
    return switch (ext) {
      'mp4' || 'm4v' => ContentType('video', 'mp4'),
      'mkv' => ContentType('video', 'x-matroska'),
      'webm' => ContentType('video', 'webm'),
      'mov' => ContentType('video', 'quicktime'),
      'avi' => ContentType('video', 'x-msvideo'),
      'ts' => ContentType('video', 'mp2t'),
      '3gp' => ContentType('video', '3gpp'),
      'mp3' => ContentType('audio', 'mpeg'),
      'm4a' || 'aac' => ContentType('audio', 'mp4'),
      'flac' => ContentType('audio', 'flac'),
      'ogg' || 'oga' || 'opus' => ContentType('audio', 'ogg'),
      'wav' => ContentType('audio', 'wav'),
      'vtt' => ContentType('text', 'vtt', charset: 'utf-8'),
      _ => ContentType.binary,
    };
  }

  /// Private (home, office, hotspot) addresses: 10.x, 172.16-31.x, 192.168.x.
  static bool isLocal(String a) {
    final p = a.split('.').map(int.tryParse).toList();
    if (p.length != 4 || p.contains(null)) return false;
    return p[0] == 10 || (p[0] == 172 && p[1]! >= 16 && p[1]! <= 31) || (p[0] == 192 && p[1] == 168);
  }

  /// A request from this network (or this device): not from the internet.
  static bool fromLan(HttpRequest req) {
    final remote = req.connectionInfo?.remoteAddress;
    if (remote == null) return false;
    return remote.isLoopback || remote.isLinkLocal || isLocal(remote.address);
  }

  /// The browser asked for this server by its address (an IP, or localhost), not by a web site's name: a page
  /// on the internet can point its own name at a phone's address (DNS rebinding) to read what it serves.
  static bool hostIsAddress(HttpRequest req) {
    final host = req.headers.value(HttpHeaders.hostHeader);
    if (host == null) return false;
    var name = host.trim().toLowerCase();
    if (name.startsWith('[')) return name.contains(']'); // an IPv6 literal
    final colon = name.lastIndexOf(':');
    if (colon >= 0) name = name.substring(0, colon);
    return name == 'localhost' || InternetAddress.tryParse(name) != null;
  }

  /// This device's own addresses on local networks (Wi-Fi, hotspot), Wi-Fi and hotspot first: mobile data
  /// can have a private address too, and no TV or friend is there.
  static Future<List<String>> ownAddresses() async {
    final out = <(int, String)>[];
    try {
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        for (final a in i.addresses) {
          if (isLocal(a.address)) out.add((interfaceRank(i.name), a.address));
        }
      }
    } catch (_) {}
    out.sort((a, b) => a.$1.compareTo(b.$1));
    return [for (final (_, a) in out) a];
  }

  /// Wi-Fi and hotspot first (0), then other networks (1), mobile data, VPNs and a PC's virtual machine and
  /// container networks (WSL, Hyper-V, VirtualBox, VMware, Docker: private addresses no TV can reach) last (2).
  @visibleForTesting
  static int interfaceRank(String name) {
    final n = name.toLowerCase();
    if (n.startsWith('vethernet') || n.contains('virtualbox') || n.contains('vmware') || n.startsWith('vmnet') ||
        n.startsWith('docker') || n.startsWith('br-') || n.startsWith('virbr') || n.startsWith('veth')) {
      return 2;
    }
    if (n.startsWith('wlan') || n.startsWith('swlan') || n.startsWith('ap') || n.startsWith('wi-fi') || n.startsWith('wifi')) {
      return 0;
    }
    if (n.startsWith('rmnet') || n.startsWith('ccmni') || n.startsWith('pdp') || n.startsWith('v4-') ||
        n.startsWith('tun') || n.startsWith('ppp') || n.startsWith('clat') || n.startsWith('dummy')) {
      return 2;
    }
    return 1;
  }
}
