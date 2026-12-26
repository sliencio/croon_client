import 'dart:convert';
import 'package:http/http.dart' as http;
import 'book_metadata.dart';
import 'localization.dart';
import 'playback_device.dart';

class ApiException implements Exception {
  ApiException(this.status, this.message, [this.body]);
  final int status;
  final String message;
  final Map<String, dynamic>? body;
  @override
  String toString() => message;
}

class CroonApi {
  CroonApi(Uri baseUri, {http.Client? client})
    : _baseUri = baseUri,
      cacheAddress = baseUri,
      _client = client ?? http.Client();
  Uri _baseUri;
  Uri get baseUri => _baseUri;
  Uri cacheAddress;
  String? cacheServerId;
  String? serverId;
  final http.Client _client;
  String? token;
  String? rememberToken;
  Map<String, dynamic>? member;
  Future<void>? _refreshingSession;

  static Uri parseAddress(
    String input, {
    CroonTranslator translate = croonText,
    String? defaultScheme,
  }) {
    final value = input.trim();
    final uri = Uri.tryParse(
      defaultScheme != null && !value.contains('://')
          ? '$defaultScheme://$value'
          : value,
    );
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
    bool retrySession = true,
    bool followRedirects = true,
  }) async {
    final request = http.Request(method, uri(path, query))
      ..followRedirects = followRedirects;
    request.headers['Accept'] = 'application/json';
    request.headers['Accept-Language'] = croonLocale.toLanguageTag();
    final requestToken = token;
    if (authenticated && requestToken != null) {
      request.headers['Authorization'] = 'Bearer $requestToken';
    }
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final response = await http.Response.fromStream(
      await _client.send(request).timeout(timeout),
    ).timeout(timeout);
    if (response.statusCode == 401 &&
        authenticated &&
        retrySession &&
        rememberToken != null) {
      if (token == requestToken) await renewSession(timeout: timeout);
      return this.request(
        method,
        path,
        body: body,
        query: query,
        timeout: timeout,
        retrySession: false,
        followRedirects: followRedirects,
      );
    }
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

  Future<int?> musicPlaylistId(String title) async {
    final rows = await list(
      '/playlists',
      'playlists',
      query: {'content_type': 'music'},
    );
    for (final row in rows) {
      if (row['content_type'] == 'music' && row['title'] == title.trim()) {
        return row['id'] as int;
      }
    }
    return null;
  }

  Future<int> ensureMusicPlaylist(String title) async {
    final existing = await musicPlaylistId(title);
    if (existing != null) return existing;
    final created = await request(
      'POST',
      '/playlists',
      body: {'title': title, 'content_type': 'music'},
    );
    return created['id'] as int;
  }

  Future<Map<String, dynamic>> addSongNames(
    String title,
    List<String> names, {
    int? playlistId,
  }) async {
    final id = playlistId ?? await musicPlaylistId(title);
    try {
      return await request(
            'POST',
            id == null ? '/playlists' : '/playlists/$id/songs',
            body: {'title': title, 'content_type': 'music', 'songs': names},
          )
          as Map<String, dynamic>;
    } on ApiException catch (e) {
      if (id == null || (e.status != 404 && e.status != 405)) rethrow;
    }

    // 旧服务端只有逐首添加接口。先确认歌单仍存在，再按可见曲库匹配。
    final existing = (await list(
      '/playlists/$id',
      'songs',
    )).map((row) => row['id']).toSet();
    String key(String text) => text
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[._]'), '')
        .replaceAll('’', "'")
        .replaceAll(RegExp(r'\s+'), ' ');
    final index = <String, int>{};
    await listAll(
      '/music/songs',
      'songs',
      onPage: (rows) {
        for (final row in rows) {
          final song = Song.fromJson(row);
          for (final value in [song.title, song.displayTitle]) {
            index.putIfAbsent(key(value), () => song.id);
          }
        }
      },
    );
    final unmatched = <String>[];
    var added = 0;
    for (final name in names) {
      final value = key(name);
      if (value.isEmpty) continue;
      final track =
          index[value] ??
          index.entries
              .where((entry) => entry.key.contains(value))
              .firstOrNull
              ?.value;
      if (track == null) {
        unmatched.add(name);
        continue;
      }
      if (!existing.add(track)) continue;
      await request('PUT', '/playlists/$id/tracks/$track');
      added++;
    }
    return {'added_count': added, 'unmatched': unmatched};
  }

  Future<void> login(
    String handle,
    String secret, {
    bool remember = false,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final data =
        await request(
              'POST',
              '/session',
              authenticated: false,
              followRedirects: false,
              timeout: timeout,
              body: {
                'handle': handle,
                'secret': secret,
                if (remember) 'remember': true,
              },
            )
            as Map<String, dynamic>;
    _applySession(data);
    rememberToken = data['remember_token'] as String?;
  }

  void _applySession(Map<String, dynamic> data) {
    final identity = data['server_id'] as String?;
    if (serverId != null && serverId != identity) {
      throw const FormatException('Server identity mismatch');
    }
    token = data['token'] as String;
    serverId = identity;
    member = Map<String, dynamic>.from(data['member'] as Map);
  }

  Future<void> restoreSession({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    if (rememberToken != null) {
      await renewSession(timeout: timeout);
    } else {
      member = Map<String, dynamic>.from(
        await request('GET', '/me', timeout: timeout, followRedirects: false)
            as Map,
      );
    }
  }

  Future<void> renewSession({required Duration timeout}) =>
      _refreshingSession ??= _renewSession(timeout).whenComplete(() {
        _refreshingSession = null;
      });

  Future<void> _renewSession(Duration timeout) async {
    final data = await request(
      'POST',
      '/session/restore',
      authenticated: false,
      timeout: timeout,
      followRedirects: false,
      body: {'remember_token': rememberToken},
    );
    _applySession(Map<String, dynamic>.from(data as Map));
  }

  Future<String?> identifyServer() async {
    final response = await request(
      'GET',
      '/about',
      authenticated: false,
      followRedirects: false,
      timeout: const Duration(seconds: 4),
    );
    if (response is! Map || response['name'] != 'croon-server') {
      throw const FormatException('Invalid server response');
    }
    return response['server_id'] as String?;
  }

  void useConnection(CroonApi connection) {
    _baseUri = connection.baseUri;
    token = connection.token;
    member = connection.member;
    serverId = connection.serverId;
  }

  Future<void> prepareAudioSession() async {
    if (rememberToken == null) return;
    final parts = token?.split('.');
    if (parts?.length == 3) {
      try {
        final claims =
            jsonDecode(
                  utf8.decode(base64Url.decode(base64Url.normalize(parts![1]))),
                )
                as Map;
        final expires = claims['exp'] as num?;
        if (expires != null &&
            expires * 1000 >
                DateTime.now()
                    .add(const Duration(minutes: 1))
                    .millisecondsSinceEpoch) {
          return;
        }
      } on FormatException {
        // The server can issue a fresh access token if it cannot be read here.
      }
    }
    await renewSession(timeout: const Duration(seconds: 8));
  }

  Future<void> revokeSession() async {
    final device = rememberToken;
    if (device == null) return;
    await request(
      'POST',
      '/session/revoke',
      authenticated: false,
      timeout: const Duration(seconds: 4),
      body: {'remember_token': device},
    );
  }

  Future<Position> savePosition(
    int workId,
    Position position, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final device = await PlaybackDevice.current;
    final result = await request(
      'PUT',
      '/works/$workId/position',
      body: {...position.toJson(), ...device.toJson()},
      timeout: timeout,
    );
    return Position.fromJson(Map<String, dynamic>.from(result as Map));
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
    bool Function()? isCurrent,
    void Function(List<Map<String, dynamic>>)? onPage,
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
      if (isCurrent?.call() == false) return result;
      if (rows.isNotEmpty) onPage?.call(rows);
      final total = (page['total'] as num?)?.toInt() ?? result.length;
      if (rows.isEmpty || result.length >= total) {
        return result;
      }
    }
  }

  Uri audioUri(int trackId, {bool includeToken = false}) =>
      uri('/tracks/$trackId/audio', includeToken ? {'token': token!} : null);
  Uri transcodedAudioUri(int trackId, {bool includeToken = false}) => uri(
    '/tracks/$trackId/transcode',
    {'format': 'mp3', if (includeToken && token != null) 'token': token!},
  );

  /// 上传自定义封面，服务端会把它锁住，防止一键刮削替换。
  Future<Map<String, dynamic>> uploadCover(
    int workId,
    String filename,
    List<int> bytes,
  ) async {
    final request = http.MultipartRequest('POST', uri('/works/$workId/cover'));
    request.headers['Accept'] = 'application/json';
    request.headers['Accept-Language'] = croonLocale.toLanguageTag();
    if (token != null) request.headers['Authorization'] = 'Bearer $token';
    request.files.add(
      http.MultipartFile.fromBytes('file', bytes, filename: filename),
    );
    final timeout = const Duration(seconds: 30);
    final response = await http.Response.fromStream(
      await _client.send(request).timeout(timeout),
    ).timeout(timeout);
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
    return Map<String, dynamic>.from(data as Map);
  }

  String get cacheIdentity => cacheServerId == null
      ? "$cacheAddress|${member?['id']}|${member?['handle'] ?? ''}"
      : "server:$cacheServerId|${member?['id']}";
  Map<String, String> get authorization => {'Authorization': 'Bearer $token'};
  void close() => _client.close();
}

class Work {
  Work.fromJson(Map<String, dynamic> json, {ShelfProgress? previousProgress})
    : id = json['id'] as int,
      sourceId = json['source_id'] as int,
      title = (json['title'] ?? '').toString(),
      _author = (json['author'] ?? '').toString(),
      _narrator = (json['narrator'] ?? '').toString(),
      collectionId = (json['collection_id'] as num?)?.toInt(),
      summary = (json['summary'] ?? '').toString(),
      contentType = (json['content_type'] ?? 'audiobook').toString(),
      cover = json['cover_path'] != null,
      coverHash = (json['cover_hash'] ?? '').toString(),
      lockedFields = (json['locked_fields'] as num?)?.toInt() ?? 0,
      trackCount = (json['track_count'] as num?)?.toInt() ?? 0,
      totalMs = (json['total_ms'] as num?)?.toInt() ?? 0,
      shelfProgress = json['shelf_progress'] is Map
          ? ShelfProgress(
              Map<String, dynamic>.from(json['shelf_progress'] as Map),
            )
          : previousProgress;
  final int id, sourceId, trackCount, totalMs;
  final int? collectionId;
  final String title, _author, _narrator, summary, contentType;
  late final BookMetadata _credits = contentType == 'audiobook'
      ? BookMetadata.parse(title, _author, _narrator, summary, libraryTitle: true)
      : BookMetadata(title, _author, _narrator);
  String get displayTitle => _credits.title;
  String get author => _credits.author;
  String get narrator => _credits.narrator;
  final bool cover;

  /// 封面内容指纹。图片没变就一直用它做缓存键。
  final String coverHash;

  /// 用户锁定的字段位掩码；一键刮削不会覆盖这些字段。
  final int lockedFields;
  final ShelfProgress? shelfProgress;
  Map<String, Object?> toJson() => {
    'id': id,
    'source_id': sourceId,
    'title': title,
    'author': author,
    'narrator': narrator,
    'collection_id': collectionId,
    'summary': summary,
    'content_type': contentType,
    'cover_path': cover ? 'available' : null,
    if (coverHash.isNotEmpty) 'cover_hash': coverHash,
    'track_count': trackCount,
    'total_ms': totalMs,
    if (shelfProgress case final progress?) 'shelf_progress': progress.toJson(),
  };
}

class ShelfProgress {
  ShelfProgress(Map<String, dynamic> json)
    : ordinal = (json['chapter_ordinal'] as num?)?.toInt() ?? 0,
      offsetMs = (json['offset_ms'] as num?)?.toInt() ?? 0,
      finished = json['finished'] == true,
      readCount = (json['read_count'] as num?)?.toInt() ?? 0,
      readComplete = json['read_complete'] == true;

  const ShelfProgress.marked(this.readCount)
    : ordinal = 0,
      offsetMs = 0,
      finished = false,
      readComplete = false;

  final int ordinal, offsetMs, readCount;
  final bool finished, readComplete;

  Map<String, Object?> toJson() => {
    'chapter_ordinal': ordinal,
    'offset_ms': offsetMs,
    'finished': finished,
    'read_count': readCount,
    'read_complete': readComplete,
  };

  double? fraction(int trackCount) {
    if (trackCount <= 0) return null;
    if (readComplete) return 1;
    return (readCount / trackCount).clamp(0.0, 1.0);
  }
}

class RecentItem {
  RecentItem({
    required this.work,
    required this.position,
    this.song,
    this.chapterOrdinal,
    this.trackDurationMs,
    this.chapter = '',
    this.canLoadBookHistory = false,
  });

  RecentItem.fromJson(
    Map<String, dynamic> json, {
    this.canLoadBookHistory = false,
  }) : chapter = (json['chapter'] as String?) ?? '',
       trackDurationMs = (json['track_duration_ms'] as num?)?.toInt(),
       chapterOrdinal = (json['chapter_ordinal'] as num?)?.toInt(),
       work = Work.fromJson(Map<String, dynamic>.from(json['work'] as Map)),
       position = Position.fromJson(
         Map<String, dynamic>.from(json['position'] as Map? ?? const {}),
       ),
       song = json['song'] is Map
           ? Song.fromJson(Map<String, dynamic>.from(json['song'] as Map))
           : null;

  final Work work;
  final Position position;
  final Song? song;
  final String chapter;
  final int? chapterOrdinal;
  final int? trackDurationMs;
  final bool canLoadBookHistory;

  RecentItem withWork(Work updated) => RecentItem(
    work: updated,
    position: position,
    song: song,
    chapter: chapter,
    chapterOrdinal: chapterOrdinal,
    trackDurationMs: trackDurationMs,
    canLoadBookHistory: canLoadBookHistory,
  );
}

class Song {
  Song.fromJson(Map<String, dynamic> json)
    : id = (json['id'] as num).toInt(),
      workId = (json['work_id'] as num).toInt(),
      title = (json['title'] ?? '').toString(),
      displayTitle =
          json['display_title'] as String? ??
          _legacyDisplayTitle(
            (json['title'] ?? '').toString(),
            (json['artist'] ?? '').toString(),
          ),
      album = (json['album_title'] ?? '').toString(),
      albumArtist = (json['album_artist'] ?? '').toString(),
      albumKey = (json['album_key'] ?? '').toString(),
      artist = (json['artist'] ?? '').toString(),
      audioFormat = json['audio_format'] as String? ?? '',
      strm = json['strm'] == true,
      durationMs = (json['duration_ms'] as num?)?.toInt() ?? 0,
      ordinal = (json['ordinal'] as num?)?.toInt() ?? 0,
      trackCover = json['track_cover'] == true,
      albumCover = json['cover_path'] != null,
      coverHash = (json['cover_hash'] ?? '').toString();
  final int id, workId, durationMs, ordinal;
  final bool trackCover, albumCover, strm;
  final String coverHash;
  String get albumGroup => albumKey.isEmpty ? 'directory:$workId' : albumKey;
  Work get albumWork => Work.fromJson({
    'id': workId,
    'source_id': 0,
    'title': album,
    'author': artist,
    'content_type': 'music',
    'cover_path': albumCover ? 'available' : null,
    'cover_hash': coverHash,
  });
  Track get track => Track.fromJson({
    'id': id,
    'title': title,
    'ordinal': ordinal,
    'duration_ms': durationMs,
    'track_cover': trackCover,
    if (trackCover) 'cover_hash': coverHash,
    'audio_format': audioFormat,
    'strm': strm,
  });
  Map<String, Object?> toJson() => {
    ...track.toJson(),
    'work_id': workId,
    'display_title': displayTitle,
    'album_title': album,
    'artist': artist,
    'album_artist': albumArtist,
    'album_key': albumKey,
    'cover_path': albumCover ? 'available' : null,
    'cover_hash': coverHash,
  };
  final String title,
      displayTitle,
      album,
      artist,
      albumArtist,
      albumKey,
      audioFormat;

  static final _creditSeparator = RegExp(r'[\s._&＆,，()（）·-]');
  static final _qualitySuffix = RegExp(
    r'_(?:h|l|hq|lq|sq)$',
    caseSensitive: false,
  );
  static final _encodedInitials = RegExp(r'\b[A-Z](?:_[A-Z]){1,6}_?\b');

  static String _legacyDisplayTitle(String title, String artist) {
    final separator = title.indexOf(' - ');
    if (separator == -1 || artist.trim().isEmpty) return title;
    String creditKey(String credit) =>
        credit.toLowerCase().replaceAll(_creditSeparator, '');
    if (creditKey(artist) != creditKey(title.substring(0, separator))) {
      return title;
    }
    final name = title
        .substring(separator + 3)
        .trim()
        .replaceFirst(_qualitySuffix, '');
    if (name.isEmpty) return title;
    return name.replaceAllMapped(
      _encodedInitials,
      (match) => match[0]!.replaceAll('_', '.'),
    );
  }
}

class MusicAlbum {
  MusicAlbum(this.songs);

  final List<Song> songs;
  Song get first => songs.first;
  Song get cover =>
      songs.where((song) => song.albumCover || song.trackCover).firstOrNull ??
      first;
  String get artist =>
      first.albumArtist.isEmpty ? first.artist : first.albumArtist;

  static List<MusicAlbum> group(List<Song> songs) {
    final albums = <String, List<Song>>{};
    for (final song in songs) {
      (albums[song.albumGroup] ??= []).add(song);
    }
    return albums.values.map(MusicAlbum.new).toList();
  }
}

class EmbeddedChapter {
  EmbeddedChapter.fromJson(Map<String, dynamic> json)
    : start = Duration(milliseconds: (json['start_ms'] as num).toInt()),
      end = Duration(milliseconds: (json['end_ms'] as num).toInt());

  final Duration start, end;
}

class Track {
  Track.fromJson(Map<String, dynamic> json)
    : id = json['id'] as int,
      title = (json['title'] ?? '').toString(),
      ordinal = (json['ordinal'] as num?)?.toInt() ?? 0,
      durationMs = (json['duration_ms'] as num?)?.toInt() ?? 0,
      cover = json['track_cover'] == true,
      coverHash = (json['cover_hash'] ?? '').toString(),
      audioFormat = json['audio_format'] as String? ?? '',
      strm = json['strm'] == true;
  final int id, ordinal, durationMs;
  final String title, audioFormat;
  final bool cover, strm;
  final String coverHash;
  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'ordinal': ordinal,
    'duration_ms': durationMs,
    if (cover) 'track_cover': true,
    if (coverHash.isNotEmpty) 'cover_hash': coverHash,
    if (audioFormat.isNotEmpty) 'audio_format': audioFormat,
    if (strm) 'strm': true,
  };
}

class Position {
  Position({
    this.trackId,
    this.offsetMs = 0,
    this.revision = 0,
    this.finished = false,
    this.touchedAt,
    this.device = const PlaybackDevice(''),
  });
  factory Position.fromJson(Map<String, dynamic> json) => Position(
    trackId: (json['track_id'] as num?)?.toInt(),
    offsetMs: (json['offset_ms'] as num?)?.toInt() ?? 0,
    revision: (json['revision'] as num?)?.toInt() ?? 0,
    finished: json['finished'] == true,
    touchedAt: DateTime.tryParse(json['touched_at'] as String? ?? ''),
    device: PlaybackDevice.fromJson(json),
  );
  final int? trackId;
  final int offsetMs, revision;
  final bool finished;
  final DateTime? touchedAt;
  final PlaybackDevice device;
  Map<String, Object?> toJson() => {
    'track_id': trackId,
    'offset_ms': offsetMs,
    'revision': revision,
    'finished': finished,
  };
}
