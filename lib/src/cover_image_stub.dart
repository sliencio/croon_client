import 'package:flutter/widgets.dart';

/// Web 端没有文件缓存，直接用浏览器缓存。
Widget coverImage({
  required String url,
  required Map<String, String> headers,
  required Widget Function() fallback,
  int? cacheWidth,
  BoxFit fit = BoxFit.cover,
}) => Image.network(
  url,
  headers: headers,
  fit: fit,
  cacheWidth: cacheWidth,
  errorBuilder: (_, _, _) => fallback(),
);
