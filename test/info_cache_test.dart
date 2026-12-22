import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/info_cache.dart';
import 'package:toomu/app/data/models/yt_info.dart';

const _info = YtInfo(id: 'a', title: 't', uploader: 'u', duration: Duration(minutes: 3), formats: []);

void main() {
  late InfoCache cache;
  late DateTime now;
  setUp(() {
    now = DateTime(2026, 12, 22);
    cache = InfoCache(maxEntries: 3, maxChars: 100)..clock = () => now;
  });

  test('a reopened sheet gets its lookup for half an hour', () {
    cache.put('a', _info, '{}');
    now = now.add(const Duration(minutes: 29));
    expect(cache['a']?.json, '{}');
    now = now.add(const Duration(minutes: 1));
    expect(cache['a'], isNull);
  });

  test('old lookups leave memory when anything else is looked up', () {
    cache.put('a', _info, '{}');
    now = now.add(const Duration(hours: 1));
    cache.put('b', _info, '{}');
    expect(cache.length, 1);
  });

  test('the oldest go past the entry or size limit; the newest stays however large', () {
    for (final u in ['a', 'b', 'c', 'd']) {
      cache.put(u, _info, '{}');
    }
    expect(cache['a'], isNull);
    expect(cache.length, 3);
    cache.put('big', _info, 'x' * 500);
    expect(cache.length, 1);
    expect(cache['big'], isNotNull);
  });

  test('low memory: only the newest stays', () {
    cache.put('a', _info, '{}');
    cache.put('b', _info, '{}');
    cache.trim();
    expect(cache['a'], isNull);
    expect(cache['b'], isNotNull);
  });
}
