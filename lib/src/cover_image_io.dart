import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// 封面磁盘缓存。
///
/// 服务端给封面做了内容指纹，同一张图的 URL 永远不变，
/// 所以按 URL 落盘：命中就不联网，换图才换文件。
/// 索引记着每个作品/歌曲当前用的是哪张图，删除和换图时据此清理。
const coverCacheMaxBytes = 256 << 20; // 256 MiB
const coverCacheMaxAge = Duration(days: 90);

Widget coverImage({
  required String url,
  required String scope,
  bool cacheOnly = false,
  bool showFallbackWhileLoading = false,
  required Map<String, String> headers,
  required Widget Function() fallback,
  int? cacheWidth,
  BoxFit fit = BoxFit.cover,
  int? workId,
}) => _DiskCover(
  key: ValueKey((url, scope, cacheOnly)),
  url: url,
  scope: scope,
  cacheOnly: cacheOnly,
  showFallbackWhileLoading: showFallbackWhileLoading,
  headers: headers,
  fallback: fallback,
  cacheWidth: cacheWidth,
  fit: fit,
  workId: workId,
);

String _scopeKey(String scope) => '${sha256.convert(utf8.encode(scope))}|';

Future<void> forgetCoverWork(String scope, int workId) async =>
    (await _CoverCache.open())?.discard(
      (key, entry) => key.startsWith(_scopeKey(scope)) && entry.work == workId,
    );

Future<void> forgetCoverTrack(String scope, int trackId) async =>
    (await _CoverCache.open())?.discard(
      (key, _) => key.startsWith('${_scopeKey(scope)}track:$trackId|'),
    );

Future<void> invalidateCover({
  required String scope,
  required String entity,
  required String hash,
}) async => (await _CoverCache.open())?.discard(
  (key, entry) =>
      key.startsWith('${_scopeKey(scope)}$entity|') && entry.hash != hash,
);

Future<void> clearCoverCache() async => (await _CoverCache.open())?.clear();

class _Entry {
  _Entry({
    required this.name,
    required this.hash,
    required this.work,
    required this.bytes,
    required this.at,
  });

  factory _Entry.fromJson(Map<String, dynamic> json) => _Entry(
    name: (json['name'] ?? '').toString(),
    hash: (json['hash'] ?? '').toString(),
    work: (json['work'] as num?)?.toInt() ?? 0,
    bytes: (json['bytes'] as num?)?.toInt() ?? 0,
    at: (json['at'] as num?)?.toInt() ?? 0,
  );

  final String name;
  final String hash;
  final int work;
  final int bytes;
  final int at;

  Map<String, Object?> toJson() => {
    'name': name,
    'hash': hash,
    'work': work,
    'bytes': bytes,
    'at': at,
  };
}

class _CoverCache {
  _CoverCache(this.dir);

  final Directory dir;
  final Map<String, _Entry> entries = {};
  Future<void>? _writing;

  File get _indexFile => File('${dir.path}/index.json');

  static Future<_CoverCache?>? _pending;

  static Future<_CoverCache?> open() => _pending ??= _open();

  static Future<_CoverCache?> _open() async {
    try {
      final base = await getApplicationSupportDirectory();
      final dir = await Directory(
        '${base.path}/cover-cache',
      ).create(recursive: true);
      final cache = _CoverCache(dir);
      await cache._load();
      await cache._prune();
      return cache;
    } catch (_) {
      // 测试环境或没有可写目录时，退回纯网络加载。
      return null;
    }
  }

  Future<void> _load() async {
    try {
      final text = await _indexFile.readAsString();
      final data = jsonDecode(text) as Map<String, dynamic>;
      for (final item in data.entries) {
        if (item.value is Map) {
          entries[item.key] = _Entry.fromJson(
            Map<String, dynamic>.from(item.value as Map),
          );
        }
      }
    } catch (_) {
      // 索引坏了就当作空，下面的 prune 会把无主文件清掉。
      entries.clear();
    }
  }

  Future<File?> lookup(String key) async {
    final entry = entries[key];
    if (entry == null) return null;
    final file = File('${dir.path}/${entry.name}');
    if (!await file.exists()) {
      entries.remove(key);
      return null;
    }
    return file;
  }

  Future<File?> save(String key, String hash, int work, List<int> bytes) async {
    final name = '${md5.convert(utf8.encode('$key|$hash'))}.img';
    final file = File('${dir.path}/$name');
    final temp = File('${file.path}.part');
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      return null;
    }

    final old = entries[key];
    entries[key] = _Entry(
      name: name,
      hash: hash,
      work: work,
      bytes: bytes.length,
      at: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    await _flush();
    if (old != null && old.name != name) await _delete(old.name);
    await _enforceLimit();
    return file;
  }

  Future<void> discard(bool Function(String, _Entry) matches) async {
    final doomed = entries.entries
        .where((item) => matches(item.key, item.value))
        .toList();
    for (final item in doomed) {
      entries.remove(item.key);
      await _delete(item.value.name);
    }
    if (doomed.isNotEmpty) await _flush();
  }

  Future<void> clear() async {
    entries.clear();
    try {
      await for (final item in dir.list()) {
        if (item is File) await item.delete();
      }
    } catch (_) {}
  }

