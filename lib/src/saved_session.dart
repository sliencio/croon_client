import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api.dart';

class SavedSession {
  static const _key = 'croon.session';
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
  );

  static Future<CroonApi?> restore({CroonApi Function(Uri)? apiFactory}) async {
    try {
      final raw = await _storage.read(key: _key);
      if (raw == null) return null;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final uri = CroonApi.parseAddress(data['address'] as String);
      return (apiFactory?.call(uri) ?? CroonApi(uri))
        ..token = data['token'] as String
        ..rememberToken = data['remember_token'] as String?
        ..member = Map<String, dynamic>.from(data['member'] as Map);
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(CroonApi api) async {
    await _storage.write(
      key: _key,
      value: jsonEncode({
        'address': api.baseUri.toString(),
        'token': api.token,
        'remember_token': api.rememberToken,
        'member': api.member,
      }),
    );
  }

  static Future<void> forget() async {
    await _storage.delete(key: _key);
  }
}
