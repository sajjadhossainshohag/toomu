import 'dart:async';
import 'dart:io';

/// Runs [body] and gives how many times it listed a folder.
int foldersListed(void Function() body) {
  final count = _Count();
  IOOverrides.runZoned(
    body,
    createDirectory: (path) => _Folder(Zone.root.run(() => Directory(path)), count),
  );
  return count.n;
}

class _Count {
  int n = 0;
}

class _Folder implements Directory {
  _Folder(this._real, this._count);

  final Directory _real;
  final _Count _count;

  @override
  String get path => _real.path;

  @override
  List<FileSystemEntity> listSync({bool recursive = false, bool followLinks = true}) {
    _count.n++;
    return Zone.root.run(() => _real.listSync(recursive: recursive, followLinks: followLinks));
  }

  @override
  bool existsSync() => _real.existsSync();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