  Future<void> _delete(String name) async {
    try {
      final file = File('${dir.path}/$name');
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  Future<void> _enforceLimit() async {
    var total = entries.values.fold<int>(0, (sum, e) => sum + e.bytes);
    if (total <= coverCacheMaxBytes) return;
    final oldest = entries.entries.toList()
      ..sort((a, b) => a.value.at - b.value.at);
    for (final item in oldest) {
      if (total <= coverCacheMaxBytes) break;
      entries.remove(item.key);
      await _delete(item.value.name);
      total -= item.value.bytes;
    }
    await _flush();
  }

  Future<void> _prune() async {
    final cutoff =
        DateTime.now().subtract(coverCacheMaxAge).millisecondsSinceEpoch ~/
        1000;
    final expired = entries.entries
        .where((item) => item.value.at < cutoff)
        .map((item) => item.key)
        .toList();
    for (final key in expired) {
      final entry = entries.remove(key);
      if (entry != null) await _delete(entry.name);
    }

    // 索引里没登记的文件（旧版本遗留或写坏）一并清掉。
    try {
      final known = entries.values.map((e) => e.name).toSet();
      await for (final item in dir.list()) {
        if (item is! File) continue;
        final name = item.uri.pathSegments.last;
        if (name == 'index.json') continue;
        if (!known.contains(name)) await item.delete();
      }
    } catch (_) {}

    await _flush();
  }

  Future<void> _flush() {
    final data = jsonEncode(
      entries.map((key, value) => MapEntry(key, value.toJson())),
    );
    // 连续写入时只保留最后一次，避免并发写废索引。
    return _writing = (_writing ?? Future.value()).then((_) async {
      try {
        final temp = File('${_indexFile.path}.part');
        await temp.writeAsString(data, flush: true);
        await temp.rename(_indexFile.path);
      } catch (_) {}
    });
  }
}

class _DiskCover extends StatefulWidget {
  const _DiskCover({
    super.key,
    required this.url,
    required this.scope,
    required this.cacheOnly,
    required this.showFallbackWhileLoading,
    required this.headers,
    required this.fallback,
    required this.cacheWidth,
    required this.fit,
    required this.workId,
  });

  final String url, scope;
  final bool cacheOnly;
  final bool showFallbackWhileLoading;
  final Map<String, String> headers;
  final Widget Function() fallback;
  final int? cacheWidth;
  final BoxFit fit;
  final int? workId;

  @override
  State<_DiskCover> createState() => _DiskCoverState();
}

class _DiskCoverState extends State<_DiskCover> {
  late final Future<File?> _file = _load();

  static final _coverPath = RegExp(r'/(works|tracks)/(\d+)/cover$');

  Uri get _uri => Uri.parse(widget.url);
  String get _hash => _uri.queryParameters['v'] ?? '';

  /// 作品封面按作品归类，单曲封面按歌曲归类，顺带记住所属作品，
  /// 这样整本书被删时能一起清干净。
  String get _entity {
    final match = _coverPath.firstMatch(_uri.path);
    if (match == null) {
      return 'url:${md5.convert(utf8.encode(widget.url))}';
    }
    return '${match.group(1) == 'works' ? 'work' : 'track'}:${match.group(2)}';
  }

  static final _downloads = <String, Future<File?>>{};

  Future<File?> _load() async {
    final cache = await _CoverCache.open();
    if (cache == null) return null;
    final entity = _entity;
    final hash = _hash;
    final key = '${_scopeKey(widget.scope)}$entity|$hash';
    final hit = await cache.lookup(key);
    if (hit != null) return hit;
    if (hash.isNotEmpty && cache.entries[entity]?.hash == hash) {
      final legacy = await cache.lookup(entity);
      if (legacy != null) return legacy;
    }
    if (widget.cacheOnly) return null;
    return _downloads.putIfAbsent(
      key,
      () => _download(cache, key).whenComplete(() => _downloads.remove(key)),
    );
  }

  Future<File?> _download(_CoverCache cache, String key) async {
    try {
      final response = await http
          .get(_uri, headers: widget.headers)
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) return null;
      return await cache.save(
        key,
        _hash,
        widget.workId ?? 0,
        response.bodyBytes,
      );
    } catch (_) {
      return null;
    }
  }

  Widget _network() => Image.network(
    widget.url,
    headers: widget.headers,
    fit: widget.fit,
    cacheWidth: widget.cacheWidth,
    frameBuilder: widget.showFallbackWhileLoading ? _coverFrame : null,
    errorBuilder: (_, _, _) => widget.fallback(),
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<File?>(
    future: _file,
    builder: (context, snapshot) {
      final file = snapshot.data;
      if (file != null) {
        return Image.file(
          file,
          fit: widget.fit,
          cacheWidth: widget.cacheWidth,
          frameBuilder: widget.showFallbackWhileLoading ? _coverFrame : null,
          errorBuilder: (_, _, _) =>
              widget.cacheOnly ? widget.fallback() : _network(),
        );
      }
      if (snapshot.connectionState != ConnectionState.done) {
        return widget.fallback();
      }
      return widget.cacheOnly ? widget.fallback() : _network();
    },
  );

  Widget _coverFrame(
    BuildContext context,
    Widget child,
    int? frame,
    bool sync,
  ) => frame == null ? widget.fallback() : child;
}
