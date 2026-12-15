import 'dart:async';

/// Tells a prefetch it is no longer wanted (the finger moved on to scroll): it stops at its next step.
class PrefetchSignal {
  bool _cancelled = false;
  bool get cancelled => _cancelled;
}

/// Lookups started ahead of need (a finger pressing a video card), kept for a short time so the real open
/// joins the one already running, or takes its answer, instead of starting another. A small LRU: at most
/// [maxEntries], each good for [ttl] after it started.
class PrefetchCache<K, V> {
  PrefetchCache({
    this.ttl = const Duration(seconds: 45),
    this.maxEntries = 8,
    this.keep,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final Duration ttl;
  final int maxEntries;

  /// Whether a finished lookup's answer is worth keeping (e.g. not "nothing found"); null: every answer is.
  /// One that isn't is forgotten like a failed one, so the open looks again.
  final bool Function(V value)? keep;
  final DateTime Function() _now;

  // Insertion order = least recently used first.
  final _entries = <K, _Entry<V>>{};

  int get length => _entries.length;

  /// Starts [start] for [key] unless a fresh one is already there; either way, its future.
  Future<V> prefetch(K key, Future<V> Function(PrefetchSignal signal) start) {
    final known = _fresh(key);
    if (known != null) return known.future;
    final signal = PrefetchSignal();
    final entry = _Entry<V>(start(signal), signal, _now());
    _entries[key] = entry;
    entry.future.then<void>(
      (value) {
        entry.done = true;
        if (keep?.call(value) == false && identical(_entries[key], entry)) _entries.remove(key);
      },
      onError: (Object _) {
        entry.done = true;
        // A failed lookup isn't worth keeping: the open tries again.
        if (identical(_entries[key], entry)) _entries.remove(key);
      },
    );
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    return entry.future;
  }

  /// The real open: the fresh prefetch for [key], or null. A taken one is wanted: a later [cancel] leaves it be.
  Future<V>? take(K key) {
    final e = _fresh(key);
    if (e == null) return null;
    e.taken = true;
    return e.future;
  }

  /// Whether a fresh prefetch for [key] is there.
  bool has(K key) => _fresh(key) != null;

  /// The press didn't become a tap: a prefetch still running that nobody took is told to stop and forgotten.
  /// A finished one stays (its answer is still good for a tap a moment later).
  void cancel(K key) {
    final e = _entries[key];
    if (e == null || e.taken || e.done) return;
    e.signal._cancelled = true;
    _entries.remove(key);
  }

  void clear() => _entries.clear();

  _Entry<V>? _fresh(K key) {
    final e = _entries.remove(key);
    if (e == null) return null;
    if (_now().difference(e.at) >= ttl) return null;
    _entries[key] = e; // most recently used
    return e;
  }
}

class _Entry<V> {
  _Entry(this.future, this.signal, this.at);

  final Future<V> future;
  final PrefetchSignal signal;
  final DateTime at;
  bool done = false;
  bool taken = false;
}
