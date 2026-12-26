import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'api.dart';
import 'cache_storage.dart';
import 'cache_storage_stub.dart'
    if (dart.library.io) 'cache_storage_io.dart'
    as platform;
import 'chapter_label.dart';
import 'localization.dart';

class CachedTrack {
  CachedTrack(this.work, this.track, this.file, this.bytes);
  factory CachedTrack.fromJson(Map<String, dynamic> value) => CachedTrack(
    Work.fromJson(Map<String, dynamic>.from(value['work'] as Map)),
    Track.fromJson(Map<String, dynamic>.from(value['track'] as Map)),
    value['file'] as String,
    value['bytes'] as int,
  );

  final Work work;
  final Track track;
  final String file;
  final int bytes;
  Map<String, Object?> toJson() => {
    'work': work.toJson(),
    'track': track.toJson(),
    'file': file,
    'bytes': bytes,
  };
}

class _Download {
  _Download(this.work, this.track, {required this.automatic});
  final Work work;
  final Track track;
  String get label => work.contentType != 'audiobook'
      ? track.title
      : track.ordinal > 0
      ? formatChapterLabel(track.ordinal)
      : work.title;
  bool automatic;
  int received = 0;
  int? total;
  final abort = Completer<void>();
  final done = Completer<void>();
}

class AudioCache extends ChangeNotifier {
  AudioCache(
    this.api, {
    this.podcasts = false,
    http.Client? client,
    Connectivity? connectivity,
    Future<CacheStorage?> Function(String)? openStorage,
  }) : _client = client ?? http.Client(),
       _connectivity = connectivity ?? Connectivity(),
       _openStorage = openStorage ?? platform.open {
    ready = _initialize();
  }

  final CroonApi api;
  final bool podcasts;
  final http.Client _client;
  final Connectivity _connectivity;
  final Future<CacheStorage?> Function(String) _openStorage;
  late final Future<void> ready;
  CacheStorage? _storage;
  StreamSubscription<List<ConnectivityResult>>? _network;
  bool _closed = false, _initialized = false;
  bool _connected = false, _cellular = false;
  bool reportDownloadProgress = true;
  bool autoEnabled = false;
  bool prefetchNext = false;
  bool allowCellular = false;
  int episodeCount = 3;
  int autoLimitMiB = 1024;
  int? freeBytes;
  final _skipped = <int>{};
  _Download? _failed;
  int get bytesUsed =>
      _entries.values.fold(0, (sum, entry) => sum + entry.bytes);
  String? get activeTitle => _active?.label;
  int? get activeId => _active?.track.id;
  int get activeBytes => _active?.received ?? 0;
  int? get activeTotal => _active?.total;
  double? progressFor(int id) {
    final job = _active;
    final total = job?.total;
    return job?.track.id == id && total != null && total > 0
        ? (job!.received / total).clamp(0.0, 1.0)
        : null;
  }

  bool get canRetry => _failed != null;

  Future<void> refreshSpace() async {
    freeBytes = await _storage?.freeBytes();
    _changed();
  }

  void cancel(int id) {
    _skipped.add(id);
    for (final job in _pending.where((job) => job.track.id == id).toList()) {
      _cancel(job);
    }
    if (_active case final active? when active.track.id == id) _cancel(active);
    _drain();
  }

  Future<void> retry() async {
    final failed = _failed;
    if (failed == null) return;
    _failed = null;
    if (!failed.automatic) {
      await enqueue(failed.work, failed.track);
    } else {
      error = null;
      _skipped.remove(failed.track.id);
      _scheduleAutomatic();
    }
  }

  String? error;
  final _entries = <int, CachedTrack>{};
  final _removingFiles = <int>{};
  final _positions = <int, Position>{};
  // 进度可被下一章覆盖，已听完的章节需要逐条保留。
  final _pendingReads = <int, int>{};
  Map<int, int> get pendingReads => UnmodifiableMapView(_pendingReads);
  bool get hasPendingPlayback =>
      _pendingReads.isNotEmpty || _pendingPositions.isNotEmpty;

  Future<void> queueRead(int workId, int trackId) {
    _pendingReads[trackId] = workId;
    return _persist();
  }

  // 打开书籍时本地索引可能还在读取，须在待同步记录对外可见前应用重置。
  Map<int, int>? _earlyResets = {};

  Future<void> resetBookProgress(int workId, int revision) {
    if (_earlyResets != null) {
      _earlyResets![workId] = revision;
      return Future.value();
    }
    _resetBook(workId, revision);
    return _persist();
  }

