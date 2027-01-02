import 'dart:async';

/// Runs at most [atOnce] jobs at a time, the one asked for last first: after a fling through a long list, the
/// pictures on screen come before those of the rows scrolled past (all still come).
class NewestFirst {
  NewestFirst(this.atOnce);

  final int atOnce;

  /// Waiting jobs, the newest last.
  final _waiting = <Object, ({Future<dynamic> result, void Function() start})>{};
  var _running = 0;

  /// [job]'s result. A [key] still waiting is asked for once: asking again only moves it to the front.
  Future<T> run<T>(Object key, Future<T> Function() job) {
    final waiting = _waiting.remove(key);
    if (waiting != null) {
      _waiting[key] = waiting;
      return waiting.result as Future<T>;
    }
    final done = Completer<T>();
    _waiting[key] = (
      result: done.future,
      start: () async {
        try {
          done.complete(await job());
        } catch (e, s) {
          done.completeError(e, s);
        } finally {
          _running--;
          _next();
        }
      },
    );
    _next();
    return done.future;
  }

  /// Moves [key] to the front if it still waits.
  void again(Object key) {
    final waiting = _waiting.remove(key);
    if (waiting != null) _waiting[key] = waiting;
  }

  void _next() {
    while (_running < atOnce && _waiting.isNotEmpty) {
      _running++;
      _waiting.remove(_waiting.keys.last)!.start();
    }
  }
}
