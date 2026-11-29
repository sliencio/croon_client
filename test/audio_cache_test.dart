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
  test('Wi-Fi 后续集数、听完仅清理有声书、账号隔离与重启读取', () async {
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

    network.change(ConnectivityResult.wifi);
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

  test('短响应不会变成可播放缓存', () async {
    final dir = await Directory.systemTemp.createTemp('croon-partial-test');
    addTearDown(() => dir.delete(recursive: true));
    final network = _Network();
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