  void _resetBook(int workId, int revision) {
    _positions.remove(workId);
    _pendingPositions.remove(workId);
    _revisions[workId] = revision;
    _pendingReads.removeWhere((_, work) => work == workId);
  }

  Future<void> removeReads(int workId, {int? trackId}) {
    if (trackId == null) {
      _pendingReads.removeWhere((_, work) => work == workId);
    } else if (_pendingReads[trackId] == workId) {
      _pendingReads.remove(trackId);
    }
    return _persist();
  }

  final _pendingPositions = <int, Position>{};
  final _revisions = <int, int>{};
  final _pending = Queue<_Download>();
  _Download? _active;
  Future<void> _writes = Future.value();
  Work? _playingWork;
  List<Track> _tracks = [];
  int _index = -1;

  bool get supported => platform.supported;
  bool get available => _storage != null;
  bool get initialized => _initialized;
  bool get cellularBlocked => _cellular && !allowCellular;
  List<CachedTrack> get entries => _entries.values.toList(growable: false);
  int get pendingCount => _pending.length + (_active == null ? 0 : 1);
  bool contains(int id) => _entries.containsKey(id);
  bool downloading(int id) =>
      (_active?.track.id == id && !_active!.abort.isCompleted) ||
      _pending.any((d) => d.track.id == id);
  Position? localPosition(int workId) => _positions[workId];
  int revisionFor(int id) => _revisions[id] ?? _positions[id]?.revision ?? 0;

  void rememberRevision(int id, int revision) {
    if (!available || _closed || revision <= revisionFor(id)) return;
    _revisions[id] = revision;
    unawaited(_persist().catchError((Object _) {}));
  }

  Map<int, Position> get pendingPositions => Map.of(_pendingPositions);

  Future<void> queuePosition(int workId, Position position) async {
    await ready;
    if (!available || _closed) return;
    if (contains(position.trackId ?? -1)) _positions[workId] = position;
    _pendingPositions[workId] = position;
    await _persist();
  }

  Future<void> acknowledgePosition(
    int workId,
    Position sent,
    Position remote, {
    bool conflict = false,
  }) async {
    final latest = _pendingPositions[workId];
    _revisions[workId] = remote.revision;
    if (conflict || identical(latest, sent)) {
      _pendingPositions.remove(workId);
      if (contains(remote.trackId ?? -1)) {
        _positions[workId] = remote;
      } else {
        _positions.remove(workId);
      }
    } else if (latest != null && latest.revision == sent.revision) {
      _pendingPositions[workId] = Position(
        trackId: latest.trackId,
        offsetMs: latest.offsetMs,
        revision: remote.revision,
        finished: latest.finished,
      );
    }
    await _persist();
  }

  Future<void> _initialize() async {
    try {
      final id = api.member?['id'];
      if (!supported || id == null) return;
      final namespace = sha256
          .convert(
            utf8.encode(
              podcasts ? 'podcasts/${api.cacheIdentity}' : api.cacheIdentity,
            ),
          )
          .toString();
      final storage = await _openStorage(namespace);
      if (storage == null || _closed) return;
      _storage = storage;
      final raw = await storage.read('index.json');
      if (raw != null) {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        autoEnabled = data['enabled'] == true;
        prefetchNext = data['prefetch_next'] == true;
        allowCellular = data['allow_cellular'] == true;
        episodeCount = ((data['count'] as int?) ?? 3).clamp(1, 20);
        autoLimitMiB = (data['auto_limit_mib'] as int?) ?? 1024;
        if (![128, 256, 512, 1024, 2048, 4096, 8192].contains(autoLimitMiB)) {
          autoLimitMiB = 1024;
        }
        for (final value in (data['entries'] as List? ?? [])) {
          final entry = CachedTrack.fromJson(
            Map<String, dynamic>.from(value as Map),
          );
          if (RegExp(r'^\d+\.[a-z0-9]+$').hasMatch(entry.file) &&
              await storage.locate(entry.file) != null) {
            _entries[entry.track.id] = entry;
          }
        }
        final positions = data['positions'] as Map<String, dynamic>? ?? {};
        for (final item in positions.entries) {
          _positions[int.parse(item.key)] = Position.fromJson(
            Map<String, dynamic>.from(item.value as Map),
          );
        }
        final revisions = data['revisions'] as Map<String, dynamic>? ?? {};
        for (final item in revisions.entries) {
          _revisions[int.parse(item.key)] = item.value as int;
        }
        final reads = data['pending_reads'] as Map<String, dynamic>? ?? {};
        for (final item in reads.entries) {
          _pendingReads[int.parse(item.key)] = item.value as int;
        }
        final pending =
            data['pending_positions'] as Map<String, dynamic>? ?? {};
        for (final item in pending.entries) {
          _pendingPositions[int.parse(item.key)] = Position.fromJson(
            Map<String, dynamic>.from(item.value as Map),
          );
        }
      }
      final resets = _earlyResets!;
      _earlyResets = null;
      if (resets.isNotEmpty) {
        resets.forEach(_resetBook);
        await _persist();
      }
      await storage.cleanOrphans(
        _entries.values.map((entry) => entry.file).toSet(),
      );
      unawaited(refreshSpace());
      if (_closed) return;
      try {
        _updateNetwork(await _connectivity.checkConnectivity());
        if (!_closed) {
          _network = _connectivity.onConnectivityChanged.listen(
            _updateNetwork,
            onError: (Object _) {},
          );
        }
      } catch (_) {
        // 网络类型检测不可用时，仍允许手动请求。
      }
    } catch (_) {
      _storage = null;
      error = croonText("无法读取本地缓存");
    } finally {
      _earlyResets = null;
      _initialized = true;
      _changed();
      _scheduleAutomatic();
    }
  }

