import 'dart:async';
import 'dart:io';

import 'package:croon_client/src/api.dart';
import 'package:croon_client/src/audio_cache.dart';
import 'package:croon_client/src/cache_storage_io.dart';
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
    await api.login('admin', 'admin123', remember: true);
    expect(api.rememberToken, isNotNull);
    final restored = CroonApi(address)..rememberToken = api.rememberToken;
    addTearDown(restored.close);
    await restored.restoreSession();
    expect(restored.member?['handle'], 'admin');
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

    final directory = await Directory.systemTemp.createTemp('croon-cache');
    addTearDown(() => directory.delete(recursive: true));
    final cache = AudioCache(
      api,
      openStorage: (_) async => NativeCacheStorage(directory),
    );
    addTearDown(cache.dispose);
    await cache.ready;
    final song = Song.fromJson(songs.single);
    final music = Work.fromJson(albums.single);
    final drained = Completer<void>();
    cache.addListener(() {
      if (cache.pendingCount == 0 && !drained.isCompleted) drained.complete();
    });
    await cache.enqueue(music, song.track);
    await drained.future.timeout(const Duration(seconds: 5));
    final cached = await cache.uriFor(trackId);
    expect(cached, isNotNull, reason: cache.error);
    final bytes = await File.fromUri(cached!).readAsBytes();
    expect(bytes.take(32), orderedEquals(response.bodyBytes));
    await cache.trackCompleted(music, song.track);
    expect(await File.fromUri(cached).exists(), isTrue);
    final recent = await api.list(
      '/recent',
      'items',
      query: {'content_type': 'music', 'limit': '1'},
    );
    expect(recent.single['song']['id'], trackId);
    await restored.revokeSession();
    await expectLater(
      restored.restoreSession(),
      throwsA(isA<ApiException>().having((e) => e.status, 'status', 401)),
    );
  }, skip: server.isEmpty ? '需要显式提供隔离测试服务地址' : false);
}
