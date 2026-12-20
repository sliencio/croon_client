import 'api.dart';
import 'book_metadata.dart';

/// 服务器上的刮削插件。客户端只读展示，安装和配置留在网页端。
class ScrapePlugin {
  ScrapePlugin.fromJson(Map<String, dynamic> json)
    : id = (json['id'] as num).toInt(),
      name = (json['name'] ?? '').toString(),
      kind = (json['kind'] ?? 'http').toString(),
      baseUrl = (json['base_url'] ?? '').toString(),
      contentType = (json['content_type'] ?? 'audiobook').toString(),
      enabled = json['enabled'] == true,
      isDefault = json['scrape_default'] == true,
      wasmSize = (json['wasm_size'] as num?)?.toInt() ?? 0,
      lastSeen = json['last_seen'] as String?;

  final int id, wasmSize;
  final String name, kind, baseUrl, contentType;
  final bool enabled, isDefault;
  final String? lastSeen;

  bool get music => contentType == 'music';
}

/// 插件返回的一个候选结果，可以直接提交给服务端落库。
class ScrapeCandidate {
  ScrapeCandidate.fromJson(Map<String, dynamic> json)
    : plugin = (json['plugin'] ?? '').toString(),
      matchScore = (json['match_score'] as num?)?.toInt(),
      title = (json['title'] ?? '').toString(),
      _author = (json['author'] ?? '').toString(),
      _narrator = (json['narrator'] ?? '').toString(),
      summary = (json['summary'] ?? '').toString(),
      coverUrl = (json['cover_url'] ?? '').toString();

  final String plugin, title, _author, _narrator, summary, coverUrl;
  final int? matchScore;
  String get sourceLabel =>
      matchScore == null ? plugin : '$plugin · $matchScore/100';
  late final BookMetadata _credits = BookMetadata.parse(
    title,
    _author,
    _narrator,
    summary,
  );
  String get displayTitle => _credits.title;
  String get author => _credits.author;
  String get narrator => _credits.narrator;
  late final String preview = bookSummaryPreview(summary);

  Map<String, Object?> toJson() => {
    'title': title,
    'author': author,
    'narrator': narrator,
    'summary': summary,
    'cover_url': coverUrl,
  };
}

/// 一条没有刮到东西的记录。
class ScrapeFailure {
  ScrapeFailure.fromJson(Map<String, dynamic> json)
    : workId = (json['work_id'] as num).toInt(),
      trackId = (json['track_id'] as num?)?.toInt() ?? 0,
      title = (json['title'] ?? '').toString(),
      author = (json['author'] ?? '').toString(),
      narrator = (json['narrator'] ?? '').toString().trim(),
      album = (json['album'] ?? '').toString(),
      file = (json['file'] ?? '').toString(),
      reason = (json['reason'] ?? '').toString();

  final int workId, trackId;
  final String title, author, narrator, album, file, reason;

  bool get isTrack => trackId > 0;
  String get displayTitle {
    if (file.isNotEmpty) return file;
    if (isTrack || narrator.isEmpty) return title;
    return '$title - $narrator';
  }
}

/// 一次批量刮削的状态快照。
class ScrapeBatch {
  ScrapeBatch.fromJson(Map<String, dynamic> json)
    : id = json['id']?.toString() ?? '',
      cancelled = json['cancelled'] == true,
      contentType = (json['content_type'] ?? 'audiobook').toString(),
      workId = (json['work_id'] as num?)?.toInt() ?? 0,
      running = json['running'] == true,
      scanning = json['scanning'] == true,
      automatic = json['automatic'] == true,
      total = (json['total'] as num?)?.toInt() ?? 0,
      done = (json['done'] as num?)?.toInt() ?? 0,
      matched = (json['matched'] as num?)?.toInt() ?? 0,
      missed = (json['missed'] as num?)?.toInt() ?? 0,
      failed = (json['failed'] as num?)?.toInt() ?? 0,
      skipped = (json['skipped'] as num?)?.toInt() ?? 0,
      active = (json['active'] as num?)?.toInt() ?? 0,
      current = (json['current'] ?? '').toString(),
      error = (json['error'] ?? '').toString();

