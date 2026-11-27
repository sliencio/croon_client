import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'api.dart';

class ClientState extends ChangeNotifier {
  ClientState(this.api) {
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

  Future<void> openWork(Work work, {int? requestedTrack}) async {
    if (currentWork != null) await saveProgress();
    await player.stop();
    final values = await Future.wait([
      api.list('/works/${work.id}/tracks', 'tracks'),
      api.get('/works/${work.id}/position'),
    ]);
    final newTracks = (values[0] as List<Map<String, dynamic>>)
        .map(Track.fromJson)
        .toList();
    final pos = Position.fromJson(values[1] as Map<String, dynamic>);
    currentWork = work;
    tracks = newTracks;
    position = pos;
    syncingConflict = false;
    trackIndex = -1;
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
      resume: requestedTrack == null && tracks[index].id == pos.trackId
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
    if (saveOld) await saveProgress();
    await player.stop();
    trackIndex = index;
    _trackReady = false;
    notifyListeners();
    try {
      final target = api.audioUri(tracks[index].id, includeToken: kIsWeb);
      await player.setUrl(
        target.toString(),
        headers: kIsWeb ? null : api.authorization,
        initialPosition: resume,
      );
      _trackReady = true;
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

  void cyclePlaybackMode() {
    playbackMode = (playbackMode + 1) % 3;
    notifyListeners();
  }

  Future<void> _completeTrack() async {
    final last = trackIndex == tracks.length - 1;
    await saveProgress(finished: last && playbackMode == 0);
    if (playbackMode == 1) {
      await startTrack(trackIndex, saveOld: false);
    } else if (playbackMode == 2 && tracks.length > 1) {
      final next =
          (trackIndex + 1 + Random().nextInt(tracks.length - 1)) %
          tracks.length;
      await startTrack(next, saveOld: false);
    } else if (!last) {
      await startTrack(trackIndex + 1, saveOld: false);
    } else if (playbackMode == 2 && tracks.isNotEmpty) {
      await startTrack(0, saveOld: false);
    }
  }

  Future<void> saveProgress({bool finished = false}) {
    final work = currentWork, track = currentTrack;
    if (work == null || track == null || syncingConflict || !_trackReady) {
      return _saveQueue;
    }
    final offset = player.position.inMilliseconds;
    _saveQueue = _saveQueue.then((_) async {
      if (syncingConflict || currentWork?.id != work.id) return;
      try {
        final data = await api.request(
          'PUT',
          '/works/${work.id}/position',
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
    unawaited(player.dispose());
    api.close();
    super.dispose();
  }
}
