"""Copies yt-dlp's zipapp with its Python files compiled (CompiledYtDlp.kt).

Usage: python compile_ytdlp.py <yt-dlp> <output zip>
Runs in the app's own Python, so the bytecode is always that Python's. zipimport finds `name.pyc` before
`name.py`; the sources are left out, as they would only be compared with it. Other files (the JavaScript
challenge solver) are copied as they are.
"""

import importlib.util
import marshal
import os
import sys
import zipfile


def main(source, output):
    try:
        os.nice(15)  # behind whatever the phone is doing
    except OSError:
        pass
    with zipfile.ZipFile(source) as src, open(output, 'wb') as raw:
        with zipfile.ZipFile(raw, 'w', zipfile.ZIP_DEFLATED) as out:
            for info in src.infolist():
                if info.is_dir():
                    continue
                name, data = info.filename, src.read(info)
                if name.endswith('.py'):
                    code = compile(data, name, 'exec', dont_inherit=True)
                    # Header: magic number, no flags, no source time or size.
                    data = importlib.util.MAGIC_NUMBER + bytes(12) + marshal.dumps(code)
                    name += 'c'
                out.writestr(zipfile.ZipInfo(name, info.date_time), data, zipfile.ZIP_DEFLATED)
        raw.flush()
        os.fsync(raw.fileno())


if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
