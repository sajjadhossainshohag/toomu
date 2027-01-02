import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';

import '../modules/browser/browsing_data.dart';
import 'storage_service.dart';

/// The browser's history, bookmarks and open tabs, kept on disk.
///
/// History has a box of its own, read the first time the browser needs it:
/// GetStorage rewrites a whole box on every write, so saving the open tabs
/// (after every page) mustn't rewrite thousands of visits too, and the app
/// mustn't read them at start-up when the browser isn't opened.
class BrowserStore extends GetxService {
  BrowserStore([StorageService? store, Future<StorageService> Function()? openHistory])
    : _store = store ?? StorageService.browser,
      _openHistory = openHistory ?? _historyBox;

  static BrowserStore get to => Get.find();

  final StorageService _store;
  final Future<StorageService> Function() _openHistory;
  StorageService? _historyStore;
  Future<void>? _historyLoading;

  static const _historyKey = 'history';
  static const _bookmarksKey = 'bookmarks';

  /// The newest visits, in the small box: writing thousands of visits again after each page took the UI thread
  /// tens of milliseconds on a phone, just as the page is being scrolled. They go into the long list [_recentCap]
  /// at a time. [_savedAtKey] is the long list's stamp: recent visits that carry another one are left over from
  /// before it was last written, and already in it (or removed since).
  static const _recentKey = 'recent_visits';
  static const _savedAtKey = 'saved_at';
  static const _recentCap = 100;

  /// How many of the newest visits aren't in the long list as they are now.
  int _unsaved = 0;

  /// The oldest of those took the row of the long list's newest visit (opened again, or its title came in).
  bool _tookRow = false;
  bool _saveAll = false;
  static const _tabsKey = 'tabs';

  static Future<StorageService> _historyBox() async {
    await GetStorage.init(StorageService.historyBox);
    return StorageService(GetStorage(StorageService.historyBox));
  }

  /// Empty until [loadHistory] has read it; visits made meanwhile are kept.
  BrowsingHistory history = BrowsingHistory();
  late final Bookmarks bookmarks = Bookmarks(_visits(_store, _bookmarksKey));

  /// Reads the history once (the browser starts this when it opens). A
  /// failed read (I/O) is tried again next time instead of leaving history
  /// off for the rest of the session.
  Future<void> loadHistory() => _historyLoading ??= _loadHistory().catchError((Object e) {
    _historyLoading = null;
    throw e;
  });

  Future<void> _loadHistory() async {
    final box = await _openHistory();
    final early = history.entries; // visited while it was loading, newest first
    final saved = _visits(box, _historyKey);
    final kept = _store.read<Map<dynamic, dynamic>>(_recentKey);
    final recent = [
      if (kept != null && kept['since'] == box.read<int>(_savedAtKey))
        for (final m in (kept['visits'] as List?) ?? const [])
          if (m is Map) PageVisit.fromJson(Map<String, dynamic>.from(m)),
    ];
    _tookRow = recent.isNotEmpty && kept!['tookRow'] == true;
    if (_tookRow && saved.isNotEmpty) saved.removeAt(0);
    history = BrowsingHistory([...early, ...recent, ...saved]);
    _unsaved = recent.length;
    _saveAll = early.isNotEmpty;
    _historyStore = box;
    historyVersion.value++;
    if (early.isNotEmpty) _historyChanged();
  }

  /// Bumped on every change, so screens listing them rebuild.
  final historyVersion = 0.obs;
  final bookmarksVersion = 0.obs;

  Timer? _historySave;

  static List<PageVisit> _visits(StorageService from, String key) => [
    for (final m in from.read<List<dynamic>>(key) ?? const [])
      if (m is Map) PageVisit.fromJson(Map<String, dynamic>.from(m)),
  ];

  void visit(String url, String title) {
    // Errors stay here (logged), not one unhandled error per page.
    unawaited(loadHistory().catchError((Object e) => debugPrint('[Browser] history not read: $e')));
    final newest = history.entries.firstOrNull;
    if (!history.visit(url, title, DateTime.now())) return;
    // The newest one again takes its row; it is not in the long list as it is now.
    final again = newest != null && BrowsingHistory.sameRow(newest, history.entries.first);
    if (_unsaved == 0) _tookRow = again;
    if (!again || _unsaved == 0) _unsaved++;
    _historyChanged();
  }

  void retitle(String url, String title) {
    if (!history.retitle(url, title)) return;
    if (_unsaved == 0) {
      _unsaved = 1;
      _tookRow = true;
    }
    _historyChanged();
  }

  void removeVisit(PageVisit v) {
    history.remove(v);
    _saveAll = true;
    _historyChanged(now: true);
  }

  /// After loading: clearing before then would bring the saved visits back.
  Future<void> clearHistory() async {
    await loadHistory();
    history.clear();
    _saveAll = true;
    _historyChanged(now: true);
  }

  void _historyChanged({bool now = false}) {
    historyVersion.value++;
    _historySave?.cancel();
    // Pages load in bursts (redirects, title): one write for all of them.
    _historySave = Timer(now ? Duration.zero : const Duration(seconds: 2), _saveHistory);
  }

  // Not before it's loaded: that would replace the saved visits (the load
  // saves the early ones with them).
  void _saveHistory() {
    final box = _historyStore;
    if (box == null) return;
    final visits = history.entries;
    if (!_saveAll && _unsaved <= _recentCap && visits.length > 2 * _recentCap) {
      _store.write(_recentKey, {
        'since': box.read<int>(_savedAtKey),
        'tookRow': _tookRow,
        'visits': [for (final v in visits.take(_unsaved)) v.toJson()],
      });
      return;
    }
    box
      ..write(_historyKey, [for (final v in visits) v.toJson()])
      ..write(_savedAtKey, DateTime.now().microsecondsSinceEpoch);
    if (_store.read<dynamic>(_recentKey) != null) _store.remove(_recentKey);
    _unsaved = 0;
    _saveAll = false;
  }

  /// Stars or unstars [url]; true when it is now bookmarked.
  bool toggleBookmark(String url, String title) {
    final on = bookmarks.toggle(url, title, DateTime.now());
    _bookmarksChanged();
    return on;
  }

  void removeBookmark(String url) {
    bookmarks.remove(url);
    _bookmarksChanged();
  }

  void _bookmarksChanged() {
    bookmarksVersion.value++;
    _store.write(_bookmarksKey, [for (final b in bookmarks.items) b.toJson()]);
  }

  /// Open tabs of the last session and which one was shown.
  ({List<({String url, String title})> tabs, int active}) get savedTabs {
    final raw = _store.read<Map<dynamic, dynamic>>(_tabsKey);
    final list = [
      for (final m in (raw?['tabs'] as List?) ?? const [])
        if (m is Map && m['u'] is String) (url: m['u'] as String, title: (m['t'] as String?) ?? ''),
    ];
    return (tabs: list, active: (raw?['active'] as int?) ?? list.length - 1);
  }

  void saveTabs(List<({String url, String title})> tabs, int active) => _store.write(_tabsKey, {
    'tabs': [
      for (final t in tabs) {'u': t.url, 't': t.title},
    ],
    'active': active,
  });

  @override
  void onClose() {
    if (_historySave?.isActive ?? false) {
      _historySave!.cancel();
      _saveHistory();
    }
    super.onClose();
  }
}