  void _changed() {
    if (!_closed) notifyListeners();
  }

  Future<void> _persist() {
    final storage = _storage;
    if (storage == null) return Future.value();
    final snapshot = jsonEncode({
      'enabled': autoEnabled,
      'prefetch_next': prefetchNext,
      'allow_cellular': allowCellular,
      'count': episodeCount,
      'auto_limit_mib': autoLimitMiB,
      'entries': _entries.values.map((entry) => entry.toJson()).toList(),
      'revisions': _revisions.map((id, revision) => MapEntry('$id', revision)),
      'pending_reads': _pendingReads.map((id, work) => MapEntry('$id', work)),
      'pending_positions': _pendingPositions.map(
        (id, position) => MapEntry('$id', position.toJson()),
      ),
      'positions': _positions.map(
        (id, position) => MapEntry('$id', position.toJson()),
      ),
    });
    final write = _writes.then((_) => storage.write('index.json', snapshot));
    _writes = write.catchError((Object _) {});
    return write;
  }

  Future<void> setPolicy({
    bool? enabled,
    bool? prefetchNext,
    bool? allowCellular,
    int? count,
    int? limitMiB,
  }) async {
    await ready;
    if (!available || _closed) return;
    autoEnabled = enabled ?? autoEnabled;
    this.prefetchNext = prefetchNext ?? this.prefetchNext;
    this.allowCellular = allowCellular ?? this.allowCellular;
    episodeCount = (count ?? episodeCount).clamp(1, 20);
    autoLimitMiB = (limitMiB ?? autoLimitMiB).clamp(128, 8192);
    _skipped.clear();
    _scheduleAutomatic();
    _changed();
    await _persist();
  }

  Future<void> refreshNetwork() async {
    await ready;
    if (!available || _closed) return;
    try {
      _updateNetwork(await _connectivity.checkConnectivity());
    } catch (_) {
      _updateNetwork(const []);
    }
  }

  void _updateNetwork(List<ConnectivityResult> results) {
    final connected = results.any(
      (result) => result != ConnectivityResult.none,
    );
    final cellular =
        results.contains(ConnectivityResult.mobile) &&
        !results.contains(ConnectivityResult.wifi) &&
        !results.contains(ConnectivityResult.ethernet);
    if (connected == _connected && cellular == _cellular) return;
    _connected = connected;
    _cellular = cellular;
    _scheduleAutomatic();
    _changed();
  }

  void updatePlayback(Work work, List<Track> tracks, int index) {
    _playingWork = work;
    _tracks = tracks;
    _index = index;
    _scheduleAutomatic();
  }

  void _scheduleAutomatic() {
    if (!available || _closed) return;
    final work = _playingWork;
    final desired =
        (autoEnabled || prefetchNext) &&
            _connected &&
            !cellularBlocked &&
            work?.contentType == 'audiobook' &&
            _index >= 0
        ? _tracks.skip(_index + 1).take(autoEnabled ? episodeCount : 1).toList()
        : <Track>[];
    final ids = desired.map((track) => track.id).toSet();
    for (final job in _pending.toList()) {
      if (job.automatic && !ids.contains(job.track.id)) _cancel(job);
    }
    final active = _active;
    if (active != null && !active.abort.isCompleted) {
      if (active.automatic && !ids.contains(active.track.id)) {
        _cancel(active);
      } else if (!active.automatic && cellularBlocked) {
        _cancel(active);
        _pending.addFirst(
          _Download(active.work, active.track, automatic: false),
        );
      }
    }
    for (final track in desired) {
      if (!contains(track.id) &&
          !downloading(track.id) &&
          !_skipped.contains(track.id)) {
        _pending.add(_Download(work!, track, automatic: true));
      }
    }
    _drain();
  }

