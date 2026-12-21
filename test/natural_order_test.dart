import 'package:flutter_test/flutter_test.dart';
import 'package:toomu/app/core/utils/natural_order.dart';

void main() {
  List<String> sorted(List<String> names) => [...names]..sort(compareNatural);

  test('numbers sort by value, letters ignore case', () {
    expect(sorted(['Ep 10', 'ep 2', 'Ep 1', 'EP 01b', 'Ep 9']), ['Ep 1', 'EP 01b', 'ep 2', 'Ep 9', 'Ep 10']);
    expect(sorted(['S01E10', 'S01E02', 'S02E01', 'S1E3']), ['S01E02', 'S1E3', 'S01E10', 'S02E01']);
    expect(sorted(['b', 'A', 'a10', 'a9', '']), ['', 'A', 'a9', 'a10', 'b']);
  });

  test('very long numbers (dates, ids) still compare by value', () {
    expect(sorted(['VID_20261221_99', 'VID_20261221_100', 'VID_20251231_5']),
        ['VID_20251231_5', 'VID_20261221_99', 'VID_20261221_100']);
    expect(compareNatural('123456789012345678901', '99999999999999999999'), greaterThan(0));
  });
}
