import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'api.dart';
import 'audio_cache.dart';

class ClientState extends ChangeNotifier {
  ClientState(this.api) : cache = AudioCache(api) {
    cache.addListener(notifyListeners);
    _subscriptions.add(
      player.playerStateStream.listen((state) {
        if (state.processingState == ProcessingState.completed &&
            !_changingTrack) {
          _changingTrack = true;
          unawaited(
            _completeTrack()
                .catchError((Object e) {
                  error = '切换音轨失败：$e';
                  notifyListeners();
                })
                .whenComplete(() => _changingTrack = false),
          );
        }
        notifyListeners();
      }),
    );
    _subscriptions.add(player.positionStream.listen((_) => notifyListeners()));
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (player.playing) unawaited(saveProgress());
    });
  }
  final CroonApi api;
  final AudioCache cache;
  bool _localOnly = false;
  bool playbackEnded = false;
  String? lyrics;
  String musicCaption = '';
  int? musicCoverId;
  double bookSpeed = 1;
  int _lyricsRequest = 0;
  final AudioPlayer player = AudioPlayer(useProxyForRequestHeaders: false);
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  Timer? _timer, _sleepTimer;
  DateTime? sleepUntil;
  List<Work> works = [], favorites = [];
  List<Map<String, dynamic>> recent = [], sources = [], playlists = [];
  Map<String, dynamic>? stats;
  List<Song> songs = [];
  List<Map<String, dynamic>> artists = [];
  Work? currentWork;
  List<Track> tracks = [];
  int trackIndex = -1;
  Position position = Position();
  String? error;
  bool loading = false,
      syncingConflict = false,
      _changingTrack = false,
      _trackReady = false;
  int playbackMode = 0;
  Future<void> _saveQueue = Future.value();
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  Track? get currentTrack =>
      trackIndex < 0 || trackIndex >= tracks.length ? null : tracks[trackIndex];

  void clearError() {
    error = null;
    notifyListeners();
  }

  Future<void> refresh() async {
    loading = true;
    error = null;
    notifyListeners();
    try {
      final loaded = <Work>[];
      var offset = 0;
      while (true) {
        final page = await api.get(
          '/works',
          query: {'limit': '200', 'offset': '$offset'},
        );
        final rows = (page['works'] as List? ?? [])
            .map((e) => Work.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
        loaded.addAll(rows);
        offset += rows.length;
        if (rows.isEmpty ||
            offset >= ((page['total'] as num?)?.toInt() ?? offset)) {
          break;
        }
      }
      works = loaded;
      final results = await Future.wait([
        api.listAll('/recent', 'items', pageSize: 100),
        api.listAll('/favorites', 'works'),
        api.list('/library/sources', 'sources'),
        api.list('/playlists', 'playlists'),
        api.get('/stats'),
        api.listAll('/music/songs', 'songs'),
        api.listAll('/music/artists', 'artists'),
      ]);
      recent = results[0] as List<Map<String, dynamic>>;
      favorites = (results[1] as List<Map<String, dynamic>>)
          .map(Work.fromJson)
          .toList();
      sources = results[2] as List<Map<String, dynamic>>;
      playlists = results[3] as List<Map<String, dynamic>>;
      stats = results[4] as Map<String, dynamic>;
      songs = (results[5] as List<Map<String, dynamic>>)
          .map(Song.fromJson)
          .toList();
      artists = results[6] as List<Map<String, dynamic>>;
    } catch (e) {
      error = '加载失败：$e';
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  Future<List<Track>> loadTracks(Work work) async {
    try {
      final rows = await api.list('/works/${work.id}/tracks', 'tracks');
      return rows.map(Track.fromJson).toList();
    } catch (_) {
      await cache.ready;
      final local = cache.tracksFor(work.id);
      if (local.isNotEmpty) return local;
      rethrow;
    }
  }

  Future<void> openCached(CachedTrack entry) async {
    await cache.ready;
    final local = cache.tracksFor(entry.work.id);
    if (!local.any((track) => track.id == entry.track.id)) {
      throw StateError('本地缓存已移除');
    }
    unawaited(saveProgress());
    await player.stop();
    await _openTracks(
      entry.work,
      local,
      cache.localPosition(entry.work.id) ?? Position(),
      requestedTrack: entry.track.id,
      localOnly: true,
      resumeRequested: true,
    );
  }

  Future<void> openWork(Work work, {int? requestedTrack}) async {
    await saveProgress();
    await player.stop();
    List<Track> newTracks;
    Position pos;
    var localOnly = false;
    try {
      final values = await Future.wait([
        api.list('/works/${work.id}/tracks', 'tracks'),
        api.get('/works/${work.id}/position'),
      ]);
      newTracks = (values[0] as List<Map<String, dynamic>>)
          .map(Track.fromJson)
          .toList();
      pos = Position.fromJson(values[1] as Map<String, dynamic>);
    } catch (_) {
      await cache.ready;
      newTracks = cache.tracksFor(work.id);
      if (newTracks.isEmpty ||
          (requestedTrack != null &&
              !newTracks.any((track) => track.id == requestedTrack))) {
        rethrow;
      }
      pos = cache.localPosition(work.id) ?? Position();
      localOnly = true;
    }
    await _openTracks(
      work,
      newTracks,
      pos,
      requestedTrack: requestedTrack,
      localOnly: localOnly,
    );
  }

  Future<void> _openTracks(
    Work work,
    List<Track> newTracks,
    Position pos, {
    int? requestedTrack,
    required bool localOnly,
    bool resumeRequested = false,
  }) async {
    currentWork = work;
    tracks = newTracks;
    position = pos;
    syncingConflict = false;
    _localOnly = localOnly;
    _trackReady = false;
    playbackEnded = false;
    trackIndex = -1;
    cache.updatePlayback(work, tracks, -1);
    if (tracks.isEmpty) {
      notifyListeners();
      return;
    }
    var index = tracks.indexWhere(
      (t) => t.id == (requestedTrack ?? pos.trackId),
    );
    if (index < 0) index = 0;
    await startTrack(
      index,
      resume:
          (requestedTrack == null || resumeRequested) &&
              tracks[index].id == pos.trackId
          ? Duration(milliseconds: pos.offsetMs)
          : Duration.zero,
      saveOld: false,
    );
  }

  Future<void> startTrack(
    int index, {
    Duration resume = Duration.zero,
    bool saveOld = true,
  }) async {
    if (index < 0 || index >= tracks.length) return;
    if (saveOld) unawaited(saveProgress());
    _trackReady = false;
    await player.stop();
    trackIndex = index;
    playbackEnded = false;
    final track = tracks[index];
    final work = currentWork!;
    lyrics = null;
    musicCoverId = null;
    musicCaption = [
      work.author,
      work.title,
    ].where((value) => value.isNotEmpty).join(' · ');
    final lyricsRequest = ++_lyricsRequest;
    notifyListeners();
    try {
      final local = await cache.uriFor(track.id);
      if (local != null) {
        await player.setFilePath(local.toFilePath(), initialPosition: resume);
      } else {
        if (_localOnly) throw StateError('此音轨未缓存');
        final target = api.audioUri(track.id, includeToken: kIsWeb);
        await player.setUrl(
          target.toString(),
          headers: kIsWeb ? null : api.authorization,
          initialPosition: resume,
        );
      }
      final music = work.contentType == 'music';
      final rate = music ? 1.0 : bookSpeed;
      if (player.speed != rate) await player.setSpeed(rate);
      if (music && !_localOnly) {
        unawaited(_loadLyrics(work, track.id, lyricsRequest));
      }
      _trackReady = true;
      cache.updatePlayback(work, tracks, index);
      unawaited(
        player.play().catchError((Object e) {
          error = '播放失败：$e';
          notifyListeners();
        }),
      );
    } catch (e) {
      error = '无法播放：$e';
      notifyListeners();
      rethrow;
    }
  }

  Future<void> setBookSpeed(double value) async {
    await player.setSpeed(value);
    bookSpeed = value;
    notifyListeners();
  }

  Future<void> _loadLyrics(Work work, int trackId, int request) async {
    try {
      final data = await api.get('/tracks/$trackId/music-metadata');
      if (!_disposed && request == _lyricsRequest) {
        lyrics = data['lyrics'] as String?;
        final artist = data['artist'] as String? ?? '';
        final album = data['album_title'] as String? ?? '';
        musicCaption = [
          artist.isEmpty ? work.author : artist,
          album.isEmpty ? work.title : album,
        ].where((value) => value.isNotEmpty).join(' · ');
        musicCoverId = data['cover_path'] == null ? null : trackId;
        notifyListeners();
      }
    } catch (_) {
      // 旧版服务器或离线播放时，歌词页显示空状态。
    }
  }

  Future<void> togglePlayback() async {
    if (playbackEnded) {
      await startTrack(trackIndex, saveOld: false);
    } else if (player.playing) {
      await player.pause();
      await saveProgress();
    } else {
      await player.play();
    }
  }

  void cyclePlaybackMode() {
    playbackMode = (playbackMode + 1) % 3;
    notifyListeners();
  }

  Future<void> _completeTrack() async {
    final work = currentWork, completed = currentTrack;
    if (work == null || completed == null || !_trackReady) return;
    final music = work.contentType == 'music';
    final last = trackIndex == tracks.length - 1;
    final gap =
        !last &&
        _localOnly &&
        !music &&
        completed.ordinal > 0 &&
        tracks[trackIndex + 1].ordinal > completed.ordinal + 1;
    unawaited(
      saveProgress(
        finished: last && !_localOnly && (!music || playbackMode == 0),
      ),
    );
    try {
      if (music && playbackMode == 1) {
        await startTrack(trackIndex, saveOld: false);
      } else if (music && playbackMode == 2 && tracks.length > 1) {
        final next =
            (trackIndex + 1 + Random().nextInt(tracks.length - 1)) %
            tracks.length;
        await startTrack(next, saveOld: false);
      } else if (!last && !gap) {
        await startTrack(trackIndex + 1, saveOld: false);
      } else {
        _trackReady = false;
        await player.stop();
        playbackEnded = true;
        notifyListeners();
      }
    } finally {
      try {
        await cache.trackCompleted(work, completed);
      } catch (_) {
        error = '已听完，但无法清理本地缓存。可在缓存管理中手动删除。';
        notifyListeners();
      }
    }
  }

  Future<void> saveProgress({bool finished = false}) {
    final work = currentWork, track = currentTrack;
    if (work == null || track == null || !_trackReady) return _saveQueue;
    final offset = player.position.inMilliseconds;
    cache.rememberPosition(
      work.id,
      Position(
        trackId: track.id,
        offsetMs: offset,
        revision: position.revision,
        finished: finished,
      ),
    );
    if (_localOnly || syncingConflict) return _saveQueue;
    _saveQueue = _saveQueue.then((_) async {
      if (syncingConflict || currentWork?.id != work.id) return;
      try {
        final data = await api.request(
          'PUT',
          '/works/${work.id}/position',
          timeout: const Duration(seconds: 8),
          body: {
            'track_id': track.id,
            'offset_ms': offset,
            'revision': position.revision,
            'finished': finished,
          },
        );
        position = Position.fromJson(Map<String, dynamic>.from(data as Map));
      } on ApiException catch (e) {
        if (e.status == 409) {
          syncingConflict = true;
          error = '其他设备更新了播放进度，已暂停同步。请重新打开作品以加载最新进度。';
        } else {
          error = '播放进度保存失败：$e';
        }
      } catch (e) {
        error = '播放进度保存失败：$e';
      }
      notifyListeners();
    });
    return _saveQueue;
  }

  Future<void> toggleFavorite(Work work) async {
    final selected = favorites.any((item) => item.id == work.id);
    await api.request(selected ? 'DELETE' : 'PUT', '/favorites/${work.id}');
    if (selected) {
      favorites.removeWhere((item) => item.id == work.id);
    } else {
      favorites.add(work);
    }
    notifyListeners();
  }

  void setSleepTimer(Duration? duration) {
    _sleepTimer?.cancel();
    sleepUntil = duration == null ? null : DateTime.now().add(duration);
    if (duration != null) {
      _sleepTimer = Timer(duration, () async {
        await player.pause();
        await saveProgress();
        sleepUntil = null;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  Future<void> addBookmark() async {
    if (currentWork == null || currentTrack == null) return;
    await api.request(
      'POST',
      '/works/${currentWork!.id}/bookmarks',
      body: {
        'track_id': currentTrack!.id,
        'offset_ms': player.position.inMilliseconds,
        'note': '',
      },
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _sleepTimer?.cancel();
    for (final s in _subscriptions) {
      unawaited(s.cancel());
    }
    cache.removeListener(notifyListeners);
    cache.dispose();
    unawaited(player.dispose());
    api.close();
    super.dispose();
  }
}
