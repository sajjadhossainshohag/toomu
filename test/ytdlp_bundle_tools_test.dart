@TestOn('!windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The two Python scripts behind the bundled yt-dlp: the build's trimmer and the phone's compiler.
void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('toomu_bundle_'));
  tearDown(() => dir.deleteSync(recursive: true));

  String python(List<String> args) {
    final r = Process.runSync('python3', args, workingDirectory: Directory.current.path);
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    return '${r.stdout}';
  }

  /// Builds a lib/<abi> folder with small ELF files that need the given libraries; prints what is left after trimming.
  Map<String, dynamic> trim(Map<String, Map<String, Object>> archives, List<String> programNeeds) {
    final script = File('${dir.path}/make.py')..writeAsStringSync(_makeArchives);
    final lib = Directory('${dir.path}/arm64-v8a')..createSync();
    python(['-I', script.path, 'make', lib.path, jsonEncode({'archives': archives, 'needs': programNeeds})]);
    python(['-I', 'tool/trim_ytdlp_bundles.py', dir.path]);
    return jsonDecode(python(['-I', script.path, 'list', lib.path])) as Map<String, dynamic>;
  }

  test("aria2c's copies of FFmpeg's and Python's libraries are not packed twice", () {
    final left = trim({
      'libpython': {'usr/lib/libz.so.1.3': {'needs': <String>[]}, 'usr/lib/libz.so.1': 'libz.so.1.3'},
      'libffmpeg': {
        'usr/lib/libgnutls.so': {'needs': ['libz.so.1']},
        'usr/lib/girepository-1.0/GLib-2.0.typelib': {'data': 'x'},
        'usr/lib/libOpenCL.a': {'data': 'x'},
      },
      'libaria2c': {
        'usr/lib/libz.so.1.3': {'needs': <String>[]},
        'usr/lib/libz.so.1': 'libz.so.1.3',
        'usr/lib/libgnutls.so': {'needs': ['libz.so.1']},
        'usr/lib/libcares.so': {'needs': <String>[], 'data': 'only here'},
      },
    }, ['libgnutls.so', 'libcares.so', 'libz.so.1']);
    expect(left['libaria2c'], ['usr/lib/libcares.so']);
    expect(left['libffmpeg'], ['usr/lib/libgnutls.so']);
    expect(left['libpython'], ['usr/lib/libz.so.1', 'usr/lib/libz.so.1.3']);
  });

  test('a library that only shares its name with an earlier one stays', () {
    final left = trim({
      'libpython': {'usr/lib/libz.so.1': {'needs': <String>[], 'data': 'one build'}},
      'libaria2c': {'usr/lib/libz.so.1': {'needs': <String>[], 'data': 'another build'}},
    }, ['libz.so.1']);
    expect(left['libaria2c'], ['usr/lib/libz.so.1']);
  });

  test('a file another name still needs stays, whatever the earlier archive has', () {
    final left = trim({
      'libpython': {'usr/lib/libz.so.1.3': {'needs': <String>[]}, 'usr/lib/libz.so.1': 'libz.so.1.3'},
      'libaria2c': {'usr/lib/libz.so.1.3': {'needs': <String>[]}, 'usr/lib/libzz.so': 'libz.so.1.3'},
    }, ['libz.so.1', 'libz.so.1.3', 'libzz.so']);
    expect(left['libaria2c'], ['usr/lib/libz.so.1.3', 'usr/lib/libzz.so']);
  });

  test('the compiled yt-dlp runs without its sources and keeps its other files', () {
    final make = File('${dir.path}/app.py')
      ..writeAsStringSync('''
import sys, zipfile
with open(sys.argv[1], 'wb') as f:
    f.write(b'#!/usr/bin/env python3\\n')
    with zipfile.ZipFile(f, 'w') as z:
        z.writestr('__main__.py', 'import sys\\nfrom pkg.core import main\\nif __name__ == "__main__":\\n    main(sys.argv[1:])\\n')
        z.writestr('pkg/__init__.py', '')
        z.writestr('pkg/core.py', 'from importlib.resources import files\\ndef main(a):\\n    print(files("pkg").joinpath("solver.js").read_text(), a)\\n')
        z.writestr('pkg/solver.js', 'js here')
''');
    final app = '${dir.path}/yt-dlp', out = '${dir.path}/compiled.zip';
    python(['-I', make.path, app]);
    python(['android/app/src/main/res/raw/compile_ytdlp.py', app, out]);
    expect(python([out, '--version']), python([app, '--version']));
    final names = python(['-I', '-c', 'import sys, zipfile; print(zipfile.ZipFile(sys.argv[1]).namelist())', out]);
    expect(names, contains('pkg/core.pyc'));
    expect(names, isNot(contains(".py'")));
  });
}

const _makeArchives = r"""
import json, os, struct, sys, zipfile

def elf(needs, data):
    strtab, offsets = b'\0', []
    for n in needs:
        offsets.append(len(strtab))
        strtab += n.encode() + b'\0'
    dyn = b''.join(struct.pack('<qQ', 1, o) for o in offsets) + struct.pack('<qQ', 0, 0)
    at_str = 64
    at_dyn = at_str + len(strtab)
    at_sec = at_dyn + len(dyn)
    head = bytearray(64)
    head[:6] = b'\x7fELF\x02\x01'
    struct.pack_into('<Q', head, 0x28, at_sec)
    struct.pack_into('<HH', head, 0x3A, 64, 2)
    s0 = struct.pack('<IIQQQQIIQQ', 0, 3, 0, 0, at_str, len(strtab), 0, 0, 1, 0)
    s1 = struct.pack('<IIQQQQIIQQ', 0, 6, 0, 0, at_dyn, len(dyn), 0, 0, 1, 16)
    return bytes(head) + strtab + dyn + s0 + s1 + data.encode()

lib = sys.argv[2]
if sys.argv[1] == 'make':
    spec = json.loads(sys.argv[3])
    for name, entries in spec['archives'].items():
        with zipfile.ZipFile(f'{lib}/{name}.zip.so', 'w') as z:
            for path, e in entries.items():
                i = zipfile.ZipInfo(path)
                if isinstance(e, str):
                    i.external_attr = 0o120777 << 16
                    z.writestr(i, e)
                else:
                    i.external_attr = 0o100644 << 16
                    z.writestr(i, elf(e['needs'], e.get('data', '')) if 'needs' in e else e['data'])
    open(f'{lib}/libaria2c.so', 'wb').write(elf(spec['needs'], ''))
else:
    print(json.dumps({f[:-7]: sorted(zipfile.ZipFile(f'{lib}/{f}').namelist())
                      for f in os.listdir(lib) if f.endswith('.zip.so')}))
""";
