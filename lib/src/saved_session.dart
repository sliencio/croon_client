import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api.dart';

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
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
    // Unsigned macOS builds have no keychain access group to use.
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  String _passwordKey(String id) => 'croon.password.$id';

  Future<String?> readPassword(String id) async {
    try {
      return await _storage.read(key: _passwordKey(id));
    } catch (_) {
      return null;
    }
  }

  Future<void> savePassword(String id, String password) =>
      _storage.write(key: _passwordKey(id), value: password);

  Future<void> deletePassword(String id) =>
      _storage.delete(key: _passwordKey(id));

  final accounts = <SavedSession>[];
  String? active;
  SavedSession? get selected =>
      accounts.where((item) => item.id == active).firstOrNull;

  Future<void> load() async {
    final raw = await _storage.read(key: _key);
    if (raw != null) {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      accounts.addAll(
        (data['accounts'] as List).cast<Map<String, dynamic>>().map(
          SavedSession.fromJson,
        ),
      );
      active = data['active'] as String?;
      return;
    }
    final legacy = await _storage.read(key: _legacyKey);
    if (legacy == null) return;
    final profile = SavedSession.fromJson(
      jsonDecode(legacy) as Map<String, dynamic>,
    );
    accounts.add(profile);
    active = profile.id;
    await save();
    await _storage.delete(key: _legacyKey);
  }

  Future<void> save() => _storage.write(
    key: _key,
    value: jsonEncode({
      'active': active,
      'accounts': accounts.map((item) => item.toJson()).toList(),
    }),
  );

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
