import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:croon_client/src/api.dart';
import 'package:croon_client/src/audio_cache.dart';
import 'package:croon_client/src/cache_storage_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _Network implements Connectivity {
  final updates = StreamController<List<ConnectivityResult>>.broadcast(
    sync: true,
  );
  ConnectivityResult result = ConnectivityResult.mobile;

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => [result];

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged => updates.stream;

  void change(ConnectivityResult next) {
    result = next;
    updates.add([next]);
  }
}

class _StreamingClient extends http.BaseClient {
  _StreamingClient(this.respond);

  final Future<http.StreamedResponse> Function(http.BaseRequest) respond;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      respond(request);
}

Work _work(int id, String type) => Work.fromJson({
  'id': id,
  'source_id': 1,
  'title': '作品 $id',
  'content_type': type,
});

Track _track(int id, [int ordinal = 1]) =>
    Track.fromJson({'id': id, 'title': '音轨 $id', 'ordinal': ordinal});

Future<void> _settle(AudioCache cache) async {
  if (cache.pendingCount == 0) return;
  final done = Completer<void>();
  void listener() {
    if (cache.pendingCount == 0 && !done.isCompleted) done.complete();
  }

  cache.addListener(listener);
  try {
    await done.future.timeout(const Duration(seconds: 3));
  } finally {
    cache.removeListener(listener);
  }
}

