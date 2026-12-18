import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../core/utils/device_profile.dart';
import '../core/utils/frame_stats.dart';
import '../core/utils/open_files.dart';
import 'settings_service.dart';
import 'storage_service.dart';

/// In-app log of the last few hundred diagnostic lines. Some phones (Honor,
/// Huawei…) hide app logs from `adb logcat`, so failures are recorded here
/// and shown in Settings → Diagnostics with a Copy button.
///
/// Captures everything passed to [debugPrint] (all `[yt-dlp]`, `[Download]`,
/// `[YouTube]`… lines) by wrapping it once at startup.
class DiagnosticsService extends GetxService {
  static DiagnosticsService get to => Get.find();

  static const key = 'diagnostics_log';
  static const _max = 300;

  final _storage = StorageService.logs;
  final lines = <String>[].obs;
  Timer? _saveTimer;

  DiagnosticsService init() {
    lines.assignAll((_storage.read<List>(key) ?? const []).cast<String>());
    final original = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      original(message, wrapWidth: wrapWidth);
      if (message != null) add(message);
    };
    // Which build is running (set by tool/build_release.sh).
    const build = String.fromEnvironment('TOOMU_BUILD', defaultValue: 'dev build');
    add('— app started ($build) —');
    final i = DeviceProfile.android;
    if (i != null) {
      add('device: ${i.manufacturer} ${i.model}, Android ${i.version.release} '
          '(SDK ${i.version.sdkInt}), ${i.supportedAbis.join('/')}, '
          '${i.physicalRamSize} MB RAM${DeviceProfile.lowEnd ? ' (low-end mode)' : ''}');
      unawaited(logExits());
      // How many files the app may open: a video leaking one per frame (Flutter's texture fences) hits it.
      final files = OpenFiles.limitsLine();
      if (files != null) add('[Files] $files');
    }
    // "[Display] 120 Hz", then "[Perf] …" frame times every 10 minutes while shown and when hidden.
    FrameStatsLog.start();
    return this;
  }

  static const _channel = MethodChannel('toomu/diagnostics');
  static const _exitsSeenKey = 'diagnostics_exits_seen';

  /// Set (to when it started) while a video plays decoded by the phone's hardware decoder, removed when it
  /// stops, pauses, turns its picture off or ends: a run that died with it still set died during such playback.
  static const hardwareVideoKey = 'diagnostics_hw_video';

  /// Set beside [hardwareVideoKey] while the playing video is drawn zero-copy (`vo=mediacodec_embed`): a crash
  /// then turns zero-copy off for that system build, not hardware decoding.
  static const hardwareVideoModeKey = 'diagnostics_hw_video_mode';
  static const zeroCopyMode = 'zero-copy';

  /// Called by the video session whenever hardware-decoded playback starts or stops ([zeroCopy]: drawn straight
  /// into the video surface); writes only on a change.
  static void hardwareVideo(bool on, {bool zeroCopy = false}) {
    if (!Get.isRegistered<StorageService>(tag: StorageService.logsBox)) return;
    final box = StorageService.logs;
    final since = box.read<int>(hardwareVideoKey);
    final mode = box.read<String>(hardwareVideoModeKey);
    if (on && since == null) {
      box.write(hardwareVideoKey, DateTime.now().millisecondsSinceEpoch);
    } else if (!on && since != null) {
      box.remove(hardwareVideoKey);
    }
    final wantMode = on && zeroCopy ? zeroCopyMode : null;
    if (wantMode != mode) wantMode == null ? box.remove(hardwareVideoModeKey) : box.write(hardwareVideoModeKey, wantMode);
  }

  /// What an exit is put down to: a zero-copy video ([zeroCopy] marker set since [videoSince]): any native crash or
  /// abort meanwhile, the decoder's own included, turns zero-copy off on that build (back to the copy, which ran
  /// fine); otherwise the decoder rules below ([decoderCrash], [crashDuringVideo]).
  @visibleForTesting
  static CrashBlame blame(Map e, {int? videoSince, bool zeroCopy = false}) {
    final during = videoSince != null && (e['time'] as int) >= videoSince;
    if (during && zeroCopy && (decoderCrash(e) || _crashed(e))) return CrashBlame.zeroCopy;
    if (decoderCrash(e) || (during && crashDuringVideo(e))) return CrashBlame.decoder;
    return CrashBlame.none;
  }

  @visibleForTesting
  Future<void> logExits() async {
    try {
      final since = _storage.read<int>(_exitsSeenKey) ?? 0;
      // Read once: from now on it belongs to this run.
      final videoSince = _storage.read<int>(hardwareVideoKey);
      if (videoSince != null) await _storage.remove(hardwareVideoKey);
      final mode = _storage.read<String>(hardwareVideoModeKey);
      if (mode != null) await _storage.remove(hardwareVideoModeKey);
      final zeroCopy = mode == zeroCopyMode;
      final records = (await _channel.invokeListMethod<Map>('exitsSince', {'since': since})) ?? const [];
      final exits = mergeByProcess(records);
      for (final e in exits.reversed) {
        add(exitLine(e));
      }
      final blames = [for (final e in exits) blame(e, videoSince: videoSince, zeroCopy: zeroCopy)];
      if (blames.contains(CrashBlame.zeroCopy) && Get.isRegistered<SettingsService>()) {
        final settings = SettingsService.to;
        if (!settings.zeroCopyCrashed) {
          settings.noteZeroCopyCrash();
          add('[Video] zero-copy picture crashed: back to copy mode on this Android version');
        }
      }
      final blamed = [
        for (var i = 0; i < exits.length; i++)
          if (blames[i] == CrashBlame.decoder) exits[i],
      ].firstOrNull;
      if (blamed != null && Get.isRegistered<SettingsService>()) {
        final settings = SettingsService.to;
        if (settings.hardwareDecoding) {
          settings.noteDecoderCrash(
            reason: decoderCrash(blamed) ? 'decoder crash' : 'crash while hardware video played',
            details: exitLine(blamed),
          );
          add('[Video] the phone\'s video decoder crashed the app: software decoding on this Android version '
              '(hardware again after a system update)');
        }
      }
      if (records.isNotEmpty) {
        await _storage.write(_exitsSeenKey, records.map((e) => e['time'] as int).reduce(max));
      }
    } catch (e) {
      add('[Exit] unknown: $e');
    }
  }

  static Future<String> heatNow() async {
    try {
      return heat(await _channel.invokeMethod<int>('thermal') ?? -1);
    } catch (_) {
      return heat(-1);
    }
  }

  // Android's ApplicationExitInfo reason codes.
  static const _reasons = {
    1: 'the app closed itself',
    2: 'stopped by a signal',
    3: 'out of memory (killed by Android)',
    4: 'crash',
    5: 'native crash',
    6: 'froze (not responding)',
    7: 'failed to start',
    9: 'too much CPU or battery (killed by Android)',
    10: 'closed by the user',
    11: 'stopped by the user',
    12: 'a part it needs died',
    13: 'ended by Android',
    14: 'frozen by Android',
    16: 'updated',
  };

  static const _signals = {6: 'SIGABRT', 7: 'SIGBUS', 9: 'SIGKILL', 11: 'SIGSEGV'};

  /// A native crash inside Android's own video decoder (MediaCodec, its stagefright or Codec2 libraries): a
  /// phone bug Toomu can't fix, only avoid by decoding on the CPU. Seen on a HONOR ELI-AN00 (Android 16) after
  /// 20-85 minutes of a long 1080p movie.
  static bool decoderCrash(Map e) {
    final trace = e['trace'] as String? ?? '';
    return e['reason'] == 5 && RegExp(r'MediaCodec|libstagefright|libcodec2|CCodec').hasMatch(trace);
  }

  /// A crash (native, or killed by an abort / bad memory access) while hardware-decoded video played, with no
  /// tombstone or one that doesn't point at another part (the player's own libmpv, Flutter, the app's code):
  /// counted as the decoder's. Seen on a HONOR ELI-AN00 (Android 17): SIGABRT mid-movie with no readable
  /// tombstone, the same movie's next crash plainly inside MediaCodec.
  static bool crashDuringVideo(Map e) {
    if (!_crashed(e)) return false;
    final trace = e['trace'] as String? ?? '';
    return !RegExp(r'libmpv|libflutter|libapp\.so|libmediakit|ta\.c|talloc').hasMatch(trace);
  }

  /// A native crash, or killed by an abort / bad memory access.
  static bool _crashed(Map e) {
    final reason = e['reason'];
    final status = e['status'] as int? ?? 0;
    return reason == 5 || (reason == 2 && const {6, 7, 11}.contains(status));
  }

  /// One record per process: some phones (HONOR, Android 17) report one crash twice, as "stopped by a signal"
  /// (SIGABRT, in front, its real memory) and as "native crash" (signal 0, in background, after it was torn
  /// down). Kept: the native crash with the signal, the frontmost importance, the most memory, any tombstone.
  @visibleForTesting
  static List<Map> mergeByProcess(List<Map> records) {
    final out = <Map>[];
    final byPid = <int, int>{};
    for (final r in records) {
      final pid = r['pid'] as int? ?? 0;
      final at = pid == 0 ? null : byPid[pid];
      if (at == null) {
        if (pid != 0) byPid[pid] = out.length;
        out.add(r);
        continue;
      }
      final a = out[at];
      int status(Map m) => m['status'] as int? ?? 0;
      String? text(String k) => [a[k], r[k]].whereType<String>().where((s) => s.isNotEmpty).firstOrNull;
      out[at] = {
        ...a,
        'time': min(a['time'] as int, r['time'] as int),
        'reason': a['reason'] == 5 || r['reason'] == 5 ? 5 : a['reason'],
        'status': status(a) != 0 ? status(a) : status(r),
        'importance': min(a['importance'] as int? ?? 1000, r['importance'] as int? ?? 1000),
        'rssKb': max(a['rssKb'] as int? ?? 0, r['rssKb'] as int? ?? 0),
        'description': text('description'),
        'trace': text('trace'),
      };
    }
    return out;
  }

  static String exitLine(Map e) {
    final at = DateTime.fromMillisecondsSinceEpoch(e['time'] as int);
    String two(int n) => n.toString().padLeft(2, '0');
    final reason = e['reason'] as int;
    final status = e['status'] as int? ?? 0;
    final signal = reason == 5 || reason == 2 ? ' (signal $status${_signals[status] == null ? '' : ', ${_signals[status]}'})' : '';
    // ActivityManager importance: 100 = foreground, up to 300 = visible/service, more = background.
    final where = (e['importance'] as int? ?? 1000) <= 200 ? 'in front' : 'in background';
    final mb = ((e['rssKb'] as int? ?? 0) / 1024).round();
    final description = e['description'] as String?;
    // Android 12+: where a native crash happened (its tombstone's crashing thread), else nothing to go on.
    final trace = e['trace'] as String?;
    return '[Exit] last run ended ${two(at.month)}-${two(at.day)} ${two(at.hour)}:${two(at.minute)}:${two(at.second)}: '
        '${_reasons[reason] ?? 'reason $reason'}$signal, $where, $mb MB'
        '${description == null || description.isEmpty ? '' : ' — $description'}'
        '${trace == null || trace.isEmpty ? '' : ' — $trace'}';
  }

  static String heat(int status) => switch (status) {
    0 => 'normal',
    1 => 'warm (light)',
    2 => 'hot (moderate)',
    3 => 'very hot (severe, slowed down)',
    >= 4 => 'critical (heavily slowed down)',
    _ => 'unknown',
  };

  void add(String message) {
    final now = DateTime.now();
    final time = '${now.month}-${now.day} '
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}';
    for (final line in message.split('\n')) {
      if (line.trim().isEmpty) continue;
      lines.add('$time $line');
    }
    if (lines.length > _max) lines.removeRange(0, lines.length - _max);
    // Short: a crash or a kill right after a line would otherwise lose it (seen: a video opening, then nothing).
    _saveTimer ??= Timer(const Duration(milliseconds: 500), () {
      _saveTimer = null;
      _storage.write(key, lines.toList());
    });
  }

  String get text => lines.join('\n');

  void clear() {
    lines.clear();
    _storage.remove(key);
  }
}

/// What a crash of the last run is put down to ([DiagnosticsService.blame]).
enum CrashBlame { none, zeroCopy, decoder }
