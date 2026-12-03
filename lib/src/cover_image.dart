import 'package:flutter/widgets.dart';

import 'cover_image_stub.dart'
    if (dart.library.io) 'cover_image_io.dart'
    as platform;

/// 封面图。
///
/// 服务端把封面做成内容寻址的：URL 里的 `v` 就是图片内容的指纹，
/// 图片不变，URL 就不变。原生端按指纹落盘，换图才换文件；
/// Web 端交给浏览器缓存（服务端对这些 URL 回 immutable）。
Widget coverImage({
  required String url,
  required Map<String, String> headers,
  required Widget Function() fallback,
  int? cacheWidth,
  BoxFit fit = BoxFit.cover,
}) => platform.coverImage(
  url: url,
  headers: headers,
  fallback: fallback,
  cacheWidth: cacheWidth,
  fit: fit,
);
