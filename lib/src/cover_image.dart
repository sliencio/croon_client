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
  required String scope,
  bool cacheOnly = false,
  bool showFallbackWhileLoading = false,
  required Map<String, String> headers,
  required Widget Function() fallback,
  int? cacheWidth,
  BoxFit fit = BoxFit.cover,
  int? workId,
}) => platform.coverImage(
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

/// 作品被删除或封面变了，让本地缓存失效。
Future<void> forgetCoverWork(String scope, int workId) =>
    platform.forgetCoverWork(scope, workId);

/// 歌曲被删除或封面变了。
Future<void> forgetCoverTrack(String scope, int trackId) =>
    platform.forgetCoverTrack(scope, trackId);

/// 服务端同步过来新指纹时调用：和本地存的指纹不一样就丢掉旧图。
Future<void> invalidateCover({
  required String scope,
  required String entity,
  required String hash,
}) => platform.invalidateCover(scope: scope, entity: entity, hash: hash);

/// 清空所有封面缓存（服务端说记录已被清理时的兜底）。
Future<void> clearCoverCache() => platform.clearCoverCache();
