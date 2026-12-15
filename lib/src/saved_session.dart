import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform, Process;

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'harmonyos.dart';

class SavedSession {
  SavedSession({
    required this.cacheAddress,
    this.wan,
    this.lan,
    required this.token,
    required this.member,
    this.rememberToken,
    this.serverId,
    this.cacheServerId,
  });

  factory SavedSession.fromJson(Map<String, dynamic> data) {
    final cached = CroonApi.parseAddress(data['address'] as String);
    return SavedSession(
      cacheAddress: cached,
      wan: data.containsKey('wan') ? _uri(data['wan']) : cached,
      lan: _uri(data['lan']),
      token: data['token'] as String,
      rememberToken: data['remember_token'] as String?,
      serverId: data['server_id'] as String?,
      cacheServerId: data['cache_server_id'] as String?,
      member: Map<String, dynamic>.from(data['member'] as Map),
    );
  }

  final Uri cacheAddress;
  static Uri? _uri(Object? value) =>
      value is String ? CroonApi.parseAddress(value) : null;

  final Uri? wan, lan;
  List<Uri> get addresses => <Uri>{?lan, ?wan}.toList();
  final String token;
  final String? rememberToken, serverId, cacheServerId;
  final Map<String, dynamic> member;
  String get id => '${cacheServerId ?? cacheAddress}|${member['id']}';
  String get handle => '${member['handle'] ?? ''}';

  Map<String, Object?> toJson() => {
    'address': cacheAddress.toString(),
    'wan': wan?.toString(),
    'lan': lan?.toString(),
    'token': token,
    'remember_token': rememberToken,
    'server_id': serverId,
    'cache_server_id': cacheServerId,
    'member': member,
  };

  /// Everything except the secrets, kept in ordinary app storage so accounts
  /// stay listed (and usable offline) even if the keychain cannot be read.
  Map<String, Object?> toMeta() => {
    ...toJson(),
    'token': '',
    'remember_token': null,
  };

  /// The same account without its session, as left behind by signing out.
  SavedSession signedOut() => SavedSession(
    cacheAddress: cacheAddress,
    wan: wan,
    lan: lan,
    token: '',
    member: member,
    serverId: serverId,
    cacheServerId: cacheServerId,
  );

  CroonApi api(Uri address, CroonApi Function(Uri)? factory) =>
      (factory?.call(address) ?? CroonApi(address))
        ..cacheAddress = cacheAddress
        ..serverId = serverId
        ..cacheServerId = cacheServerId
        ..token = token
        ..rememberToken = rememberToken
        ..member = member;

  Future<CroonApi> connect(CroonApi Function(Uri)? factory, {Uri? exclude}) =>
      raceConnections(
        addresses.where((uri) => uri != exclude),
        (uri) => api(uri, factory),
        (api) async {
          if (serverId != null && await api.identifyServer() != serverId) {
            throw const FormatException('Server identity mismatch');
          }
          await api.restoreSession();
          if (api.member?['id'] != member['id'] ||
              (serverId != null && api.serverId != serverId)) {
            throw const FormatException('Account or server identity mismatch');
          }
        },
      );
}

/// Returns the first successful connection and releases all other clients.
Future<CroonApi> raceConnections(
  Iterable<Uri> addresses,
  CroonApi Function(Uri) create,
  Future<void> Function(CroonApi) connect,
) async {
  final candidates = addresses.toSet().map(create).toList();
  if (candidates.isEmpty) throw StateError('No server address');
  final result = Completer<CroonApi>();
  var remaining = candidates.length;
  Object? authError;
  for (final api in candidates) {
    unawaited(() async {
      try {
        await connect(api);
        if (!result.isCompleted) {
          result.complete(api);
          for (final other in candidates) {
            if (other != api) other.close();
          }
        }
      } catch (error, stack) {
        if (result.isCompleted) return;
        if (error is ApiException &&
            (error.status == 401 || error.status == 403)) {
          authError ??= error;
        }
        if (--remaining == 0) {
          for (final candidate in candidates) {
            candidate.close();
          }
          result.completeError(authError ?? error, stack);
        }
      }
    }());
  }
  return result.future;
}

class SessionVault {
  static const _key = 'croon.accounts';
  static const _legacyKey = 'croon.session';
  static const _metaKey = 'croon.accounts.meta';
  static const _localKey = 'croon.accounts.local';
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
    // Unsigned macOS builds have no keychain access group to use.
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  // The OpenHarmony implementation uses the same secure-storage method channel.
  // Upstream FlutterSecureStorage rejects the extra platform before calling it.
  static const _harmonyStorage = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  Future<T?> _harmonyCredential<T>(
    String operation,
    String key, [
    String? value,
  ]) => _harmonyStorage.invokeMethod<T>(operation, {
    'key': key,
    'value': ?value,
    'options': <String, String>{},
  });