  void _cancel(_Download job) {
    if (!job.abort.isCompleted) job.abort.complete();
    if (_pending.remove(job) && !job.done.isCompleted) job.done.complete();
  }

  Future<void> enqueue(Work work, Track track) async {
    await ready;
    if (!available || _closed) throw StateError(croonText("当前无法使用本地缓存"));
    if (contains(track.id)) return;
    if (cellularBlocked) throw StateError(croonText("蜂窝网络缓存已关闭"));
    error = null;
    _failed = null;
    _skipped.remove(track.id);
    if (_active?.track.id == track.id && !_active!.abort.isCompleted) {
      _active!.automatic = false;
      return;
    }
    final queued = _pending
        .where((job) => job.track.id == track.id)
        .firstOrNull;
    if (queued != null) _pending.remove(queued);
    final job = queued ?? _Download(work, track, automatic: false);
    job.automatic = false;
    _pending.addFirst(job);
    _drain();
  }

  void _drain() {
    if (!_closed &&
        !cellularBlocked &&
        _active == null &&
        _pending.isNotEmpty) {
      final job = _pending.removeFirst();
      _active = job;
      unawaited(_download(job));
    }
    _changed();
  }

  Future<http.StreamedResponse> _requestAudio(
    _Download job, {
    bool transcode = false,
  }) {
    final id = job.track.id;
    final uri = podcasts
        ? api.uri('/podcast-episodes/$id/audio')
        : transcode
        ? api.uri('/tracks/$id/transcode', {'format': 'mp3'})
        : api.audioUri(id);
    final request = http.AbortableRequest(
      'GET',
      uri,
      abortTrigger: job.abort.future,
    )..headers.addAll(api.authorization);
    return _client
        .send(request)
        .timeout(
          Duration(seconds: transcode ? 120 : 15),
          onTimeout: () {
            _cancel(job);
            throw TimeoutException(croonText("缓存请求超时"));
          },
        );
  }

  String? _mime(http.StreamedResponse response) =>
      response.headers['content-type']?.split(';').first.trim().toLowerCase();

  bool _playlistMime(String? mime) => const {
    'application/vnd.apple.mpegurl',
    'application/x-mpegurl',
    'audio/mpegurl',
    'audio/x-mpegurl',
    'application/dash+xml',
  }.contains(mime);

  bool _audioMime(String? mime) =>
      mime == null ||
      (mime.startsWith('audio/') && !_playlistMime(mime)) ||
      const {
        'application/ogg',
        'application/octet-stream',
        'application/x-download',
        'application/force-download',
        'binary/octet-stream',
      }.contains(mime);

  int? _completeRangeLength(http.StreamedResponse response) {
    final range = RegExp(
      r'^bytes 0-(\d+)/(\d+)$',
    ).firstMatch(response.headers['content-range']?.trim() ?? '');
    if (range == null) return null;
    final end = int.tryParse(range[1]!);
    final total = int.tryParse(range[2]!);
    return total != null && end == total - 1 ? total : null;
  }

