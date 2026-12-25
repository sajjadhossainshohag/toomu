import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/natural_order.dart';

void main() {
  List<String> sorted(List<String> names) {
    final list = [...names];
    sortNaturally(list, (n) => n);
    return list;
  }

  test('numbers sort by value, letters ignore case', () {
    expect(sorted(['Ep 10', 'ep 2', 'Ep 1', 'EP 01b', 'Ep 9']), ['Ep 1', 'EP 01b', 'ep 2', 'Ep 9', 'Ep 10']);
    expect(sorted(['S01E10', 'S01E02', 'S02E01', 'S1E3']), ['S01E02', 'S1E3', 'S01E10', 'S02E01']);
    expect(sorted(['b', 'A', 'a10', 'a9', '']), ['', 'A', 'a9', 'a10', 'b']);
  });

  test('very long numbers (dates, ids) still compare by value', () {
    expect(sorted(['VID_20261221_99', 'VID_20261221_100', 'VID_20251231_5']),
        ['VID_20251231_5', 'VID_20261221_99', 'VID_20261221_100']);
    expect(sorted(['123456789012345678901', '99999999999999999999']),
        ['99999999999999999999', '123456789012345678901']);
  });

  test('numbers sort before letters and after punctuation; zeros and Bangla names keep their place', () {
    expect(sorted(['a', '7', '(x)', '000', '00', '1']), ['(x)', '00', '000', '1', '7', 'a']);
    expect(sorted(['গান ১', 'গান 10', 'গান 2', 'Song']), ['Song', 'গান 2', 'গান 10', 'গান ১']);
  });

  test('sorting a large library reads each name once, not in every comparison', () {
    final r = Random(1);
    final list = [for (var i = 0; i < 2000; i++) 'VID_${r.nextInt(99999)}'];
    var reads = 0;
    sortNaturally(list, (n) {
      reads++;
      return n;
    });
    expect(reads, 2000);
  });
}
