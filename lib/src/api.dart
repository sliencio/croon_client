import 'dart:convert';
import 'package:http/http.dart' as http;
import 'localization.dart';

class ApiException implements Exception {
  ApiException(this.status, this.message, [this.body]);
  final int status;
  final String message;
  final Map<String, dynamic>? body;
  @override
  String toString() => message;
}

class CroonApi {
  CroonApi(this.baseUri, {http.Client? client})
    : _client = client ?? http.Client();
  final Uri baseUri;
  final http.Client _client;
  String? token;
  Map<String, dynamic>? member;

  static Uri parseAddress(
    String input, {
    CroonTranslator translate = croonText,
  }) {
    final uri = Uri.tryParse(input.trim());
    if (uri == null ||
        !['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw FormatException(translate("请输入有效的服务器地址，例如 https://example.com"));
    }
    return uri.replace(path: uri.path.replaceAll(RegExp(r'/+$'), ''));
  }

  Uri uri(String path, [Map<String, String>? query]) => baseUri.replace(
    path: '${baseUri.path}$path',
    queryParameters: query == null || query.isEmpty ? null : query,
  );

  Future<dynamic> request(
    String method,
    String path, {
    Object? body,
    Map<String, String>? query,
    bool authenticated = true,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final request = http.Request(method, uri(path, query));
    request.headers['Accept'] = 'application/json';
    request.headers['Accept-Language'] = croonLocale.toLanguageTag();
    if (authenticated && token != null) {
      request.headers['Authorization'] = 'Bearer $token';
    }
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final response = await http.Response.fromStream(
      await _client.send(request).timeout(timeout),
    );
    dynamic data;
    if (response.bodyBytes.isNotEmpty) {
      try {
        data = jsonDecode(utf8.decode(response.bodyBytes));
      } on FormatException {
        data = null;
      }
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final map = data is Map<String, dynamic> ? data : null;
      final error = map?['error'];
      final message = error is Map ? error['message']?.toString() : null;
      throw ApiException(
        response.statusCode,
        message ?? croonText("服务器请求失败（{0}）", [response.statusCode]),
        map,
      );
    }
    return data;
  }

  Future<void> login(String handle, String secret) async {
    final data =
        await request(
              'POST',
              '/session',
              authenticated: false,
              body: {'handle': handle, 'secret': secret},
            )
            as Map<String, dynamic>;
    token = data['token'] as String;
    member = Map<String, dynamic>.from(data['member'] as Map);
  }

  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, String>? query,
  }) async => Map<String, dynamic>.from(
    await request('GET', path, query: query) as Map,
  );
  Future<List<Map<String, dynamic>>> list(
    String path,
    String key, {
    Map<String, String>? query,
  }) async {
    final data = await get(path, query: query);
    return (data[key] as List? ?? [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  Future<List<Map<String, dynamic>>> listAll(
    String path,
    String key, {
    int pageSize = 200,
    Map<String, String> query = const {},
  }) async {
    final result = <Map<String, dynamic>>[];
    while (true) {
      final page = await get(
        path,
        query: {...query, 'limit': '$pageSize', 'offset': '${result.length}'},
      );
      final rows = (page[key] as List? ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      result.addAll(rows);
      final total = (page['total'] as num?)?.toInt() ?? result.length;
      if (rows.isEmpty || result.length >= total) return result;
    }
  }

  Uri audioUri(int trackId, {bool includeToken = false}) =>
      uri('/tracks/$trackId/audio', includeToken ? {'token': token!} : null);
  Map<String, String> get authorization => {'Authorization': 'Bearer $token'};
  void close() => _client.close();
}

class Work {
  Work.fromJson(Map<String, dynamic> json)
    : id = json['id'] as int,
      sourceId = json['source_id'] as int,
      title = (json['title'] ?? '').toString(),
      author = (json['author'] ?? '').toString(),
      narrator = (json['narrator'] ?? '').toString(),
      summary = (json['summary'] ?? '').toString(),
      contentType = (json['content_type'] ?? 'audiobook').toString(),
      cover = json['cover_path'] != null,
      trackCount = (json['track_count'] as num?)?.toInt() ?? 0,
      totalMs = (json['total_ms'] as num?)?.toInt() ?? 0;
  final int id, sourceId, trackCount, totalMs;
  final String title, author, narrator, summary, contentType;
  final bool cover;
  Map<String, Object?> toJson() => {
    'id': id,
    'source_id': sourceId,
    'title': title,
    'author': author,
    'narrator': narrator,
    'summary': summary,
    'content_type': contentType,
    'cover_path': cover ? 'available' : null,
    'track_count': trackCount,
    'total_ms': totalMs,
  };
}

class Song {
  Song.fromJson(Map<String, dynamic> json)
    : id = (json['id'] as num).toInt(),
      workId = (json['work_id'] as num).toInt(),
      title = (json['title'] ?? '').toString(),
      album = (json['album_title'] ?? '').toString(),
      artist = (json['artist'] ?? '').toString(),
      durationMs = (json['duration_ms'] as num?)?.toInt() ?? 0,
      ordinal = (json['ordinal'] as num?)?.toInt() ?? 0,
      trackCover = json['track_cover'] == true,
      albumCover = json['cover_path'] != null;
  final int id, workId, durationMs, ordinal;
  final bool trackCover, albumCover;
  Work get albumWork => Work.fromJson({
    'id': workId,
    'source_id': 0,
    'title': album,
    'author': artist,
    'content_type': 'music',
    'cover_path': albumCover ? 'available' : null,
  });
  Track get track => Track.fromJson({
    'id': id,
    'title': title,
    'ordinal': ordinal,
    'duration_ms': durationMs,
  });
  final String title, album, artist;
}

class Track {
  Track.fromJson(Map<String, dynamic> json)
    : id = json['id'] as int,
      title = (json['title'] ?? '').toString(),
      ordinal = (json['ordinal'] as num?)?.toInt() ?? 0,
      durationMs = (json['duration_ms'] as num?)?.toInt() ?? 0;
  final int id, ordinal, durationMs;
  final String title;
  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'ordinal': ordinal,
    'duration_ms': durationMs,
  };
}

class Position {
  Position({
    this.trackId,
    this.offsetMs = 0,
    this.revision = 0,
    this.finished = false,
  });
  factory Position.fromJson(Map<String, dynamic> json) => Position(
    trackId: (json['track_id'] as num?)?.toInt(),
    offsetMs: (json['offset_ms'] as num?)?.toInt() ?? 0,
    revision: (json['revision'] as num?)?.toInt() ?? 0,
    finished: json['finished'] == true,
  );
  final int? trackId;
  final int offsetMs, revision;
  final bool finished;
  Map<String, Object?> toJson() => {
    'track_id': trackId,
    'offset_ms': offsetMs,
    'revision': revision,
    'finished': finished,
  };
}
