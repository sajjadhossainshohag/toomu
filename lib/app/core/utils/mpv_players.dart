import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:media_kit/media_kit.dart';

/// The mpv players of this process. They outlive the Flutter engine that made them: Android destroys the engine
/// when the app is closed (with audio_service's service) but can keep the process, and the next open runs new Dart
/// code beside the old players, which nothing disposed. FFmpeg's log goes to the first mpv player of a process,
/// and that one still calls its wake-up callback in the Dart that is gone: the next FFmpeg error (every
/// hardware-decoded video logs one as it opens) jumped into freed memory (SIGSEGV in libmpv under av_log).
/// So each player is noted in [file], and a new engine silences the ones it finds there before making its own.
class MpvPlayers {
  MpvPlayers(this.file, {String? process, void Function(int handle)? silence})
      : process = process ?? thisProcess(),
        silence = silence ?? silenceMpv;

  /// Android's, set at app start; null elsewhere (a Windows window ends with its process).
  static MpvPlayers? instance;

  /// The process on the first line, then one player's address on each.
  final File file;
  final String process;
  final void Function(int handle) silence;

  /// Silences the players an earlier engine of this process left behind; how many. Before any player is made.
  int silenceLeftovers() {
    final left = _read();
    _write(const {});
    left.forEach(silence);
    return left.length;
  }

  /// The app never disposes a player (media_kit frees it, so its address would have to be taken out first).
  void add(int handle) => _write({..._read(), handle});

  Future<void> track(Player player) async {
    final mpv = player.platform;
    if (mpv is NativePlayer) add(await mpv.handle);
  }

  /// Noted by this process: another one's addresses mean nothing here.
  Set<int> _read() {
    try {
      final lines = file.readAsLinesSync();
      if (lines.isEmpty || lines.first != process) return {};
      return {for (final l in lines.skip(1)) if (int.tryParse(l) case final int handle) handle};
    } on FileSystemException {
      return {};
    }
  }

  void _write(Set<int> handles) {
    try {
      file.writeAsStringSync([process, ...handles].join('\n'), flush: true);
    } on FileSystemException {
      // A full disk: the players just aren't noted.
    }
  }

  /// "pid started": the same only while this process lives (a pid alone is used again).
  static String thisProcess() {
    try {
      final stat = File('/proc/self/stat').readAsStringSync();
      // The fields after the name, which is in brackets and may hold spaces; the start time is the 20th of them.
      return '$pid ${stat.substring(stat.lastIndexOf(')') + 2).split(' ')[19]}';
    } catch (_) {
      return '$pid ${DateTime.now().microsecondsSinceEpoch}'; // matches nothing later: nothing is touched
    }
  }
}

/// Takes away [handle]'s ways back into Dart, then stops it. Not destroyed: media_kit found that crashes.
void silenceMpv(int handle) {
  final mpv = DynamicLibrary.open('libmpv.so');
  final ctx = Pointer<Void>.fromAddress(handle);
  mpv.lookupFunction<Void Function(Pointer<Void>, Pointer<Void>, Pointer<Void>),
      void Function(Pointer<Void>, Pointer<Void>, Pointer<Void>)>('mpv_set_wakeup_callback')(ctx, nullptr, nullptr);
  void text(String function, String argument) {
    final chars = argument.toNativeUtf8();
    mpv.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Utf8>), int Function(Pointer<Void>, Pointer<Utf8>)>(
        function)(ctx, chars);
    calloc.free(chars);
  }

  text('mpv_request_log_messages', 'no');
  text('mpv_command_string', 'quit');
}
