import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'audio_cache.dart';
import 'cover_image.dart';

/// 媒体库增量同步。
///
/// 服务端给作品和音轨记变更日志（含删除），客户端按 seq 拉取：
/// 删掉的东西要清封面缓存和离线文件，换过封面的旧图也要丢掉。
class LibrarySync {
  static const _seqPrefix = 'library_changes_seq';
  static const _interval = Duration(minutes: 5);

  static bool _running = false;
  static DateTime? _lastRun;

  /// [cache] 传入离线缓存时，被删作品/音轨的本地文件也会清掉。
  static Future<void> run(CroonApi api, {AudioCache? cache}) async {
    if (_running) return;
    final now = DateTime.now();
    final last = _lastRun;
    if (last != null && now.difference(last) < _interval) return;
    _running = true;
    _lastRun = now;
    try {
      await _sync(api, cache);
    } catch (_) {
      // 同步失败不影响使用，下次再试。
      _lastRun = null;
    } finally {
      _running = false;
    }
  }

  static Future<void> _sync(CroonApi api, AudioCache? cache) async {
    final prefs = await SharedPreferences.getInstance();
    final key = '$_seqPrefix:${api.cacheIdentity}';
    var since = prefs.getInt(key) ?? 0;
    final start = since;
    var reset = false;

    for (var page = 0; page < 40; page++) {
      final data = await api.get(
        '/changes',
        query: {'since': '$since', 'limit': '500'},
      );
      if (data['reset'] == true) reset = true;
      final rows = data['changes'] as List? ?? const [];
      for (final row in rows) {
        if (row is Map) {
          await _apply(
            Map<String, dynamic>.from(row),
            api.cacheIdentity,
            cache,
          );
        }
      }
      final next = (data['next_seq'] as num?)?.toInt() ?? since;
      if (next == since || rows.isEmpty) break;
      since = next;
      if (rows.length < 500) break;
    }

    if (reset) {
      // 记录被清理过，本地可能留着已经删掉的东西，直接清空重新攒。
      await clearCoverCache();
      if (cache != null) {
        for (final entry in cache.entries) {
          await cache.remove(entry.track.id);
        }
      }
    }
    if (since != start) await prefs.setInt(key, since);
  }

  static Future<void> _apply(
    Map<String, dynamic> change,
    String scope,
    AudioCache? cache,
  ) async {
    final entity = change['entity'] as String? ?? '';
    final kind = change['kind'] as String? ?? '';
    final id = (change['id'] as num?)?.toInt() ?? 0;
    final workId = (change['work_id'] as num?)?.toInt() ?? 0;
    final hash = change['cover_hash'] as String? ?? '';
    if (id <= 0) return;

    if (entity == 'work') {
      if (kind == 'delete') {
        await forgetCoverWork(scope, id);
        if (workId > 0) await cache?.removeWork(workId);
      } else if (hash.isNotEmpty) {
        await invalidateCover(scope: scope, entity: 'work:$id', hash: hash);
      }
      return;
    }

    if (entity == 'track') {
      if (kind == 'delete') {
        await forgetCoverTrack(scope, id);
        await cache?.remove(id);
      } else if (hash.isNotEmpty) {
        await invalidateCover(scope: scope, entity: 'track:$id', hash: hash);
      }
    }
  }
}
