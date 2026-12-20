import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';

typedef BookSettings = Map<String, num>;

/// 按账号和书籍缓存。离线时只排队修改过的字段，避免覆盖另一台设备的其他设置。
class BookSettingsStore {
  BookSettingsStore(this.api);

  final CroonApi api;
  String get _account =>
      sha256.convert(utf8.encode(api.cacheIdentity)).toString();
  String get _prefix => 'croon.book_settings.$_account.';
  String _path(int id) => '/works/$id/playback-settings';
  static const _timeout = Duration(seconds: 3);
  final _writes = <String, Future<void>>{};

  Future<void> _serialize(String key, Future<void> Function() write) {
    final result = (_writes[key] ?? Future<void>.value()).then((_) => write());
    final done = result.catchError((Object _) {});
    _writes[key] = done;
    unawaited(
      done.then((_) {
        if (identical(_writes[key], done)) _writes.remove(key);
      }),
    );
    return result;
  }

  BookSettings _read(SharedPreferences prefs, String key) {
    final raw = prefs.getString(key);
    if (raw == null) return {};
    return Map<String, num>.from(jsonDecode(raw) as Map);
  }

  Future<void> save(int id, BookSettings changes, {required bool online}) {
    final key = '$_prefix$id';
    return _serialize(key, () async {
      final prefs = await SharedPreferences.getInstance();
      final pending = {..._read(prefs, '$key.pending'), ...changes};
      if (!await prefs.setString('$key.pending', jsonEncode(pending))) {
        throw StateError('Could not save playback settings');
      }
      if (online) await _flush(prefs, id, key);
    });
  }

  Future<void> _flush(SharedPreferences prefs, int id, String key) async {
    final pending = _read(prefs, '$key.pending');
    if (pending.isEmpty || key != '$_prefix$id') return;
    try {
      await api.request('PUT', _path(id), body: pending, timeout: _timeout);
      if (await prefs.setString(
        key,
        jsonEncode({..._read(prefs, key), ...pending}),
      )) {
        await prefs.remove('$key.pending');
      }
    } catch (_) {
      // 保留未同步的字段，重连或再次打开书籍时重试。
    }
  }

  Future<void> retry() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final prefix = _prefix;
      for (final pending in prefs.getKeys()) {
        if (!pending.startsWith(prefix) || !pending.endsWith('.pending')) {
          continue;
        }
        final id = int.tryParse(
          pending.substring(prefix.length).split('.').first,
        );
        if (id == null) continue;
        final key = '$prefix$id';
        await _serialize(key, () => _flush(prefs, id, key));
      }
    } catch (_) {}
  }

  Future<BookSettings> load(int id, {required bool online}) async {
    final key = '$_prefix$id';
    try {
      final prefs = await SharedPreferences.getInstance();
      await _writes[key];
      if (online && prefs.containsKey('$key.pending')) {
        await _serialize(key, () => _flush(prefs, id, key));
      }
      final legacy = prefs.getStringList('croon.chapter_skips.$_account.$id');
      final values = <String, num>{
        if (legacy != null && legacy.length == 2) ...{
          'intro': int.tryParse(legacy.first) ?? 0,
          'outro': int.tryParse(legacy.last) ?? 0,
        },
        ..._read(prefs, key),
      };
      if (online) {
        try {
          final remote = await api.request('GET', _path(id), timeout: _timeout);
          if (_writes.containsKey(key)) {
            await _writes[key];
            return {..._read(prefs, key), ..._read(prefs, '$key.pending')};
          }
          values.addAll(Map<String, num>.from(remote as Map));
          await prefs.setString(key, jsonEncode(values));
          if (legacy != null &&
              !remote.containsKey('intro') &&
              !remote.containsKey('outro') &&
              !prefs.containsKey('$key.pending')) {
            await save(id, {
              'intro': values['intro']!,
              'outro': values['outro']!,
            }, online: true);
          }
          await prefs.remove('croon.chapter_skips.$_account.$id');
        } catch (_) {}
      }
      return {...values, ..._read(prefs, '$key.pending')};
    } catch (_) {
      return {};
    }
  }
}