  final String contentType;
  final int workId, total, done, matched, missed, failed, skipped, active;
  final String id;
  final bool running, scanning, automatic, cancelled;
  final String current, error;

  double get fraction => total <= 0 ? 0 : (done / total).clamp(0.0, 1.0);
}

typedef ScrapeCandidates = ({
  List<ScrapeCandidate> candidates,
  List<String> failures,
});

/// 把刮削相关的请求收在一起，界面层不用记路径和超时。
class ScrapeTools {
  ScrapeTools(this.api);

  final CroonApi api;

  static const _scrapeTimeout = Duration(minutes: 3);
  static const _applyTimeout = Duration(minutes: 2);

  Future<List<ScrapePlugin>> plugins() async => (await api.list(
    '/plugins',
    'plugins',
  )).map(ScrapePlugin.fromJson).toList(growable: false);

  /// 单本刮削：服务端会按标题、系列名依次搜索，这里只拿候选。
  Future<ScrapeCandidates> scrapeWork(int workId) async {
    final data =
        await api.request(
              'POST',
              '/works/$workId/scrape',
              body: const <String, Object?>{},
              timeout: _scrapeTimeout,
            )
            as Map<String, dynamic>;
    return (
      candidates: (data['candidates'] as List? ?? const [])
          .map(
            (e) =>
                ScrapeCandidate.fromJson(Map<String, dynamic>.from(e as Map)),
          )
          .toList(growable: false),
      failures: (data['failures'] as List? ?? const [])
          .map((e) => e.toString())
          .toList(growable: false),
    );
  }

  Future<Work> applyWork(int workId, ScrapeCandidate candidate) async {
    final saved = await api.request(
      'POST',
      '/works/$workId/scrape/apply',
      body: {...candidate.toJson(), 'replace_metadata': true},
      timeout: _applyTimeout,
    );
    return Work.fromJson(Map<String, dynamic>.from(saved as Map));
  }

  /// 音乐按单曲刮削，服务端命中后直接落库，不用再选候选。
  Future<Map<String, dynamic>> scrapeTrack(int trackId) async =>
      Map<String, dynamic>.from(
        await api.request(
              'POST',
              '/tracks/$trackId/scrape',
              body: const <String, Object?>{},
              timeout: _scrapeTimeout,
            )
            as Map,
      );

  Future<List<ScrapeFailure>> failures(
    String contentType, {
    int workId = 0,
  }) async {
    final data = await api.get(
      '/scrape/failures',
      query: {
        'content_type': contentType,
        if (workId > 0) 'work_id': '$workId',
      },
    );
    return (data['failures'] as List? ?? const [])
        .map((e) => ScrapeFailure.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList(growable: false);
  }

  Future<void> cancelBatch(String id) async {
    await api.request('DELETE', '/scrape/batch/${Uri.encodeComponent(id)}');
  }

  Future<ScrapeBatch> startBatch({
    required String contentType,
    int workId = 0,
    int pluginId = 0,
    bool fallback = true,
    bool incremental = false,
    bool scanFirst = false,
    int parallel = 1,
  }) async {
    final data =
        await api.request(
              'POST',
              '/scrape/batch',
              body: {
                'content_type': contentType,
                if (workId > 0) 'work_id': workId,
                if (pluginId > 0) 'plugin_id': pluginId,
                'fallback': fallback,
                'incremental': incremental,
                if (scanFirst) 'scan_first': true,
                'parallel': parallel,
              },
            )
            as Map<String, dynamic>;
    return ScrapeBatch.fromJson(data);
  }

  /// 取这一类型最近一次批量任务；没有跑过就返回 null。
  Future<ScrapeBatch?> batch(String contentType, {int workId = 0}) async {
    final data = await api.get('/scrape/batch');
    for (final item in data['batches'] as List? ?? const []) {
      final batch = ScrapeBatch.fromJson(
        Map<String, dynamic>.from(item as Map),
      );
      if (batch.contentType != contentType) continue;
      if (workId > 0 && batch.workId != workId) continue;
      return batch;
    }
    return null;
  }
}
