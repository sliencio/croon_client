import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api.dart';

class SavedSession {
  static const _key = 'croon.session';
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
  );

  static Future<CroonApi?> restore() async {
    if (kIsWeb) return null;
    try {
      final raw = await _storage.read(key: _key);
      if (raw == null) return null;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      return CroonApi(CroonApi.parseAddress(data['address'] as String))
        ..token = data['token'] as String
        ..member = Map<String, dynamic>.from(data['member'] as Map);
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(CroonApi api) async {
    if (kIsWeb) return;
    await _storage.write(
      key: _key,
      value: jsonEncode({
        'address': api.baseUri.toString(),
        'token': api.token,
        'member': {'id': api.member?['id'], 'handle': api.member?['handle']},
      }),
    );
  }

  static Future<void> forget() async {
    if (!kIsWeb) await _storage.delete(key: _key);
  }
}
