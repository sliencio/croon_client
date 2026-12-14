import 'dart:convert';

import 'package:croon_client/src/api.dart';
import 'package:croon_client/src/scrape.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

CroonApi _api(MockClient client) =>
    CroonApi(Uri.parse('https://example.com'), client: client)..token = 't';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

void main() {
  test('批量进度按已处理数量计算', () {
    final batch = ScrapeBatch.fromJson({
      'content_type': 'audiobook',
      'total': 8,
      'done': 2,
      'matched': 1,
      'missed': 1,
      'failed': 0,
      'skipped': 0,
      'running': true,
    });
    expect(batch.fraction, .25);
    expect(batch.running, isTrue);
    expect(
      ScrapeBatch.fromJson({'content_type': 'music', 'total': 0}).fraction,
      0,
    );
  });

  test('失败记录优先显示文件名', () {
    final track = ScrapeFailure.fromJson({
      'work_id': 1,
      'track_id': 9,
      'title': '歌',
      'file': '/m/a.mp3',
      'reason': 'r',
    });
    expect(track.isTrack, isTrue);
    expect(track.displayTitle, '/m/a.mp3');
    final book = ScrapeFailure.fromJson({'work_id': 2, 'title': '书'});
    expect(book.isTrack, isFalse);
    expect(book.displayTitle, '书');
  });

  test('单本刮削发给 /works/{id}/scrape 并解析候选', () async {
    late http.Request seen;
    final api = _api(
      MockClient((request) async {
        seen = request;
        return _json({
          'candidates': [
            {
              'plugin': 'ximalaya',
              'title': '灵境行者',
              'author': '卖报小郎君',
              'narrator': '紫襟',
              'summary': '简介',
              'cover_url': 'https://example.com/c.jpg',
            },
          ],
          'failures': <String>[],
        });
      }),
    );
    addTearDown(api.close);

    final result = await ScrapeTools(api).scrapeWork(7);
    expect(seen.method, 'POST');
    expect(seen.url.path, '/works/7/scrape');
    expect(result.candidates.single.title, '灵境行者');
    expect(result.candidates.single.narrator, '紫襟');
    // 提交回去的字段必须是服务端认识的 scrapeWorkUpdate。
    expect(result.candidates.single.toJson(), {
      'title': '灵境行者',
      'author': '卖报小郎君',
      'narrator': '紫襟',
      'summary': '简介',
      'cover_url': 'https://example.com/c.jpg',
    });
  });

  test('没有匹配时保留插件的失败原因', () async {
    final api = _api(
      MockClient(
        (request) async => _json({
          'candidates': <Object>[],
          'failures': ['ximalaya: plugin returned an empty result'],
        }),
      ),
    );
    addTearDown(api.close);

    final result = await ScrapeTools(api).scrapeWork(3);
    expect(result.candidates, isEmpty);
    expect(result.failures.single, contains('empty result'));
  });

  test('应用候选直接返回更新后的作品和封面指纹', () async {
    final api = _api(
      MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/works/7/scrape/apply');
        final body = jsonDecode(request.body) as Map;
        expect(body['replace_metadata'], isTrue);
        expect(body['author'], '刘慈欣');
        expect(body['narrator'], '有声社');
        expect(body['summary'], '简介');
        expect(body['cover_url'], 'https://example.com/c.jpg');
        return _json({
          'id': 7,
          'source_id': 3,
          'title': '三体',
          'narrator': '有声社',
          'cover_path': 'covers/7.png',
          'cover_hash': 'new-cover',
        });
      }),
    );
    addTearDown(api.close);
    final work = await ScrapeTools(api).applyWork(
      7,
      ScrapeCandidate.fromJson({
        'title': '三体',
        'author': '刘慈欣',
        'narrator': '有声社',
        'summary': '简介',
        'cover_url': 'https://example.com/c.jpg',
      }),
    );
    expect(work.narrator, '有声社');
    expect(work.cover, isTrue);
    expect(work.coverHash, 'new-cover');
  });

  test('开始批量刮削只带需要的字段', () async {
    late Map<String, dynamic> body;
    final api = _api(
      MockClient((request) async {
        body = jsonDecode(request.body) as Map<String, dynamic>;
        return _json({
          'content_type': 'audiobook',
          'total': 3,
          'running': true,
        }, 202);
      }),
    );
    addTearDown(api.close);

    final batch = await ScrapeTools(
      api,
    ).startBatch(contentType: 'audiobook', failedOnly: true);
    expect(body['content_type'], 'audiobook');
    expect(body['failed_only'], true);
    expect(body['parallel'], 1);
    expect(body.containsKey('work_id'), isFalse);
    expect(batch.total, 3);
    expect(batch.running, isTrue);
  });

  test('失败清单带上类型和工作筛选', () async {
    late Uri url;
    final api = _api(
      MockClient((request) async {
        url = request.url;
        return _json({
          'content_type': 'music',
          'failures': [
            {'work_id': 2, 'track_id': 5, 'file': 'a.mp3', 'reason': 'x'},
          ],
        });
      }),
    );
    addTearDown(api.close);

    final rows = await ScrapeTools(api).failures('music', workId: 2);
    expect(url.queryParameters, {'content_type': 'music', 'work_id': '2'});
    expect(rows.single.trackId, 5);
  });

  test('音乐批量任务按作品筛选', () async {
    final api = _api(
      MockClient(
        (request) async => _json({
          'batches': [
            {'content_type': 'music', 'work_id': 1, 'running': true},
            {'content_type': 'music', 'work_id': 2, 'running': false},
          ],
        }),
      ),
    );
    addTearDown(api.close);

    final batch = await ScrapeTools(api).batch('music', workId: 2);
    expect(batch?.workId, 2);
    expect(batch?.running, isFalse);
  });
}
