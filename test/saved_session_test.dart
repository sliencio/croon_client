import 'dart:async';
import 'dart:convert';

import 'package:croon_client/src/api.dart';
import 'package:croon_client/src/saved_session.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'upgrading a saved account retains the original cache namespace',
    () async {
      const address = 'http://192.168.0.10:4966';
      FlutterSecureStorage.setMockInitialValues({
        'croon.session': jsonEncode({
          'address': address,
          'token': 'access',
          'remember_token': 'device',
          'member': {'id': 4, 'handle': 'reader'},
        }),
      });

      final vault = SessionVault();
      await vault.load();
      final profile = vault.selected!;
      expect(profile.addresses, [Uri.parse(address)]);
      final api = profile.api(Uri.parse('https://example.com'), null);
      addTearDown(api.close);
      expect(api.cacheIdentity, '$address|4|reader');
      expect(api.rememberToken, 'device');

      final reopened = SessionVault();
      await reopened.load();
      expect(reopened.selected!.id, profile.id);
      expect(
        await const FlutterSecureStorage().read(key: 'croon.session'),
        isNull,
      );
    },
  );

  test('accounts and passwords survive an unreadable keychain', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final vault = SessionVault();
    final profile = SavedSession(
      cacheAddress: Uri.parse('https://croon.example'),
      wan: Uri.parse('https://croon.example'),
      token: 'secret-token',
      rememberToken: 'device',
      member: {'id': 3, 'handle': 'reader'},
    );
    vault.select(profile);
    await vault.save();
    await vault.savePassword(profile.id, 'pw');

    // The keychain loses everything (re-signed build, cleared data, ...).
    FlutterSecureStorage.setMockInitialValues({});
    final reopened = SessionVault();
    await reopened.load();
    expect(reopened.accounts.single.handle, 'reader');
    expect(reopened.accounts.single.addresses, [profile.wan]);
    expect(reopened.accounts.single.token, isEmpty);
    expect(reopened.selected?.id, profile.id);
    expect(await reopened.readPassword(profile.id), isNull);
  });

  test('auto sign-in uses the reachable route without waiting for LAN', () async {
    final lan = Uri.parse('http://croon.local');
    final wan = Uri.parse('https://croon.example');
    final blockedLan = Completer<http.Response>();
    final profile = SavedSession(
      cacheAddress: lan,
      lan: lan,
      wan: wan,
      token: 'old-access',
      rememberToken: 'device',
      serverId: 'instance',
      member: {'id': 4, 'handle': 'reader'},
    );
    final calls = <String>[];

    final api = await profile.connect((address) {
      return CroonApi(
        address,
        client: MockClient((request) async {
          calls.add('${address.host}${request.url.path}');
          if (address == lan) return blockedLan.future;
          if (request.url.path == '/about') {
            return http.Response(
              '{"name":"croon-server","server_id":"instance"}',
              200,
            );
          }
          expect(jsonDecode(request.body), {'remember_token': 'device'});
          return http.Response(
            '{"server_id":"instance","token":"new-access","member":{"id":4,"handle":"reader"}}',
            200,
          );
        }),
      );
    });
    addTearDown(api.close);
    expect(api.baseUri, wan);
    expect(api.token, 'new-access');
    expect(api.cacheAddress, lan);
    expect(
      calls,
      containsAll(['croon.local/about', 'croon.example/session/restore']),
    );
    blockedLan.complete(http.Response('{}', 500));
  });

  test('does not send the saved token to a different server', () async {
    final address = Uri.parse('https://croon.example');
    final profile = SavedSession(
      cacheAddress: address,
      wan: address,
      token: 'access',
      rememberToken: 'device',
      serverId: 'expected',
      member: {'id': 4, 'handle': 'reader'},
    );
    final paths = <String>[];
    await expectLater(
      profile.connect(
        (uri) => CroonApi(
          uri,
          client: MockClient((request) async {
            paths.add(request.url.path);
            expect(request.headers['Authorization'], isNull);
            return http.Response(
              '{"name":"croon-server","server_id":"different"}',
              200,
            );
          }),
        ),
      ),
      throwsFormatException,
    );
    expect(paths, ['/about']);
  });
}
