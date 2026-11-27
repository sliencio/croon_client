import 'package:croon_client/src/api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

const server = String.fromEnvironment('CROON_TEST_SERVER');

void main() {
  test('隔离服务端：分类、歌单、收藏、进度冲突和音频分段', () async {
    final address = CroonApi.parseAddress(server);
    if (address.host != '127.0.0.1' || address.port != 18080) {
      throw StateError('集成测试仅允许使用 127.0.0.1:18080 的隔离测试服务');
    }
    final api = CroonApi(address);
    addTearDown(api.close);
    await api.login('admin', 'admin123');
    final books = await api.list(
      '/works',
      'works',
      query: {'content_type': 'audiobook'},
    );
    final albums = await api.list(
      '/works',
      'works',
      query: {'content_type': 'music'},
    );
    expect(books, hasLength(1));
    expect(albums, hasLength(1));
    expect(books.single['content_type'], 'audiobook');
    expect(albums.single['content_type'], 'music');
    final songs = await api.list('/music/songs', 'songs');
    expect(songs, hasLength(1));
    final trackId = songs.single['id'] as int;
    final workId = songs.single['work_id'] as int;
    await api.request('PUT', '/favorites/${books.single['id']}');
    expect(await api.list('/favorites', 'works'), hasLength(1));
    final playlist =
        await api.request(
              'POST',
              '/playlists',
              body: {'title': '联调歌单', 'content_type': 'music'},
            )
            as Map;
    await api.request('PUT', '/playlists/${playlist['id']}/tracks/$trackId');
    expect(
      await api.list('/playlists/${playlist['id']}', 'songs'),
      hasLength(1),
    );
    final initial = Position.fromJson(await api.get('/works/$workId/position'));
    final saved = Position.fromJson(
      Map<String, dynamic>.from(
        await api.request(
              'PUT',
              '/works/$workId/position',
              body: {
                'track_id': trackId,
                'offset_ms': 100,
                'revision': initial.revision,
                'finished': false,
              },
            )
            as Map,
      ),
    );
    expect(saved.revision, greaterThan(initial.revision));
    await expectLater(
      api.request(
        'PUT',
        '/works/$workId/position',
        body: {
          'track_id': trackId,
          'offset_ms': 10,
          'revision': initial.revision,
          'finished': false,
        },
      ),
      throwsA(isA<ApiException>().having((e) => e.status, '状态码', 409)),
    );
    final response = await http.get(
      api.audioUri(trackId),
      headers: {...api.authorization, 'Range': 'bytes=0-31'},
    );
    expect(response.statusCode, 206);
    expect(response.bodyBytes.length, 32);
  }, skip: server.isEmpty ? '需要显式提供隔离测试服务地址' : false);
}
