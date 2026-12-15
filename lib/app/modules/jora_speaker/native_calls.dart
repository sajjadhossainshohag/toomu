import 'dart:async';

/// The Jora Speaker player's calls into mpv, one at a time and in order.
///
/// A HONOR phone's mpv aborted (`ta_dbg_check_header`: memory used after it was freed) when a room was left
/// right after a song change, with its side filter failing: the filter's removal, the new song's load, reads
/// of the song's place 4 times a second and the room's stop all went to mpv at once. Here every call waits for
/// the one before, and a filter change (`af`) also waits until the song being opened is in: mpv rebuilds its
/// audio filters as a file loads.
class NativeCalls {
  Future<void> _tail = Future<void>.value();
  Future<void>? _loading;

  /// Runs [call] once every call before it is done (failed or not); its result or error is [call]'s.
  Future<T> run<T>(Future<T> Function() call) {
    final result = _tail.then((_) => call());
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  /// Loads a file: [call] (the load command) in turn, then waits for [loaded] outside the line, so a newer
  /// song can go in meanwhile (a link the host no longer serves can keep mpv waiting a long time).
  Future<void> load(Future<void> Function() call, Future<void> Function() loaded) {
    final done = run(call).then((_) => loaded());
    final quiet = done.then((_) {}, onError: (Object _) {});
    _loading = quiet;
    unawaited(quiet.then((_) {
      if (identical(_loading, quiet)) _loading = null;
    }));
    return done;
  }

  /// Runs [call] in turn once no song is loading (the newest one, when another started meanwhile).
  Future<T> afterLoad<T>(Future<T> Function() call) async {
    for (var l = _loading; l != null; l = _loading) {
      await l;
      if (identical(_loading, l)) break;
    }
    return run(call);
  }
}
