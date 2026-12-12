import 'package:flutter/widgets.dart';

/// Web 端没有文件缓存，直接用浏览器缓存。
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
}) => cacheOnly
    ? fallback()
    : Image.network(
        url,
        headers: headers,
        fit: fit,
        cacheWidth: cacheWidth,
        frameBuilder: showFallbackWhileLoading
            ? (_, child, frame, _) => frame == null ? fallback() : child
            : null,
        errorBuilder: (_, _, _) => fallback(),
      );

Future<void> forgetCoverWork(String scope, int workId) async {}

Future<void> forgetCoverTrack(String scope, int trackId) async {}

Future<void> invalidateCover({
  required String scope,
  required String entity,
  required String hash,
}) async {}

Future<void> clearCoverCache() async {}