  // Linux 上如果没有 Secret Service（无桌面会话的服务器、容器），
  // libsecret 插件会直接让进程 abort，所以先问一下会话总线。
  // 只缓存结果，不缓存 Future：测试里每个用例的 fake async zone 不同，
  // 跨用例复用同一个未完成的 Future 会一直等下去。
  static bool? _secretServiceAvailable;

  static Future<bool> _hasSecretService() async {
    final cached = _secretServiceAvailable;
    if (cached != null) return cached;
    final available = await _probeSecretService();
    return _secretServiceAvailable = available;
  }

  static Future<bool> _probeSecretService() async {
    try {
      if (!Platform.isLinux) return true;
      final result = await Process.run('gdbus', [
        'call',
        '--session',
        '--dest',
        'org.freedesktop.DBus',
        '--object-path',
        '/org/freedesktop/DBus',
        '--method',
        'org.freedesktop.DBus.NameHasOwner',
        'org.freedesktop.secrets',
      ]).timeout(const Duration(seconds: 2));
      return result.exitCode == 0 && '${result.stdout}'.contains('true');
    } catch (_) {
      return false;
    }
  }

  Future<void> _deleteCredential(String key) async {
    if (isHarmonyOS) {
      await _harmonyCredential<void>('delete', key);
    } else if (!await _hasSecretService()) {
      await (await _prefs())?.remove(key);
    } else {
      await _storage.delete(key: key);
    }
  }

  Future<SharedPreferences?> _prefs() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  /// Writes to the keychain and reads it back. Re-signed or sideloaded builds
  /// can accept a write they cannot later read, so a silent failure counts.
  Future<bool> _secureWrite(String key, String value) async {
    try {
      if (isHarmonyOS) {
        await _harmonyCredential<void>('write', key, value);
      } else if (!await _hasSecretService()) {
        return await (await _prefs())?.setString(key, value) ?? false;
      } else {
        await _storage.write(key: key, value: value);
      }
      return await _secureRead(key) == value;
    } catch (_) {
      return false;
    }
  }

  Future<String?> _secureRead(String key) async {
    try {
      if (isHarmonyOS) return await _harmonyCredential<String>('read', key);
      if (!await _hasSecretService()) return (await _prefs())?.getString(key);
      return await _storage.read(key: key);
    } catch (_) {
      return null;
    }
  }

  String _passwordKey(String id) => 'croon.password.$id';

  Future<String?> readPassword(String id) => _secureRead(_passwordKey(id));

  Future<void> savePassword(String id, String password) async {
    if (!await _secureWrite(_passwordKey(id), password)) {
      throw StateError('Could not save the password securely');
    }
    // 旧版本在安全存储不可用时会写进普通偏好，这里顺手清掉。
    await (await _prefs())?.remove(_passwordKey(id));
  }

  Future<void> deletePassword(String id) async {
    try {
      await _deleteCredential(_passwordKey(id));
    } catch (_) {}
    await (await _prefs())?.remove(_passwordKey(id));
  }

  final accounts = <SavedSession>[];
  String? active;
  SavedSession? get selected =>
      accounts.where((item) => item.id == active).firstOrNull;

  bool _parse(String raw) {
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      for (final row
          in (data['accounts'] as List).cast<Map<String, dynamic>>()) {
        try {
          accounts.add(SavedSession.fromJson(row));
        } catch (_) {
          // One unreadable account must not hide the others.
        }
      }
      active = data['active'] as String?;
    } catch (_) {}
    return accounts.isNotEmpty;
  }

  Future<void> load() async {
    final prefs = await _prefs();
    final raw = await _secureRead(_key) ?? prefs?.getString(_localKey);
    if (raw != null && _parse(raw)) return;
    final meta = prefs?.getString(_metaKey);
    if (meta != null && _parse(meta)) return;
    final legacy = await _secureRead(_legacyKey);
    if (legacy == null) return;
    final profile = SavedSession.fromJson(
      jsonDecode(legacy) as Map<String, dynamic>,
    );
    accounts.add(profile);
    active = profile.id;
    await save();
    try {
      await _deleteCredential(_legacyKey);
    } catch (_) {}
  }

  Future<void> save() async {
    final prefs = await _prefs();
    final full = jsonEncode({
      'active': active,
      'accounts': accounts.map((item) => item.toJson()).toList(),
    });
    await prefs?.setString(
      _metaKey,
      jsonEncode({
        'active': active,
        'accounts': accounts.map((item) => item.toMeta()).toList(),
      }),
    );
    if (await _secureWrite(_key, full)) {
      await prefs?.remove(_localKey);
    } else if (isHarmonyOS ||
        !(await prefs?.setString(_localKey, full) ?? false)) {
      throw StateError('Could not save accounts');
    }
  }

  void select(SavedSession profile) {
    final index = accounts.indexWhere((item) => item.id == profile.id);
    if (index < 0) {
      accounts.add(profile);
    } else {
      accounts[index] = profile;
    }
    active = profile.id;
  }
}
