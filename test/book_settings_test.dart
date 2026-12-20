import 'dart:convert';

import 'package:croon_client/src/api.dart';
import 'package:croon_client/src/book_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('离线播放设置按账号和书籍隔离，重连后只提交修改过的字段', () async {
    SharedPreferences.setMockInitialValues({});
    final remote = <String, num>{'intro': 15, 'speed': 1.5};
    final patches = <Map>[];
    final api = CroonApi(
      Uri.parse('https://example.test'),
      client: MockClient((request) async {
        if (request.method == 'PUT') {
          final patch = Map<String, num>.from(jsonDecode(request.body) as Map);
          patches.add(patch);
          remote.addAll(patch);
          return http.Response('', 204);
        }
        return http.Response(jsonEncode(remote), 200);
      }),
    )..member = {'id': 1};
    addTearDown(api.close);
    final store = BookSettingsStore(api);
    expect(await store.load(1, online: true), remote);
    await store.save(1, {'speed': 1.75}, online: false);
    expect((await store.load(1, online: false))['speed'], 1.75);
    expect(await store.load(2, online: false), isEmpty);
    api.member = {'id': 2};
    expect(await store.load(1, online: false), isEmpty);
    await store.retry();
    expect(patches, isEmpty);
    api.member = {'id': 1};
    remote['intro'] = 20;
    await store.retry();
    expect(patches, [
      {'speed': 1.75},
    ]);
    expect(await store.load(1, online: true), {'intro': 20, 'speed': 1.75});
    await store.retry();
    expect(patches, hasLength(1));
  });
}
