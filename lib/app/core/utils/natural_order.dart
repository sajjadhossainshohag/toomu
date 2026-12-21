/// Compares names as people read them: numbers by value ("Episode 2" before "Episode 10"), letters ignoring
/// case, as file managers and MX Player sort.
int compareNatural(String a, String b) {
  final x = a.toLowerCase();
  final y = b.toLowerCase();
  var i = 0;
  var j = 0;
  while (i < x.length && j < y.length) {
    final cx = x.codeUnitAt(i);
    final cy = y.codeUnitAt(j);
    if (_digit(cx) && _digit(cy)) {
      final si = i;
      final sj = j;
      while (i < x.length && _digit(x.codeUnitAt(i))) {
        i++;
      }
      while (j < y.length && _digit(y.codeUnitAt(j))) {
        j++;
      }
      // By value: leading zeros aside, the longer run is larger; equal lengths compare digit by digit.
      final nx = x.substring(si, i).replaceFirst(RegExp(r'^0+(?=\d)'), '');
      final ny = y.substring(sj, j).replaceFirst(RegExp(r'^0+(?=\d)'), '');
      if (nx.length != ny.length) return nx.length - ny.length;
      final c = nx.compareTo(ny);
      if (c != 0) return c;
      continue;
    }
    if (cx != cy) return cx - cy;
    i++;
    j++;
  }
  final rest = (x.length - i) - (y.length - j);
  return rest != 0 ? rest : a.compareTo(b);
}

bool _digit(int c) => c >= 0x30 && c <= 0x39;
