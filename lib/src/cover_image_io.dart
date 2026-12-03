import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

import 'cache_storage.dart';
import 'cache_storage_stub.dart'
    if (dart.library.io) 'cache_storage_io.dart'
    as storage;

/// 原生端：封面按 URL 指纹落盘，下次直接用文件，不再走网络。
Widget coverImage({
  required String url,
  required Map<String, String> headers,
  required Widget Function() fallback,
  int? cacheWidth,
  BoxFit fit = BoxFit.cover,
}) => _DiskCover(
  url: url,
  headers: headers,
  fallback: fallback,
  cacheWidth: cacheWidth,
  fit: fit,
);

class _DiskCover extends StatefulWidget {
  const _DiskCover({
    required this.url,
    required this.headers,
    required this.fallback,
    required this.cacheWidth,
    required this.fit,
  });

  final String url;
  final Map<String, String> headers;
  final Widget Function() fallback;
  final int? cacheWidth;
  final BoxFit fit;

  @override
  State<_DiskCover> createState() => _DiskCoverState();
}

class _DiskCoverState extends State<_DiskCover> {
  late final Future<File?> _file = _load();

  String get _name => '${md5.convert(utf8.encode(widget.url))}.img';

  Future<File?> _load() async {
    CacheStorage? store;
    try {
      store = await storage.open('covers');
      if (store == null) return null;
      final hit = await store.locate(_name);
      if (hit != null) return File.fromUri(hit);

      final response = await http
          .get(Uri.parse(widget.url), headers: widget.headers)
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) return null;
      await store.download(
        _name,
        Stream.value(response.bodyBytes),
        response.bodyBytes.length,
      );
      final saved = await store.locate(_name);
      return saved == null ? null : File.fromUri(saved);
    } catch (_) {
      // 没有缓存目录、网络失败都退回网络图，不影响正常显示。
      return null;
    }
  }

  Widget _network() => Image.network(
    widget.url,
    headers: widget.headers,
    fit: widget.fit,
    cacheWidth: widget.cacheWidth,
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
          errorBuilder: (_, _, _) => widget.fallback(),
        );
      }
      if (snapshot.connectionState != ConnectionState.done) {
        return widget.fallback();
      }
      return _network();
    },
  );
}
