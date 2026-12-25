/// Sorts [list] by name as people read names: numbers by value ("Episode 2" before "Episode 10"), letters
/// ignoring case, as file managers and MX Player sort. Each name is prepared once, not in every comparison:
/// libraries hold thousands of files.
void sortNaturally<T>(List<T> list, String Function(T) nameOf) {
  final names = <_Name>[];
  for (var i = 0; i < list.length; i++) {
    names.add(_Name(nameOf(list[i]), i));
  }
  names.sort(_Name.compare);
  final before = [...list];
  for (var i = 0; i < names.length; i++) {
    list[i] = before[names[i].at];
  }
}

// A class, not a record: reading a record's fields took most of the sort's time.
class _Name {
  _Name(this.name, this.at) : key = naturalKey(name);

  final String name;
  final String key;
  final int at;

  static int compare(_Name a, _Name b) {
    final c = a.key.compareTo(b.key);
    return c != 0 ? c : a.name.compareTo(b.name);
  }
}

/// [name] rewritten so that plain string order is the natural one: lower case, and each number as a "0" (it
/// sorts against letters as digits do), its length without leading zeros, then its digits.
String naturalKey(String name) {
  final s = name.toLowerCase();
  final out = StringBuffer();
  var copied = 0;
  var i = 0;
  while (i < s.length) {
    if (!_digit(s.codeUnitAt(i))) {
      i++;
      continue;
    }
    out.write(s.substring(copied, i));
    var start = i;
    while (i < s.length && _digit(s.codeUnitAt(i))) {
      i++;
    }
    while (start < i - 1 && s.codeUnitAt(start) == 0x30) {
      start++;
    }
    out
      ..write('0')
      ..writeCharCode(i - start)
      ..write(s.substring(start, i));
    copied = i;
  }
  if (copied == 0) return s;
  out.write(s.substring(copied));
  return out.toString();
}

bool _digit(int c) => c >= 0x30 && c <= 0x39;
