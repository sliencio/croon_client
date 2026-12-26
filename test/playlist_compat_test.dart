import 'dart:convert';

import 'package:croon_client/src/api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  for (final status in [404, 405]) {
    test('旧服务端 $status 时复用同名歌单、跨页匹配并只添加新歌', () async {
      final puts = <String>[];
      final api = CroonApi(
        Uri.parse('https://example.test'),
        client: MockClient((r) async {
          http.Response json(Object body) =>
              http.Response.bytes(utf8.encode(jsonEncode(body)), 200);
          switch ('${r.method} ${r.url.path}') {
            case 'GET /playlists':
              return json({
                'playlists': [
                  {'id': 7, 'content_type': 'music', 'title': '通勤'},
                ],
              });
            case 'POST /playlists/7/songs':
              return http.Response('Method Not Allowed', status);
            case 'GET /playlists/7':
              return json({
                'songs': [
                  {'id': 1},
                ],
              });
            case 'GET /music/songs':
              final i = int.parse(r.url.queryParameters['offset']!);
              return json({
                'total': 3,
                'songs': [
                  {
                    'id': i + 1,
                    'work_id': 3,
                    'title': ['旧歌', '新歌现场', '新歌'][i],
                  },
                ],
              });
            case 'PUT /playlists/7/tracks/3':
              puts.add(r.url.path);
              return http.Response('', 204);
            default:
              fail('Unexpected request $r');
          }
        }),
      );
      final response = await api.addSongNames('通勤', ['旧歌', '新歌', '新歌', '找不到']);
      expect(puts, ['/playlists/7/tracks/3']);
      expect(response['added_count'], 1);
      expect(response['unmatched'], ['找不到']);
    });
  }

  test('已有歌单优先走批量接口，不在权限错误时重试', () async {
    for (final status in [200, 403]) {
      final api = CroonApi(
        Uri.parse('https://example.test'),
        client: MockClient((r) async {
          expect(r.method, 'POST');
          expect(r.url.path, '/playlists/8/songs');
          return http.Response('{"added_count":1}', status);
        }),
      );
      final response = api.addSongNames('歌单', ['歌'], playlistId: 8);
      if (status == 200) {
        expect((await response)['added_count'], 1);
      } else {
        await expectLater(response, throwsA(isA<ApiException>()));
      }
    }
  });
}