  Future<void> _download(_Download job) async {
    final storage = _storage!;
    String? file;
    try {
      await api.prepareAudioSession();
      if (job.abort.isCompleted) return;
      var response = await _requestAudio(job);
      var mime = _mime(response);
      var rangeLength = response.statusCode == 206
          ? _completeRangeLength(response)
          : null;
      final transcode =
          !podcasts &&
          ((response.statusCode == 206 && rangeLength == null) ||
              (response.statusCode == 200 &&
                  (_playlistMime(mime) || mime?.startsWith('video/') == true)));
      if (transcode) {
        await response.stream.listen(null).cancel();
        if (job.abort.isCompleted) return;
        response = await _requestAudio(job, transcode: true);
        mime = _mime(response);
        rangeLength = response.statusCode == 206
            ? _completeRangeLength(response)
            : null;
      }
      if ((response.statusCode != 200 && rangeLength == null) ||
          !_audioMime(mime)) {
        _cancel(job);
        throw ApiException(
          response.statusCode,
          croonText(transcode ? "音轨转码缓存失败（{0}）" : "无法下载音轨（{0}）", [
            response.statusCode,
          ]),
        );
      }
      const extensions = {
        'audio/mpeg': 'mp3',
        'audio/mp4': 'm4a',
        'audio/aac': 'aac',
        'audio/flac': 'flac',
        'audio/x-flac': 'flac',
        'audio/ogg': 'ogg',
        'application/ogg': 'ogg',
        'audio/opus': 'opus',
        'audio/x-ape': 'ape',
        'audio/wav': 'wav',
        'audio/x-wav': 'wav',
        'audio/webm': 'webm',
        'audio/x-ms-wma': 'wma',
        'audio/aiff': 'aiff',
      };
      file = '${job.track.id}.${extensions[mime] ?? 'audio'}';
      job.total = rangeLength ?? response.contentLength;
      final bookBytes = _entries.values
          .where((entry) => entry.work.contentType == 'audiobook')
          .fold<int>(0, (sum, entry) => sum + entry.bytes);
      final allowance = autoLimitMiB * 1024 * 1024 - bookBytes;
      if (job.automatic && (allowance <= 0 || (job.total ?? 0) > allowance)) {
        _cancel(job);
        throw const _CacheLimit();
      }
      final updates = Stopwatch()..start();
      _changed();
      final count = await storage.download(
        file,
        response.stream.map((chunk) {
          job.received += chunk.length;
          if (job.automatic && job.received > allowance) {
            throw const _CacheLimit();
          }
          if (reportDownloadProgress && updates.elapsedMilliseconds >= 200) {
            updates.reset();
            _changed();
          }
          return chunk;
        }),
        job.total,
      );
      if (job.abort.isCompleted || _closed) return;
      _entries[job.track.id] = CachedTrack(job.work, job.track, file, count);
      await _persist();
    } catch (e) {
      _entries.remove(job.track.id);
      if ((!job.abort.isCompleted ||
              e is ApiException ||
              e is TimeoutException ||
              e is _CacheLimit) &&
          !_closed) {
        _failed = job;
        if (job.automatic) _skipped.add(job.track.id);
        error = croonText("《{0}》缓存失败：{1}", [job.label, e]);
      }
    } finally {
      if (file != null && !_entries.containsKey(job.track.id)) {
        try {
          await storage.remove(file);
        } catch (_) {}
      }
      _active = null;
      job.done.complete();
      _drain();
      unawaited(refreshSpace());
    }
  }

  Future<Uri?> uriFor(int trackId) async {
    await ready;
    if (_removingFiles.contains(trackId)) return null;
    final entry = _entries[trackId];
    return entry == null ? null : _storage?.locate(entry.file);
  }

  List<Track> tracksFor(int workId) {
    final tracks = _entries.values
        .where((entry) => entry.work.id == workId)
        .map((entry) => entry.track)
        .toList();
    return tracks..sort(
      (a, b) => a.ordinal != b.ordinal
          ? a.ordinal.compareTo(b.ordinal)
          : a.id.compareTo(b.id),
    );
  }

  void rememberPosition(int workId, Position position) {
    if (!available || _closed || !contains(position.trackId ?? -1)) return;
    _positions[workId] = position;
    unawaited(_persist().catchError((Object _) {}));
  }

  Future<void> trackCompleted(Work work, Track track) async {
    if (work.contentType == 'audiobook') await remove(track.id);
  }

  Future<void> remove(int trackId) async {
    for (final job in _pending.where((d) => d.track.id == trackId).toList()) {
      _cancel(job);
    }
    final active = _active;
    if (active != null && active.track.id == trackId) {
      _cancel(active);
      await active.done.future;
    }
    final entry = _entries[trackId];
    if (entry != null) {
      if (!_removingFiles.add(trackId)) return;
      try {
        await _storage?.remove(entry.file);
        _entries.remove(trackId);
        if (_positions[entry.work.id]?.trackId == trackId) {
          _positions.remove(entry.work.id);
        }
        await _persist();
        unawaited(refreshSpace());
      } finally {
        _removingFiles.remove(trackId);
      }
    }
    _changed();
  }

  /// 整本作品被服务端删掉时，把它缓存过的音轨一起清掉。
  Future<void> removeWork(int workId) async {
    final trackIds = entries
        .where((entry) => entry.work.id == workId)
        .map((entry) => entry.track.id)
        .toList();
    for (final id in trackIds) {
      await remove(id);
    }
  }

  @override
  void dispose() {
    _closed = true;
    unawaited(_network?.cancel());
    for (final job in _pending.toList()) {
      _cancel(job);
    }
    if (_active case final active?) _cancel(active);
    _client.close();
    super.dispose();
  }
}

class _CacheLimit implements Exception {
  const _CacheLimit();
  @override
  String toString() => croonText("已达到有声书自动缓存容量上限");
}