void main() {
  test('有线网络自动缓存、听完仅清理有声书、账号隔离与重启读取', () async {
    final dir = await Directory.systemTemp.createTemp('croon-cache-test');
    addTearDown(() => dir.delete(recursive: true));
    final network = _Network();
    addTearDown(network.updates.close);
    final requests = <String>[];
    final namespaces = <String>[];
    AudioCache cacheFor(int id, {bool podcasts = false}) {
      final api = CroonApi(Uri.parse('https://example.com/croon'))
        ..token = 'temporary'
        ..member = {'id': id, 'handle': 'reader$id'};
      addTearDown(api.close);
      return AudioCache(
        api,
        podcasts: podcasts,
        connectivity: network,
        openStorage: (namespace) async {
          namespaces.add(namespace);
          return NativeCacheStorage(
            await Directory('${dir.path}/$namespace').create(),
          );
        },
        client: MockClient((request) async {
          expect(request.headers['authorization'], 'Bearer temporary');
          requests.add(request.url.path);
          return http.Response.bytes(
            [1, 2, 3, 4],
            200,
            headers: {'content-type': 'audio/mpeg'},
          );
        }),
      );
    }

    final cache = cacheFor(1);
    await cache.ready;
    final book = _work(1, 'audiobook');
    final music = _work(2, 'music');
    final chapters = [_track(10), _track(11, 2), _track(12, 3), _track(13, 4)];
    cache.updatePlayback(book, chapters, 0);
    await cache.setPolicy(enabled: true, count: 2);
    expect(requests, isEmpty);

    network.change(ConnectivityResult.ethernet);
    await _settle(cache);
    expect(requests, ['/croon/tracks/11/audio', '/croon/tracks/12/audio']);
    expect(cache.entries.map((entry) => entry.track.id), [11, 12]);
    final downloaded = File.fromUri((await cache.uriFor(11))!);
    expect(await downloaded.readAsBytes(), [1, 2, 3, 4]);

    final pending = Position(trackId: 11, offsetMs: 3000, revision: 4);
    await cache.queuePosition(book.id, pending);
    await cache.trackCompleted(book, chapters[1]);
    expect(await downloaded.exists(), isFalse);
    expect(cache.contains(12), isTrue);

    await cache.enqueue(music, _track(20));
    await _settle(cache);
    await cache.trackCompleted(music, _track(20));
    expect(cache.contains(20), isTrue);
    cache.dispose();

    final restored = cacheFor(1);
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.autoEnabled, isTrue);
    expect(restored.episodeCount, 2);
    final restoredPosition = restored.pendingPositions[book.id]!;
    expect(restoredPosition.trackId, 11);
    expect(restoredPosition.offsetMs, 3000);
    await restored.acknowledgePosition(
      book.id,
      restoredPosition,
      Position(trackId: 12, revision: 5),
      conflict: true,
    );
    expect(restored.pendingPositions, isEmpty);
    expect(restored.revisionFor(book.id), 5);
    expect(restored.localPosition(book.id)?.trackId, 12);
    expect(restored.tracksFor(book.id).map((track) => track.id), [12]);
    expect(await restored.uriFor(20), isNotNull);

    await restored.queueRead(book.id, 12);
    await restored.queuePosition(book.id, pending);
    final resetting = cacheFor(1);
    addTearDown(resetting.dispose);
    await resetting.resetBookProgress(book.id, 6);
    await resetting.ready;
    expect(resetting.hasPendingPlayback, isFalse);
    expect(resetting.localPosition(book.id), isNull);
    expect(resetting.revisionFor(book.id), 6);
    expect(resetting.contains(12), isTrue);
    final reopened = cacheFor(1);
    addTearDown(reopened.dispose);
    await reopened.ready;
    expect(reopened.hasPendingPlayback, isFalse);
    expect(reopened.localPosition(book.id), isNull);
    expect(reopened.revisionFor(book.id), 6);

    final other = cacheFor(2);
    addTearDown(other.dispose);
    await other.ready;
    expect(other.entries, isEmpty);
    expect(namespaces.first, namespaces[1]);
    expect(namespaces[1], isNot(namespaces.last));

    final podcastCache = cacheFor(1, podcasts: true);
    addTearDown(podcastCache.dispose);
    await podcastCache.ready;
    expect(podcastCache.entries, isEmpty);
    expect(namespaces.last, isNot(namespaces.first));
    final feed = _work(1, 'podcast');
    final episode = _track(11);
    await podcastCache.enqueue(feed, episode);
    await _settle(podcastCache);
    expect(requests.last, '/croon/podcast-episodes/11/audio');
    expect(await File.fromUri((await podcastCache.uriFor(11))!).readAsBytes(), [
      1,
      2,
      3,
      4,
    ]);
    await podcastCache.trackCompleted(feed, episode);
    expect(podcastCache.contains(episode.id), isTrue);
  });

  test('蜂窝缓存权限可单独设置，关闭自动缓存时仍可手动缓存', () async {
    final dir = await Directory.systemTemp.createTemp('croon-cellular-test');
    addTearDown(() => dir.delete(recursive: true));
    final network = _Network();
    addTearDown(network.updates.close);
    final api = CroonApi(Uri.parse('https://example.com'))..member = {'id': 1};
    addTearDown(api.close);
    final cache = AudioCache(
      api,
      connectivity: network,
      openStorage: (_) async => NativeCacheStorage(dir),
      client: MockClient(
        (_) async => http.Response.bytes(
          [1, 2, 3],
          200,
          headers: {'content-type': 'audio/mpeg'},
        ),
      ),
    );
    addTearDown(cache.dispose);
    await cache.ready;
    final book = _work(1, 'audiobook');
    cache.updatePlayback(book, [_track(20), _track(21, 2)], 0);
    await expectLater(cache.enqueue(book, _track(20)), throwsStateError);
    await cache.setPolicy(allowCellular: true);
    await cache.enqueue(book, _track(20));
    await _settle(cache);
    expect(cache.contains(20), isTrue);
    expect(cache.contains(21), isFalse);
    await cache.setPolicy(enabled: true);
    await _settle(cache);
    expect(cache.contains(21), isTrue);
    expect(
      (await File('${dir.path}/index.json').readAsString()),
      contains('"allow_cellular":true'),
    );
  });

  test('STRM 直传完整响应，分段和播放列表改下载完整转码音频', () async {
    final dir = await Directory.systemTemp.createTemp('croon-strm-cache-test');
    addTearDown(() => dir.delete(recursive: true));
    final network = _Network()..result = ConnectivityResult.ethernet;
    addTearDown(network.updates.close);
    final api = CroonApi(Uri.parse('https://example.com/croon'))
      ..token = 'token'
      ..member = {'id': 1};
    addTearDown(api.close);
    final requests = <String>[];
    final cache = AudioCache(
      api,
      connectivity: network,
      openStorage: (_) async => NativeCacheStorage(dir),
      client: MockClient((request) async {
        expect(request.headers['authorization'], 'Bearer token');
        requests.add(request.url.path);
        if (request.url.path.endsWith('/transcode')) {
          expect(request.url.queryParameters['format'], 'mp3');
          return http.Response.bytes(
            [1, 2, 3],
            200,
            headers: {'content-type': 'audio/mpeg'},
          );
        }
        return switch (request.url.pathSegments[2]) {
          '1' => http.Response.bytes(
            [1, 2, 3],
            206,
            headers: {
              'content-type': 'audio/mpeg',
              'content-range': 'bytes 0-2/3',
            },
          ),
          '2' => http.Response.bytes(
            [1],
            206,
            headers: {
              'content-type': 'audio/mpeg',
              'content-range': 'bytes 0-0/3',
            },
          ),
          '3' => http.Response(
            '#EXTM3U',
            200,
            headers: {'content-type': 'application/vnd.apple.mpegurl'},
          ),
          _ => http.Response(
            '<html>',
            200,
            headers: {'content-type': 'text/html'},
          ),
        };
      }),
    );
    addTearDown(cache.dispose);
    await cache.ready;
    for (final id in [1, 2, 3, 4]) {
      await cache.enqueue(_work(1, 'audiobook'), _track(id));
      await _settle(cache);
    }
    expect(cache.entries.map((entry) => entry.track.id), [1, 2, 3]);
    expect(requests, [
      '/croon/tracks/1/audio',
      '/croon/tracks/2/audio',
      '/croon/tracks/2/transcode',
      '/croon/tracks/3/audio',
      '/croon/tracks/3/transcode',
      '/croon/tracks/4/audio',
    ]);
  });

  test('仅预缓存下一集与多集自动缓存共用队列', () async {
    final dir = await Directory.systemTemp.createTemp('croon-next-cache-test');
    addTearDown(() => dir.delete(recursive: true));
    final network = _Network()..result = ConnectivityResult.ethernet;
    addTearDown(network.updates.close);
    final api = CroonApi(Uri.parse('https://example.com'))..member = {'id': 1};
    addTearDown(api.close);
    final requests = <String>[];
    final cache = AudioCache(
      api,
      connectivity: network,
      openStorage: (_) async => NativeCacheStorage(dir),
      client: MockClient((request) async {
        requests.add(request.url.path);
        return http.Response.bytes(
          [1, 2, 3],
          200,
          headers: {'content-type': 'audio/mpeg'},
        );
      }),
    );
    addTearDown(cache.dispose);
    await cache.ready;
    final chapters = [_track(1), _track(2, 2), _track(3, 3), _track(4, 4)];
    await cache.setPolicy(prefetchNext: true);
    cache.updatePlayback(_work(1, 'audiobook'), chapters, 0);
    await _settle(cache);
    expect(requests, ['/tracks/2/audio']);
    await cache.setPolicy(enabled: true, count: 2);
    await _settle(cache);
    expect(requests, ['/tracks/2/audio', '/tracks/3/audio']);
    await cache.setPolicy(enabled: false);
    cache.updatePlayback(_work(1, 'audiobook'), chapters, 1);
    await _settle(cache);
    expect(requests, ['/tracks/2/audio', '/tracks/3/audio']);
  });

  test('短响应不会变成可播放缓存', () async {
    final dir = await Directory.systemTemp.createTemp('croon-partial-test');
    addTearDown(() => dir.delete(recursive: true));
    final network = _Network()..result = ConnectivityResult.ethernet;
    addTearDown(network.updates.close);
    final api = CroonApi(Uri.parse('https://example.com'))..member = {'id': 1};
    addTearDown(api.close);
    final cache = AudioCache(
      api,
      connectivity: network,
      openStorage: (_) async => NativeCacheStorage(dir),
      client: _StreamingClient(
        (_) async => http.StreamedResponse(
          Stream.value([1, 2]),
          200,
          contentLength: 12,
          headers: {'content-type': 'audio/mpeg'},
        ),
      ),
    );
    addTearDown(cache.dispose);
    await cache.ready;
    await cache.enqueue(_work(9, 'music'), _track(99));
    await _settle(cache);
    expect(await cache.uriFor(99), isNull);
    expect(cache.error, contains(_track(99).title));
    expect(await dir.list().toList(), isEmpty);
  });

  test('切换到移动网络时中断自动下载，回到 Wi-Fi 后恢复', () async {
    final dir = await Directory.systemTemp.createTemp('croon-network-test');
    addTearDown(() => dir.delete(recursive: true));
    final network = _Network()..result = ConnectivityResult.wifi;
    addTearDown(network.updates.close);
    final api = CroonApi(Uri.parse('https://example.com'))..member = {'id': 1};
    addTearDown(api.close);
    final started = Completer<void>();
    final aborted = Completer<void>();
    final requests = <String>[];
    final cache = AudioCache(
      api,
      connectivity: network,
      openStorage: (_) async => NativeCacheStorage(dir),
      client: _StreamingClient((request) async {
        requests.add(request.url.path);
        if (requests.length == 1) {
          started.complete();
          await (request as http.AbortableRequest).abortTrigger;
          aborted.complete();
          throw http.RequestAbortedException(request.url);
        }
        return http.StreamedResponse(
          Stream.value([1, 2, 3]),
          200,
          contentLength: 3,
          headers: {'content-type': 'audio/mpeg'},
        );
      }),
    );
    addTearDown(cache.dispose);
    await cache.ready;
    cache.updatePlayback(_work(1, 'audiobook'), [
      _track(10),
      _track(11, 2),
      _track(12, 3),
    ], 0);
    await cache.setPolicy(enabled: true, count: 2);
    await started.future;
    network.change(ConnectivityResult.mobile);
    await aborted.future;
    await _settle(cache);
    expect(requests, ['/tracks/11/audio']);
    expect(cache.entries, isEmpty);

    network.change(ConnectivityResult.wifi);
    await _settle(cache);
    expect(requests, [
      '/tracks/11/audio',
      '/tracks/11/audio',
      '/tracks/12/audio',
    ]);
    expect(cache.entries.map((entry) => entry.track.id), [11, 12]);
  });
}
