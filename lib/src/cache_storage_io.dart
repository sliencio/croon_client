import 'dart:io';

import 'package:disk_space_plus/disk_space_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'cache_storage.dart';

const supported = true;
Future<CacheStorage?> open(String namespace) async {
  final base = await getApplicationSupportDirectory();
  final dir = await Directory(
    '${base.path}/audio-cache/$namespace',
  ).create(recursive: true);
  return NativeCacheStorage(dir);
}

class NativeCacheStorage implements CacheStorage {
  NativeCacheStorage(this.directory);

  final Directory directory;
  File _file(String name) => File('${directory.path}/$name');

  @override
  Future<String?> read(String name) async {
    final file = _file(name);
    return await file.exists() ? file.readAsString() : null;
  }

  @override
  Future<void> write(String name, String text) async {
    final temp = await _file('$name.tmp').writeAsString(text, flush: true);
    await temp.rename(_file(name).path);
  }

  @override
  Future<Uri?> locate(String name) async {
    final file = _file(name);
    return await file.exists() ? file.uri : null;
  }

  @override
  Future<void> remove(String name) async {
    final file = _file(name);
    if (await file.exists()) await file.delete();
  }

  @override
  Future<int> download(
    String name,
    Stream<List<int>> bytes,
    int? expected,
  ) async {
    final file = _file('$name.part');
    final sink = file.openWrite();
    var count = 0;
    try {
      try {
        await sink.addStream(
          bytes
              .map((chunk) {
                count += chunk.length;
                return chunk;
              })
              .timeout(const Duration(seconds: 30)),
        );
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (count == 0 || (expected != null && count != expected)) {
        throw const FileSystemException('缓存文件不完整');
      }
      await file.rename(_file(name).path);
      return count;
    } finally {
      await remove('$name.part');
    }
  }

  @override
  Future<int?> freeBytes() async {
    try {
      final mb = await DiskSpacePlus().getFreeDiskSpaceForPath(directory.path);
      return mb == null ? null : (mb * 1024 * 1024).round();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> cleanOrphans(Set<String> names) async {
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is File) {
        final name = entry.uri.pathSegments.last;
        if (name != 'index.json' && !names.contains(name)) await entry.delete();
      }
    }
  }
}
