import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'audio_cache.dart';
import 'chapter_playback.dart';
import 'book_settings.dart';
import 'library_sync.dart';
import 'listening_activity.dart';
import 'localization.dart';
import 'media_controls.dart';
import 'playback_clock.dart';
import 'podcast_playback.dart';
import 'server_connection.dart';

enum StrmPlaybackRoute { cached, direct, relay, transcode }

class ClientState extends ChangeNotifier {
  ClientState(
    this.api, {
    bool offline = false,
    this.stayOffline = false,
    this.alternateConnection,
    bool routeVerified = true,
    AudioPlayer? audioPlayer,
    AudioPlayer Function()? createPodcastPlayer,
    AudioCache? audioCache,
    AudioCache? podcastAudioCache,
  }) : player =
           audioPlayer ??
           AudioPlayer(
             handleInterruptions: !handlesMobileInterruptions,
             useProxyForRequestHeaders:
                 !kIsWeb && defaultTargetPlatform == TargetPlatform.windows,
           ),
       cache = audioCache ?? AudioCache(api),
       _createPodcastPlayer = createPodcastPlayer,
       _podcastCache = podcastAudioCache,
       _routeVerified = routeVerified,
       _openedOffline = offline {
    _connection = ServerConnection(
      probe: _probeServer,
      enabled: !stayOffline,
      initialStatus: offline ? ServerStatus.offline : ServerStatus.online,
      onStatusChanged: _connectionChanged,
      onReachable: () => unawaited(_resumeInterruptedTrack()),
    );
    _outbox = ActivityOutbox(api, () => !this.offline);
    unawaited(_loadPlayerDefaults());
    unawaited(_loadVolume());
    if (!offline) {
      unawaited(_outbox.sync());
      unawaited(_bookSettings.retry());
    }
    cache.addListener(notifyListeners);
    unawaited(
      cache.ready.then((_) {
        if (_disposed || cache.pendingReads.isEmpty) return;
        for (final item in cache.pendingReads.entries) {
          readMarksFor(item.value).add(item.key);
        }
        notifyListeners();
        _syncReads();
      }),
    );
    mediaHandler?.attach(this);
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      _subscriptions.add(player.speedStream.listen(_restoreWindowsBookSpeed));
    }
    _subscriptions.add(
      player.playerStateStream.listen((state) {
        final activity = _activity;
        final playing =
            _trackReady &&
            state.playing &&
            state.processingState == ProcessingState.ready;
        activity?.setPlaying(playing);
        if (!playing && activity != null) {
          unawaited(
            activity.checkpoint(_outbox, player.position.inMilliseconds),
          );
        }
        _watchBuffering(state);
        if (state.processingState == ProcessingState.completed &&
            player.processingState == ProcessingState.completed) {
          _finishCurrentTrack();
        }
        notifyListeners();
      }),
    );
    _subscriptions.add(
      player.errorStream.listen((error) {
        if (_openingTrack == null) _interrupted(error: error);
      }),
    );
    _clock = PlaybackClock(
      player,
      onPosition: _observePosition,
      idleInterval: _idlePositionInterval,
    );
    _scheduleCheckpoints();
  }

  late final PlaybackClock _clock;
  Stream<Duration> get positions => _clock.positions;
  bool _background = false;
  bool _refreshOnResume = false;
  bool _lyricsDeferred = false;

  void _observePosition(Duration position) {
    if (!_trackReady) return;
    if (_remoteTrack &&
        _resume == null &&
        player.processingState == ProcessingState.ready) {
      _lastTrackPosition = position;
    }
    if (!_wantsPlayback ||
        !player.playing ||
        player.processingState != ProcessingState.ready ||
        currentWork?.contentType != 'audiobook' ||
        chapterSkips.outro == 0) {
      return;
    }
    final duration =
        player.duration ??
        Duration(milliseconds: currentTrack?.durationMs ?? 0);
    if (chapterSkips.reachedOutro(position, duration)) _finishCurrentTrack();
  }

  Duration? _idlePositionInterval(Duration position) {
    if (!_trackReady) return null;
    // 流中断时播放器可能归零，保留最近的可恢复位置。
    final interval = _remoteTrack ? const Duration(seconds: 2) : null;
    if (chapterSkips.outro == 0 || currentWork?.contentType != 'audiobook') {
      return interval;
    }
    final duration =
        player.duration ??
        Duration(milliseconds: currentTrack?.durationMs ?? 0);
    final end = duration - Duration(seconds: chapterSkips.outro);
    if (end <= Duration(seconds: chapterSkips.intro) ||
        position >= end ||
        player.speed <= 0) {
      return interval;
    }
    final remaining = Duration(
      microseconds: ((end - position).inMicroseconds / player.speed).ceil(),
    );
    if (remaining < const Duration(milliseconds: 50)) {
      return const Duration(milliseconds: 50);
    }
    return interval == null || remaining < interval ? remaining : interval;
  }

  void setBackground(bool value) {
    if (_background == value || _disposed) return;
    _background = value;
    cache.reportDownloadProgress = !value;
    _podcastCache?.reportDownloadProgress = !value;
    _connection.setBackground(value);
    _clock.background = value;
    _podcastPlayback?.setBackground(value);
    _scheduleCheckpoints();
    if (value) {
      if (player.playing) unawaited(saveProgress());
      _podcastPlayback?.checkpoint();
    } else {
      unawaited(cache.refreshNetwork());
      unawaited(reconnect());
      unawaited(syncPendingProgress());
      if (_refreshOnResume && !offline) {
        _refreshOnResume = false;
        unawaited(refresh());
      }
      _flushMusicRefresh();
      final work = currentWork, track = currentTrack;
      if (_lyricsDeferred && !offline && work != null && track != null) {
        _lyricsDeferred = false;
        unawaited(_loadLyrics(work, track.id, ++_lyricsRequest));
      }
    }
  }

  void _scheduleCheckpoints() {
    _timer?.cancel();
    _timer = Timer.periodic(Duration(seconds: _background ? 30 : 15), (_) {
      if (player.playing && player.processingState == ProcessingState.ready) {
        unawaited(saveProgress());
      }
      final podcast = _podcastPlayback;
      if (podcast != null && podcast.player.playing) podcast.checkpoint();
      if (!offline) {
        if (cache.hasPendingPlayback) unawaited(syncPendingProgress());
        unawaited(_outbox.sync());
      }
    });
  }

  final CroonApi api;
  late final ActivityOutbox _outbox;
  ListeningActivity? _activity;

  Future<void> flushListeningActivity() async {
    await _activity?.checkpoint(_outbox, player.position.inMilliseconds);
    await _outbox.sync().timeout(const Duration(seconds: 3), onTimeout: () {});
  }

  final bool stayOffline;
  final Future<void> Function()? alternateConnection;
  late final ServerConnection _connection;
  bool _openedOffline, _routeVerified;
  Future<void>? _pendingProgressSync;

  bool get offline => _connection.status != ServerStatus.online;
  bool get sessionExpired => _connection.status == ServerStatus.expired;
  bool get showOfflineLibrary => sessionExpired || (_openedOffline && offline);
  bool get waitingForPlayback =>
      !sessionExpired &&
      _wantsPlayback &&
      (_resume != null || (_openingTrack != null && _recoveryAttempted));
  bool get switchingTrack => _openingTrack != null && !_trackReady;
  bool get loadingPlayback =>
      opening ||
      switchingTrack ||
      (player.playing && player.processingState == ProcessingState.buffering);
  bool get intendsToPlay => _wantsPlayback;
  Duration? _manualRetryOffset;
  Duration _lastTrackPosition = Duration.zero;
  String? playbackIssue;
  StrmPlaybackRoute? strmPlaybackRoute;

  Future<void> _probeServer() async {
    if (!_routeVerified && alternateConnection != null) {
      await alternateConnection!();
      _routeVerified = true;
      return;
    }
    try {
      final info = await api.request(
        'GET',
        '/me',
        timeout: const Duration(seconds: 4),
      );
      if (info is! Map || info['id'] is! num) {
        throw const FormatException('Invalid server response');
      }
      api.member = Map<String, dynamic>.from(info);
    } catch (error, stack) {
      final alternate = alternateConnection;
      if (alternate == null) rethrow;
      try {
        await alternate();
      } catch (_) {
        Error.throwWithStackTrace(error, stack);
      }
    }
  }

  Future<void> reconnect() async => _connection.checkNow();

  void _connectionChanged(ServerStatus status) {
    if (status == ServerStatus.online) {
      _openedOffline = false;
      unawaited(_bookSettings.retry());
      // 后台重连只恢复播放和同步进度，首页列表、统计和收藏等回到前台再拉取。
      _refreshOnResume = _background;
      if (!_background) unawaited(refresh());
      unawaited(syncPendingProgress());
      unawaited(_outbox.sync());
    }
    if (_resume case final pending? when status == ServerStatus.offline) {
      _resume = (
        trackId: pending.trackId,
        offset: pending.offset,
        failure: pending.failure,
        retry: true,
      );
    }
    if (status == ServerStatus.expired && _resume != null) {
      playbackIssue = croonText("登录已过期，请重新登录。");
    }
    notifyListeners();
  }

  final _readMarks = <int, Set<int>>{};
  Set<int> readMarksFor(int workId) =>
      _readMarks.putIfAbsent(workId, () => <int>{});

  Future<void>? _readSync;

  void _syncReads() {
    if (_disposed ||
        offline ||
        _readSync != null ||
        cache.pendingReads.isEmpty) {
      return;
    }
    _readSync = _sendReads().whenComplete(() => _readSync = null);
  }

  Future<void> _sendReads() async {
    for (final item in cache.pendingReads.entries.toList()) {
      if (_disposed || offline) return;
      final track = item.key, work = item.value;
      if (cache.pendingReads[track] != work) continue;
      try {
        await api.request(
          'PUT',
          '/works/$work/read-marks/$track',
          timeout: const Duration(seconds: 5),
        );
      } on ApiException catch (e) {
        if (e.status != 404 && e.status != 403) return;
      } catch (_) {
        return;
      }
      try {
        await cache.removeReads(work, trackId: track);
      } catch (_) {
        // 服务器已确认，缓存写入失败时下次重复提交同一标记仍然安全。
        return;
      }
    }
  }

  void _chapterFinished(Work work, Track track) {
    readMarksFor(work.id).add(track.id);
    unawaited(
      cache.queueRead(work.id, track.id).catchError((Object e) {
        if (_disposed) return;
        error = croonText("无法保存本地收听进度：{0}", [e]);
        notifyListeners();
      }),
    );
    _syncReads();
    notifyListeners();
  }

  Future<void> syncPendingProgress() {
    if (offline || _disposed) return Future.value();
    return _pendingProgressSync ??= _syncPendingProgress().whenComplete(() {
      _pendingProgressSync = null;
    });
  }

  Future<void> _syncPendingProgress() async {
    await cache.ready;
    _syncReads();
    while (!offline && !_disposed) {
      final pending = cache.pendingPositions;
      if (pending.isEmpty) return;
      for (final entry in pending.entries) {
        if (offline || _disposed) return;
        final sent = entry.value;
        try {
          final remote = await api.savePosition(
            entry.key,
            sent,
            timeout: const Duration(seconds: 5),
          );
          if (currentWork?.id == entry.key) position = remote;
          await cache.acknowledgePosition(entry.key, sent, remote);
          if (remote.finished) {
            if (!_disposed) notifyListeners();
            unawaited(loadSeriesSuggestions());
          }
        } on ApiException catch (e) {
          if (e.status != 409 || e.body?['current'] is! Map) return;
          final remote = Position.fromJson(
            Map<String, dynamic>.from(e.body!['current'] as Map),
          );
          if (currentWork?.id == entry.key) {
            position = remote;
            syncingConflict = true;
          }
          await cache.acknowledgePosition(
            entry.key,
            sent,
            remote,
            conflict: true,
          );
          error = croonText("其他设备已更新《{0}》的进度，已保留服务器进度。", [
            currentWork?.id == entry.key
                ? currentWork!.title
                : croonText("有声书"),
          ]);
          notifyListeners();
        } catch (_) {
          return;
        }
      }
    }
  }

  final AudioCache cache;
  AudioCache? _podcastCache;
  AudioCache get podcastCache =>
      _podcastCache ??= (AudioCache(api, podcasts: true)
        ..reportDownloadProgress = !_background);
  final AudioPlayer Function()? _createPodcastPlayer;
  PodcastPlayback? _podcastPlayback;
  PodcastPlayback? get currentPodcastPlayback => _podcastPlayback;
  PodcastPlayback get podcastPlayback => _podcastPlayback ??=
      PodcastPlayback(
          api: api,
          cache: podcastCache,
          isOffline: () => offline,
          pauseOtherAudio: () => pausePlayback(waitForProgress: false),
          audioPlayer: _createPodcastPlayer?.call(),
        )
        ..setBackground(_background)
        ..addListener(notifyListeners);
  bool _localOnly = false;
  bool playbackEnded = false;
  String? lyrics;
  String musicCaption = '';
  int? musicCoverId;

  /// 当前歌曲封面的内容指纹，锁屏和播放条用它拼缓存 URL。
  String musicCoverHash = '';
  double bookSpeed = 1;
  double maxBookSpeed = 3;
  late final _bookSettings = BookSettingsStore(api);
  static const _maxBookSpeedKey = 'croon.max_book_speed';

  /// 播放音量，跨端统一由播放条上的控件调整并记住。
  double volume = 1;
  double _lastVolume = 1;
  static const _volumeKey = 'croon.volume';
  int _lyricsRequest = 0;
  final AudioPlayer player;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  Timer? _timer, _sleepTimer, _bufferTimeout;
  bool _wantsPlayback = false, _remoteTrack = false;
  bool _recoveryAttempted = false;
  int _trackRequest = 0;
  int? _completedRequest;
  int? _openingTrack;
  ({int trackId, Duration offset, Object? failure, bool retry})? _resume;
  DateTime? sleepUntil;
  int? sleepChapters;
  int? _nextAfterSleep;
  ChapterSkips chapterSkips = const ChapterSkips();

  int rewindSeconds = 30, forwardSeconds = 30;
  int resumeAfterSeconds = 60, resumeRewindSeconds = 15;
  Stopwatch? _pauseClock;

  static const _resumeRewindKey = 'croon.resume_rewind';

  Future<void> _loadPlayerDefaults() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      playbackMode = (prefs.getInt(_playbackModeKey) ?? 0).clamp(0, 2);
      final savedMaximum = prefs.getDouble(_maxBookSpeedKey);
      if (savedMaximum != null && savedMaximum.isFinite) {
        maxBookSpeed = max(maxBookSpeed, savedMaximum.clamp(1.0, 16.0));
      }

      final resume = prefs.getStringList(_resumeRewindKey);
      if (resume != null && resume.length == 2) {
        resumeAfterSeconds = (int.tryParse(resume[0]) ?? 60).clamp(1, 3600);
        resumeRewindSeconds = (int.tryParse(resume[1]) ?? 15).clamp(0, 120);
      }
      if (!_disposed) notifyListeners();
    } catch (_) {}
  }

  Future<void> _loadVolume() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getDouble(_volumeKey);
      if (saved == null) return;
      volume = saved.clamp(0.0, 1.0).toDouble();
      if (volume > 0) _lastVolume = volume;
      await player.setVolume(volume);
      if (!_disposed) notifyListeners();
    } catch (_) {}
  }

  /// 拖滑杆时只改音量，松手再写盘，避免每一帧都读写偏好。
  void applyVolume(double value) {
    volume = value.clamp(0.0, 1.0).toDouble();
    if (volume > 0) _lastVolume = volume;
    unawaited(player.setVolume(volume));
    if (!_disposed) notifyListeners();
  }

  Future<void> setVolume(double value) async {
    applyVolume(value);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_volumeKey, volume);
    } catch (_) {}
  }

  Future<void> toggleMute() =>
      setVolume(volume > 0 ? 0 : (_lastVolume > 0 ? _lastVolume : 1));

  Future<void> setResumeRewind(int after, int rewind) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setStringList(_resumeRewindKey, ['$after', '$rewind'])) {
      throw StateError(croonText("无法保存播放设置"));
    }
    if (_disposed) return;
    resumeAfterSeconds = after;
    resumeRewindSeconds = rewind;
    notifyListeners();
  }

  Future<void> seekTo(Duration position) {
    _pauseClock = null;
    return player.seek(position);
  }

  Future<void> setChapterSkips(
    int workId,
    ChapterSkips skips, {
    int? rewind,
    int? forward,
  }) async {
    if (currentWork?.id == workId && currentWork?.contentType == 'audiobook') {
      chapterSkips = skips;
      _clock.refresh();
      rewindSeconds = rewind ?? rewindSeconds;
      forwardSeconds = forward ?? forwardSeconds;
      notifyListeners();
    }
    await _bookSettings.save(workId, {
      'intro': skips.intro,
      'outro': skips.outro,
      'rewind': ?rewind,
      'forward': ?forward,
    }, online: !offline);
  }

  List<Work> favorites = [], seriesSuggestions = [];
  int _seriesRequest = 0;

  Future<void> loadSeriesSuggestions() async {
    if (offline || _disposed) return;
    final request = ++_seriesRequest;
    try {
      final rows = await api.list('/collections/continue', 'works');
      if (_disposed || request != _seriesRequest) return;
      seriesSuggestions = rows.map(Work.fromJson).toList();
      notifyListeners();
    } catch (_) {
      // Older servers have no series recommendations.
    }
  }

  Future<List<EmbeddedChapter>> loadEmbeddedChapters(int trackId) async {
    if (offline) return const [];
    try {
      final rows = await api.list('/tracks/$trackId/chapters', 'chapters');
      return rows.map(EmbeddedChapter.fromJson).toList();
    } catch (_) {
      return const [];
    }
  }

  final recent = <String, RecentItem?>{};
  final recentLists = <String, List<RecentItem>>{};
  final trends = <String, Map<String, dynamic>>{};
  Map<int, Map<String, dynamic>> collections = {};
  List<Map<String, dynamic>> sources = [], playlists = [];
  final sectionErrors = <String, String>{};
  final _albums = <int, Future<Work>>{};
  List<Map<String, dynamic>> libraryRows = [];
  List<Song> librarySongs = [];
  bool libraryLoading = false, libraryHasMore = true;
  int libraryTotal = 0, _libraryOffset = 0, _libraryGeneration = 0;
  String? libraryError;
  bool libraryMatches(String type, String view, String query, int? source) =>
      _libraryFilter == (type: type, view: view, query: query, source: source);
  ({String type, String view, String query, int? source})? _libraryFilter;
  ({
    String query,
    int? source,
    DateTime loadedAt,
    List<Map<String, dynamic>> rows,
    List<Song> songs,
  })?
  _musicLibrarySnapshot;
  final _libraryTypeSnapshots =
      <
        String,
        ({List<Map<String, dynamic>> rows, List<Song> songs, int total})
      >{};
  int? _serverMusicRevision;
  bool _musicRevisionAvailable = true;
  bool _checkingMusicRevision = false;
  bool _musicRefreshRequested = false;
  int musicDetailsRevision = 0;

  final _loadedMarks = <int>{};
  int _recentGeneration = 0;

  ShelfProgress? shelfProgressFor(Work work) {
    if (work.contentType != 'audiobook') return work.shelfProgress;
    final count = _readMarks[work.id]?.length ?? 0;
    if (_loadedMarks.contains(work.id) ||
        count > (work.shelfProgress?.readCount ?? 0)) {
      return count == 0 ? null : ShelfProgress.marked(count);
    }
    return work.shelfProgress;
  }

  bool isBookRead(Work work) =>
      work.contentType == 'audiobook' &&
      shelfProgressFor(work)?.fraction(work.trackCount) == 1;

  void invalidateLibrary() {
    _libraryFilter = null;
    _musicLibrarySnapshot = null;
    _libraryTypeSnapshots.clear();
    _libraryGeneration++;
  }

  Future<void> checkMusicLibraryRevision({bool force = false}) async {
    final filter = _libraryFilter;
    if (offline || _disposed || filter?.type != 'music') return;
    if (_background || _checkingMusicRevision || libraryLoading) {
      _musicRefreshRequested |= force;
      return;
    }
    if (!_musicRevisionAvailable && !force) return;
    _checkingMusicRevision = true;
    try {
      int? revision;
      if (_musicRevisionAvailable) {
        try {
          final data = await api.get('/music/revision');
          if (!force && data['running'] == true) return;
          revision = (data['revision'] as num?)?.toInt();
        } on ApiException catch (error) {
          if (error.status != 404) rethrow;
          _musicRevisionAvailable = false;
          if (!force) return;
        }
      }
      if (_background) {
        _musicRefreshRequested |= force;
        return;
      }
      if (_disposed || _libraryFilter != filter || libraryLoading) return;
      if (!force && (revision == null || revision == _serverMusicRevision)) {
        return;
      }
      if (!force && _serverMusicRevision == null && revision == 0) {
        _serverMusicRevision = revision;
        return;
      }
      _musicLibrarySnapshot = null;
      _albums.clear();
      await browseLibrary(
        filter!.type,
        filter.view,
        filter.query,
        filter.source,
        reset: true,
        keepVisible: true,
      );
      if (_disposed || _libraryFilter != filter || libraryError != null) return;
      _serverMusicRevision = revision;
      musicDetailsRevision++;
      final track = currentTrack;
      final work = currentWork;
      if (track != null && work?.contentType == 'music' && !opening) {
        unawaited(_loadLyrics(work!, track.id, ++_lyricsRequest));
      }
      notifyListeners();
    } catch (_) {
      // A temporary network failure should not clear the visible music list.
    } finally {
      _checkingMusicRevision = false;
      _flushMusicRefresh();
    }
  }

  void _flushMusicRefresh() {
    if (_background ||
        !_musicRefreshRequested ||
        _checkingMusicRevision ||
        libraryLoading) {
      return;
    }
    _musicRefreshRequested = false;
    unawaited(checkMusicLibraryRevision(force: true));
  }

  Future<void> browseLibrary(
    String type,
    String view,
    String query,
    int? source, {
    bool reset = false,
    bool reuseMusicSongs = false,
    bool keepVisible = false,
    bool showCached = false,
  }) async {
    final filter = (type: type, view: view, query: query, source: source);
    final cacheKey = query.isEmpty && source == null
        ? type == 'audiobook'
              ? type
              : view == 'songs'
              ? 'music'
              : null
        : null;
    if (_libraryFilter != filter || reset) {
      final cached = showCached ? _libraryTypeSnapshots[cacheKey] : null;
      keepVisible = (keepVisible && _libraryFilter == filter) || cached != null;
      _libraryFilter = filter;
      _libraryGeneration++;
      _libraryOffset = 0;
      if (cached != null) {
        libraryRows = List.of(cached.rows);
        librarySongs = List.of(cached.songs);
      } else if (!keepVisible) {
        libraryRows = [];
        librarySongs = [];
      }
      libraryHasMore = true;
      libraryLoading = false;
      libraryError = null;
      libraryTotal = cached?.total ?? 0;
    }
    if (offline || libraryLoading || !libraryHasMore) return;
    final generation = _libraryGeneration;
    libraryLoading = true;
    libraryError = null;
    notifyListeners();
    final songs = type == 'music' && view == 'songs';
    final artists = type == 'music' && view == 'artists';
    try {
      if (songs) {
        var snapshot = _musicLibrarySnapshot;
        if (!reuseMusicSongs ||
            snapshot == null ||
            snapshot.query != query ||
            snapshot.source != source ||
            DateTime.now().difference(snapshot.loadedAt) >=
                const Duration(seconds: 15)) {
          final streamPages = !keepVisible && source == null;
          final streamedRows = <Map<String, dynamic>>[];
          final streamedSongs = <Song>[];
          final page = await api.listAll(
            '/music/songs',
            'songs',
            query: {if (query.isNotEmpty) 'q': query},
            isCurrent: () => generation == _libraryGeneration && !_disposed,
            onPage: streamPages
                ? (rows) {
                    streamedRows.addAll(rows);
                    streamedSongs.addAll(rows.map(Song.fromJson));
                    libraryRows = streamedRows;
                    librarySongs = streamedSongs;
                    libraryTotal = librarySongs.length;
                    notifyListeners();
                  }
                : null,
          );
          if (generation != _libraryGeneration || _disposed) return;
          final visible = streamPages
              ? streamedSongs
              : await _songsForSource(page.map(Song.fromJson), source);
          if (generation != _libraryGeneration || _disposed) return;
          snapshot = (
            query: query,
            source: source,
            loadedAt: DateTime.now(),
            rows: page,
            songs: visible,
          );
          _musicLibrarySnapshot = snapshot;
        }
        final visible = snapshot.songs;
        libraryRows = snapshot.rows;
        libraryHasMore = false;
        libraryTotal = visible.length;
        librarySongs = visible;
        return;
      }
      if (type == 'music' && view == 'playlists') {
        final lists = await api.list(
          '/playlists',
          'playlists',
          query: {'content_type': 'music'},
        );
        if (generation != _libraryGeneration || _disposed) return;
        playlists = [
          ...playlists.where((playlist) => playlist['content_type'] != 'music'),
          ...lists.where((playlist) => playlist['content_type'] == 'music'),
        ];
        libraryHasMore = false;
        return;
      }
      final collectionsRequest = type == 'audiobook' && _libraryOffset == 0
          ? api
                .list('/collections', 'collections')
                .then<List<Map<String, dynamic>>?>(
                  (rows) => rows,
                  onError: (Object _) => null,
                )
          : null;
      final rows = keepVisible ? <Map<String, dynamic>>[] : libraryRows;
      final seen = rows.map((row) => artists ? row['name'] : row['id']).toSet();
      do {
        final result = await api.get(
          artists ? '/music/artists' : '/works',
          query: {
            'limit': '50',
            'offset': '$_libraryOffset',
            if (query.isNotEmpty) 'q': query,
            if (!artists) 'content_type': type,
            if (type == 'audiobook') 'sort': 'recent',
            if (source != null) 'source_id': '$source',
          },
        );
        if (generation != _libraryGeneration || _disposed) return;
        if (_libraryOffset == 0 && collectionsRequest != null) {
          final collectionRows = await collectionsRequest;
          if (generation != _libraryGeneration || _disposed) return;
          if (collectionRows != null) {
            collections = {
              for (final row in collectionRows) row['id'] as int: row,
            };
          }
        }
        final page = (result[artists ? 'artists' : 'works'] as List? ?? [])
            .map((row) => Map<String, dynamic>.from(row as Map))
            .toList();
        var visible = page;
        if (!artists) {
          visible = page
              .where(
                (row) =>
                    (row['content_type'] ?? 'audiobook') == type &&
                    (source == null || row['source_id'] == source),
              )
              .toList();
        }
        final legacyShelf = type == 'audiobook' && result['sort'] != 'recent';
        if (legacyShelf) {
          bool isCurrent() => generation == _libraryGeneration && !_disposed;
          if (!isCurrent()) return;
          if ((result['total'] as num? ?? page.length) > page.length) {
            visible =
                (await api.listAll(
                      '/works',
                      'works',
                      query: {
                        'content_type': type,
                        if (query.isNotEmpty) 'q': query,
                        if (source != null) 'source_id': '$source',
                      },
                      isCurrent: isCurrent,
                    ))
                    .where(
                      (row) =>
                          (row['content_type'] ?? 'audiobook') == type &&
                          (source == null || row['source_id'] == source),
                    )
                    .toList();
          }
          try {
            final recent = await api.listAll(
              '/recent',
              'items',
              pageSize: 100,
              query: {'content_type': type},
              isCurrent: isCurrent,
            );
            final remaining = {for (final row in visible) row['id']: row};
            final ordered = <Map<String, dynamic>>[];
            for (final item in recent) {
              final work = item['work'];
              final pos = item['position'];
              if (work is! Map || pos is! Map) continue;
              final row = remaining.remove(work['id']);
              if (row != null) {
                ordered.add({
                  ...row,
                  'shelf_progress': {
                    ...pos,
                    'chapter_ordinal': item['chapter_ordinal'],
                  },
                });
              }
            }
            visible = [...ordered, ...remaining.values];
          } catch (_) {
            // 旧服务端的收听记录暂时不可用时仍展示书架。
          }
        }
        if (generation != _libraryGeneration || _disposed) return;
        _libraryOffset += page.length;
        libraryTotal = (result['total'] as num?)?.toInt() ?? _libraryOffset;
        libraryHasMore =
            !legacyShelf && page.isNotEmpty && _libraryOffset < libraryTotal;
        rows.addAll(
          visible.where((row) => seen.add(artists ? row['name'] : row['id'])),
        );
        if (!keepVisible) notifyListeners();
      } while (libraryHasMore &&
          !offline &&
          generation == _libraryGeneration &&
          !_disposed);
      if (keepVisible && generation == _libraryGeneration && !_disposed) {
        libraryRows = rows;
      }
    } catch (e) {
      if (generation == _libraryGeneration) {
        libraryError = croonText("媒体库加载失败：{0}", [e]);
      }
    } finally {
      if (generation == _libraryGeneration) {
        libraryLoading = false;
        if (cacheKey != null && !libraryHasMore && libraryError == null) {
          _libraryTypeSnapshots[cacheKey] = (
            rows: List.of(libraryRows),
            songs: List.of(librarySongs),
            total: libraryTotal,
          );
        }
        notifyListeners();
        _flushMusicRefresh();
      }
    }
  }

  Future<List<Song>> artistSongs(String name, int? source) async {
    final rows = await api.listAll(
      '/music/songs',
      'songs',
      query: {
        'artist': name,
        'primary_artist': name,
        if (source != null) 'source_id': '$source',
      },
    );
    return _songsForSource(
      rows
          .map(Song.fromJson)
          .where((song) => name.isNotEmpty || song.artist.trim().isEmpty),
      source,
    );
  }

  Future<List<Song>> albumSongs(Song song, int? source) async {
    final rows = await api.listAll(
      '/music/songs',
      'songs',
      query: song.albumKey.isEmpty
          ? {'album_id': '${song.workId}'}
          : {'album_key': song.albumKey},
    );
    return _songsForSource(
      rows
          .map(Song.fromJson)
          .where((item) => item.albumGroup == song.albumGroup),
      source,
    );
  }

  Future<List<Song>> _songsForSource(Iterable<Song> rows, int? source) async {
    final songs = rows.toList();
    if (source == null) return songs;
    final workIds = <int>{};
    final representatives = songs
        .where((song) => workIds.add(song.workId))
        .toList();
    final matchingWorks = <int>{};
    for (var offset = 0; offset < representatives.length; offset += 12) {
      final works = await Future.wait(
        representatives.skip(offset).take(12).map(resolveAlbum),
      );
      matchingWorks.addAll(
        works.where((work) => work.sourceId == source).map((work) => work.id),
      );
    }
    return [
      for (final song in songs)
        if (matchingWorks.contains(song.workId)) song,
    ];
  }

  Work? currentWork;
  List<Track> tracks = [];
  final _queueSongs = <int, Song>{};
  final _musicPositions = <int, Position>{};
  final _songOffsets = <int, int>{};
  int trackIndex = -1;
  Position position = Position();
  String? error;
  bool loading = false, syncingConflict = false, _trackReady = false;
  int playbackMode = 0;
  static const _playbackModeKey = 'croon.music_playback_mode';
  final _shuffleRandom = Random();
  final _shuffleRemaining = <int>[];
  final _shuffleHistory = <int>[];
  Future<void> _saveQueue = Future.value();
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  Track? get currentTrack =>
      trackIndex < 0 || trackIndex >= tracks.length ? null : tracks[trackIndex];

  int? get currentSongId =>
      currentWork?.contentType == 'music' &&
          _podcastPlayback?.episode == null &&
          !playbackEnded &&
          (_trackReady || switchingTrack)
      ? currentTrack?.id
      : null;

  int? get displayedSongId => opening
      ? (openingWork?.contentType == 'music' ? openingTrack?.id : null)
      : currentSongId;

  ({int? trackId, String? hash}) musicArtworkFor(Song song) {
    if (displayedSongId == song.id && displayedCoverId == song.id) {
      return (trackId: song.id, hash: displayedCoverHash);
    }
    return (
      trackId: song.trackCover ? song.id : null,
      hash: song.trackCover ? song.coverHash : null,
    );
  }

  void clearError() {
    error = null;
    notifyListeners();
  }

  void applyScrapedWork(Work saved) {
    final data = {...saved.toJson(), 'cover_hash': saved.coverHash};
    Work replace(Work work) => work.id == saved.id
        ? Work.fromJson(data, previousProgress: work.shelfProgress)
        : work;
    RecentItem replaceRecent(RecentItem item) =>
        item.work.id == saved.id ? item.withWork(replace(item.work)) : item;

    final type = saved.contentType;
    if (currentWork?.id == saved.id) currentWork = replace(currentWork!);
    if (openingRecent?.work.id == saved.id) {
      openingRecent = replaceRecent(openingRecent!);
    }
    final previousRecent = recent[type];
    if (previousRecent != null) recent[type] = replaceRecent(previousRecent);
    final selected = _recentSelections[type];
    if (selected != null) _recentSelections[type] = replaceRecent(selected);
    final history = recentLists[type];
    if (history != null) {
      recentLists[type] = history.map(replaceRecent).toList();
    }
    favorites = favorites.map(replace).toList();
    seriesSuggestions = seriesSuggestions.map(replace).toList();
    if (_libraryFilter?.type == type) {
      libraryRows = [
        for (final row in libraryRows)
          if (row['id'] == saved.id) {...row, ...data} else row,
      ];
    }
    notifyListeners();
    unawaited(LibrarySync.run(api, cache: cache));
  }

  Future<void> refresh() async {
    loading = true;
    error = null;
    notifyListeners();
    Future<void> load(String section, Future<void> Function() action) async {
      try {
        await action();
        sectionErrors.remove(section);
      } on ApiException catch (e) {
        if (e.status == 401) {
          _connection.expire();
        }
        sectionErrors[section] = '$e';
      } catch (e) {
        sectionErrors[section] = '$e';
      }
      notifyListeners();
    }

    await Future.wait([
      loadSeriesSuggestions(),
      load(croonText("最近收听"), _refreshHomeRecent),
      load(croonText("收听统计"), () async {
        await flushListeningActivity();
        await Future.wait([
          for (final type in ['audiobook', 'music'])
            _fetchStatistics(type).then<void>(
              (data) => trends[type] = data,
              onError: (Object e) {
                // Older servers have no statistics; the home chart stays empty.
                if (e is ApiException && e.status == 404) {
                  trends.remove(type);
                  return;
                }
                throw e;
              },
            ),
        ]);
      }),
      load(
        croonText("收藏"),
        () async => favorites = (await api.listAll(
          '/favorites',
          'works',
        )).map(Work.fromJson).toList(),
      ),
      load(
        croonText("媒体源"),
        () async => sources = await api.list('/library/sources', 'sources'),
      ),
      load(
        croonText("歌单与书单"),
        () async => playlists = await api.list('/playlists', 'playlists'),
      ),
    ]);
    if (sectionErrors.isNotEmpty) {
      error = croonText("以下内容加载失败：{0}", [
        sectionErrors.keys.join(croonLocale.languageCode == 'zh' ? '、' : ', '),
      ]);
    }
    loading = false;
    notifyListeners();
    // 顺带把服务端的删除/换封面同步下来，清掉失效的本地缓存。
    unawaited(LibrarySync.run(api, cache: cache));
  }

  Future<Map<String, dynamic>> _fetchStatistics(String type) => api.get(
    '/history/statistics',
    query: {
      'content_type': type,
      'utc_offset': '${DateTime.now().timeZoneOffset.inMinutes}',
      'days': '30',
    },
  );

  Future<({Map<String, dynamic> summary, List<RecentItem> books})>
  loadListeningStatistics(String type) async {
    await flushListeningActivity();
    final (summary, recent) = await (
      _fetchStatistics(type),
      type == 'audiobook'
          ? _recentBooksForStatistics()
          : Future.value(<RecentItem>[]),
    ).wait;
    return (summary: summary, books: recent);
  }

  Future<List<RecentItem>> _recentBooksForStatistics() async {
    try {
      final page = await loadRecent(
        'audiobook',
        limit: 5,
        activity: true,
        groupBooks: true,
      );
      if (page.items.isEmpty ||
          page.items.first.canLoadBookHistory ||
          api.serverId == null) {
        return page.items;
      }
      return (await loadRecent('audiobook', limit: 5)).items;
    } catch (_) {
      return [];
    }
  }

  Future<void> _refreshHomeRecent() async {
    final storageLoading = !cache.initialized;
    if (cache.hasPendingPlayback) await syncPendingProgress();
    await Future.wait([
      for (final type in ['audiobook', 'music']) _loadHomeRecent(type),
    ]);
    if (storageLoading && !offline) {
      // Loading storage can outlast the first render. Recheck recovered progress
      // once the local queue is available.
      unawaited(
        cache.ready
            .then((_) async {
              if (_disposed || offline || !cache.hasPendingPlayback) {
                return;
              }
              await syncPendingProgress();
              if (_disposed || offline) return;
              await _loadHomeRecent('audiobook');
              notifyListeners();
            })
            .catchError((Object _) {}),
      );
    }
  }

  Future<void> _loadHomeRecent(String type) async {
    final generation = _recentGeneration;
    final saved = await loadRecent(type, limit: 6);
    if (type == 'audiobook' && generation != _recentGeneration) return;
    final selected = _recentSelections[type];
    final remote = saved.items.firstOrNull;
    final remoteTime = remote?.position.touchedAt;
    final stillSelected =
        currentWork?.contentType == type &&
        currentTrack?.id == selected?.position.trackId &&
        !playbackEnded &&
        (_trackReady || switchingTrack);
    if (selected != null &&
        (stillSelected ||
            remoteTime == null ||
            !remoteTime.isAfter(selected.position.touchedAt!))) {
      recent[type] = selected;
      recentLists[type] = [
        selected,
        ...saved.items
            .where(
              (item) => type == 'music'
                  ? item.song?.id != selected.song?.id
                  : item.work.id != selected.work.id,
            )
            .take(5),
      ];
      return;
    }
    _recentSelections.remove(type);
    recent[type] = remote;
    if (type == 'audiobook' && api.serverId != null) {
      try {
        final activity = await loadRecent(
          type,
          limit: 6,
          activity: true,
          groupBooks: true,
        );
        if (generation != _recentGeneration ||
            _recentSelections.containsKey(type)) {
          return;
        }
        if (activity.items.isNotEmpty) {
          recentLists[type] = activity.items;
          return;
        }
      } catch (_) {
        // Fall through to the plain recent list.
      }
    }
    if ((type != 'audiobook' || generation == _recentGeneration) &&
        !_recentSelections.containsKey(type)) {
      recentLists[type] = saved.items;
    }
  }

  Future<({List<RecentItem> items, int total})> loadRecent(
    String type, {
    int offset = 0,
    int limit = 30,
    bool activity = false,
    bool groupBooks = false,
    int? workId,
  }) async {
    if (activity) await flushListeningActivity();
    final data = await api.get(
      activity && api.serverId != null ? '/history/activity' : '/recent',
      query: {
        'content_type': type,
        'limit': '$limit',
        'offset': '$offset',
        if (groupBooks) 'group_by': 'work',
        if (workId != null) 'work_id': '$workId',
      },
    );
    final items = (data['items'] as List? ?? [])
        .map(
          (row) => RecentItem.fromJson(
            Map<String, dynamic>.from(row as Map),
            canLoadBookHistory: data['grouped'] == true,
          ),
        )
        .toList();
    return (
      items: items,
      total: (data['total'] as num?)?.toInt() ?? offset + items.length,
    );
  }

  Future<({List<Track> items, int total, bool remote})> loadTrackPage(
    Work work,
    int offset,
  ) async {
    try {
      if (offline) throw StateError('Server unavailable');
      final payload = await api.get(
        '/works/${work.id}/tracks',
        query: {
          'limit': work.contentType == 'audiobook' ? '200' : '60',
          'offset': '$offset',
        },
      );
      final rows = (payload['tracks'] as List? ?? [])
          .map((row) => Track.fromJson(Map<String, dynamic>.from(row as Map)))
          .toList();
      return (
        items: rows,
        total: max((payload['total'] as num?)?.toInt() ?? 0, work.trackCount),
        remote: true,
      );
    } catch (_) {
      await cache.ready;
      final rows = cache.tracksFor(work.id);
      if (rows.isNotEmpty && offset == 0) {
        return (items: rows, total: rows.length, remote: false);
      }
      rethrow;
    }
  }

  Future<List<Track>> loadTracks(Work work) async => (await api.list(
    '/works/${work.id}/tracks',
    'tracks',
  )).map(Track.fromJson).toList();

  Future<Track?> findChapter(Work work, int number) async {
    if (!offline) {
      final rows = await api.list(
        '/works/${work.id}/tracks',
        'tracks',
        // Older servers ignore chapter and return this position instead.
        query: {'chapter': '$number', 'limit': '1', 'offset': '${number - 1}'},
      );
      if (rows.isEmpty) return null;
      final track = Track.fromJson(rows.first);
      return track.ordinal == number || track.ordinal <= 0 ? track : null;
    }
    await cache.ready;
    return cache
        .tracksFor(work.id)
        .where((track) => track.ordinal == number)
        .firstOrNull;
  }

  Future<Set<int>> loadReadMarks(Work work) async {
    final marks = readMarksFor(work.id);
    final before = marks.toSet();
    before.removeAll(cache.pendingReads.keys);
    final data = await api.get('/works/${work.id}/read-marks');
    // 保留请求期间新增的标记，整本手动修改后丢弃旧响应。
    if (identical(marks, _readMarks[work.id])) {
      _loadedMarks.add(work.id);
      marks
        ..removeAll(before)
        ..addAll((data['track_ids'] as List? ?? const []).whereType<int>())
        ..addAll(
          cache.pendingReads.keys.where(
            (id) => cache.pendingReads[id] == work.id,
          ),
        );
    }
    return readMarksFor(work.id);
  }

  Future<void> setChapterRead(int workId, int trackId, bool read) async {
    if (!read) await _readSync;
    await api.request(
      read ? 'PUT' : 'DELETE',
      '/works/$workId/read-marks/$trackId',
    );
    final marks = readMarksFor(workId);
    if (read) {
      marks.add(trackId);
    } else {
      marks.remove(trackId);
      await cache.removeReads(workId, trackId: trackId);
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> markWholeBook(int workId, bool read) async {
    if (!read) {
      if (openingWork?.id == workId) {
        _endOpening(_openTicket);
        ++_openTicket;
      }
      if (currentWork?.id == workId) await stopPlayback();
      if (cache.initialized) await _pendingProgressSync;
      await _saveQueue;
    }
    await _readSync;
    final data = await api.request(
      read ? 'PUT' : 'DELETE',
      '/works/$workId/read-marks',
    );
    _readMarks[workId] = (data['track_ids'] as List).cast<int>().toSet();
    _loadedMarks.add(workId);
    if (read) {
      await cache.removeReads(workId);
    } else {
      ++_recentGeneration;
      const type = 'audiobook';
      if (_recentSelections[type]?.work.id == workId) {
        _recentSelections.remove(type);
      }
      final remaining = (recentLists[type] ?? <RecentItem>[])
          .where((item) => item.work.id != workId)
          .toList();
      recentLists[type] = remaining;
      if (recent[type]?.work.id == workId) recent[type] = remaining.firstOrNull;
      if (currentWork?.id == workId) {
        currentWork = null;
        tracks = [];
        trackIndex = -1;
        position = Position();
        syncingConflict = false;
        setSleepTimer(null);
      }
      await cache.resetBookProgress(workId, data['revision'] as int? ?? 0);
    }
    invalidateLibrary();
    if (!_disposed) notifyListeners();
  }

  Future<Set<int>> _resumeReadMarks(Work work) async {
    try {
      return await loadReadMarks(work);
    } catch (_) {
      return readMarksFor(work.id);
    }
  }

  Future<void> openCached(CachedTrack entry) async {
    final ticket = _beginOpening(entry.work, track: entry.track);
    try {
      await cache.ready;
      if (ticket != _openTicket || _disposed) return;
      final local = cache.tracksFor(entry.work.id);
      if (!local.any((track) => track.id == entry.track.id)) {
        throw StateError(croonText("本地缓存已移除"));
      }
      await stopPlayback();
      if (ticket != _openTicket) return;
      _queueSongs.clear();
      await _openTracks(
        entry.work,
        local,
        cache.localPosition(entry.work.id) ??
            Position(revision: cache.revisionFor(entry.work.id)),
        requestedTrack: entry.track.id,
        localOnly: true,
        resumeRequested: true,
      );
    } finally {
      _endOpening(ticket);
    }
  }

  final _cacheRemovals = <int>{};

  bool usesCurrentCache(int trackId) =>
      currentTrack?.id == trackId && !playbackEnded && !_remoteTrack;

  Future<void> removeCachedTrack(int trackId) async {
    if (!cache.contains(trackId) || !_cacheRemovals.add(trackId)) return;
    try {
      if (!usesCurrentCache(trackId)) {
        await cache.remove(trackId);
        return;
      }
      final offset = _resume?.offset ?? _manualRetryOffset ?? player.position;
      final wasPlaying = _wantsPlayback || player.playing;
      final index = trackIndex;
      final request = _trackRequest + 1;
      if (offline) {
        await stopPlayback();
        if (_disposed || _trackRequest != request) return;
        await cache.remove(trackId);
        if (!_disposed && _trackRequest == request) {
          _localOnly = false;
          _manualRetryOffset = offset;
          notifyListeners();
        }
        return;
      }

      try {
        await _startTrack(
          index,
          resume: offset,
          saveOld: false,
          recovering: true,
          remoteOnly: true,
          playWhenReady: wasPlaying,
        );
      } catch (error) {
        if (!_disposed && _trackRequest == request) {
          await _startTrack(
            index,
            resume: offset,
            saveOld: false,
            recovering: true,
            playWhenReady: wasPlaying,
          );
        }
        throw StateError(croonText("在线音源加载失败，已保留缓存：{0}", [error]));
      }
      if (_disposed || _trackRequest != request) return;
      _localOnly = false;
      await cache.remove(trackId);
    } finally {
      _cacheRemovals.remove(trackId);
    }
  }

  /// True from the moment a work or song is requested until its player state
  /// is ready to show, so the player page can open before audio finishes loading.
  RecentItem? openingRecent;
  Track? openingTrack;
  Work? get openingWork => openingRecent?.work;
  String? get openingTrackTitle => openingTrack?.title;
  final _recentSelections = <String, RecentItem>{};

  RecentItem? homeRecent(String type) =>
      openingRecent?.work.contentType == type ? openingRecent : recent[type];

  final _musicMetadata = <int, Map<String, dynamic>>{};
  final _pendingMusicMetadata = <int, Future<Map<String, dynamic>?>>{};
  String? get displayedLyrics => opening
      ? (_musicMetadata[openingTrack?.id]?['lyrics'] as String?)
      : lyrics;
  int? get displayedCoverId {
    if (!opening) return musicCoverId;
    final track = openingTrack;
    return track != null &&
            (track.cover || _musicMetadata[track.id]?['cover_path'] != null)
        ? track.id
        : null;
  }

  String get displayedCoverHash => opening
      ? (_musicMetadata[openingTrack?.id]?['cover_hash'] as String?) ??
            openingTrack?.coverHash ??
            ''
      : musicCoverHash;
  bool get opening => openingWork != null;
  int _openTicket = 0;

  int _beginOpening(Work work, {Track? track, Song? song}) {
    final ticket = ++_openTicket;
    openingRecent = RecentItem(
      work: work,
      song: song,
      position: Position(trackId: track?.id),
      chapterOrdinal: track?.ordinal,
    );
    openingTrack = track;
    if (song != null && !offline && !_background) {
      unawaited(
        _getMusicMetadata(song.id).then((_) {
          if (ticket == _openTicket && opening) notifyListeners();
        }),
      );
    }
    notifyListeners();
    return ticket;
  }

  void _endOpening(int ticket, {bool notify = true}) {
    if (ticket != _openTicket || !opening) return;
    openingRecent = null;
    openingTrack = null;
    if (notify) notifyListeners();
  }

  Future<void> openWork(
    Work work, {
    int? requestedTrack,
    Duration? requestedOffset,
    List<Track>? knownTracks,
  }) async {
    final ticket = _beginOpening(
      work,
      track: knownTracks
          ?.where((track) => track.id == requestedTrack)
          .firstOrNull,
    );
    try {
      await stopPlayback();
      if (ticket != _openTicket) return;
      await cache.ready;
      // Only wait for the upload when the server's copy would otherwise be stale.
      if (!offline && cache.pendingPositions.containsKey(work.id)) {
        await syncPendingProgress();
      }
      if (ticket != _openTicket) return;
      _queueSongs.clear();
      List<Track> newTracks = const [];
      var pos = Position();
      Set<int> readMarks = {};
      Object? failure;
      StackTrace? failureStack;
      if (!offline) {
        try {
          final values = await Future.wait([
            knownTracks == null ? loadTracks(work) : Future.value(knownTracks),
            api.get('/works/${work.id}/position'),
            if (work.contentType == 'audiobook') _resumeReadMarks(work),
          ]);
          newTracks = values[0] as List<Track>;
          pos = Position.fromJson(values[1] as Map<String, dynamic>);
          if (values.length > 2) readMarks = values[2] as Set<int>;
          await cache.ready;
          cache.rememberRevision(work.id, pos.revision);
          final pending = cache.pendingPositions[work.id];
          if (pending != null && pending.revision == pos.revision) {
            pos = pending;
          }
        } catch (e, stack) {
          failure = e;
          failureStack = stack;
        }
      }
      if (ticket != _openTicket) return;
      final localOnly = offline || failure != null;
      if (localOnly) {
        newTracks = cache.tracksFor(work.id);
        if (newTracks.isEmpty ||
            (requestedTrack != null &&
                !newTracks.any((track) => track.id == requestedTrack))) {
          if (failure != null) {
            Error.throwWithStackTrace(failure, failureStack!);
          }
          throw StateError(croonText("此音轨未缓存"));
        }
        pos =
            cache.localPosition(work.id) ??
            Position(revision: cache.revisionFor(work.id));
      }
      await _openTracks(
        work,
        newTracks,
        pos,
        requestedTrack: requestedTrack,
        requestedOffset: requestedOffset,
        localOnly: localOnly,
        resumeRequested: !pos.finished,
        readMarks: localOnly ? readMarksFor(work.id) : readMarks,
      );
    } finally {
      _endOpening(ticket);
    }
  }

  Future<Work> resolveAlbum(Song song) async {
    try {
      return await _albums.putIfAbsent(song.workId, () async {
        final data = await api.get('/works/${song.workId}');
        final work = data['work'];
        return Work.fromJson(work is Map<String, dynamic> ? work : data);
      });
    } catch (_) {
      _albums.remove(song.workId);
      rethrow;
    }
  }

  Future<void> openSongs(
    List<Song> songs,
    int index, {
    Duration? offset,
  }) async {
    final selected = songs[index];
    final work = selected.albumWork;
    final ticket = _beginOpening(work, track: selected.track, song: selected);
    try {
      await stopPlayback(waitForProgress: currentWork?.contentType != 'music');
      if (ticket != _openTicket) return;
      final resume = offset ?? await _rememberedSongOffset(selected.track);
      if (ticket != _openTicket || _disposed) return;
      _queueSongs
        ..clear()
        ..addEntries(songs.map((song) => MapEntry(song.id, song)));
      await _openTracks(
        work,
        songs.map((song) => song.track).toList(),
        Position(),
        requestedTrack: selected.id,
        requestedOffset: resume,
        localOnly: false,
      );
    } finally {
      _endOpening(ticket);
    }
  }

  String get _musicQueueKey =>
      'croon.music_queue.${sha256.convert(utf8.encode(api.cacheIdentity))}';

  Future<void> resumeSongs(Song song) async {
    List<Song> songs = [];
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_musicQueueKey);
      if (raw != null) {
        final saved = jsonDecode(raw) as Map;
        if (saved['track_id'] == song.id) {
          songs = (saved['songs'] as List)
              .map(
                (entry) =>
                    Song.fromJson(Map<String, dynamic>.from(entry as Map)),
              )
              .toList();
        }
      }
    } catch (_) {
      // A missing or invalid local queue still permits single-song playback.
    }
    if (_disposed) return;
    final index = songs.indexWhere((entry) => entry.id == song.id);
    if (index < 0) {
      await openSongs([song], 0);
    } else {
      songs[index] = song;
      await openSongs(songs, index);
    }
  }

  void _saveMusicQueue() {
    final trackId = currentTrack?.id;
    if (!_queueSongs.containsKey(trackId)) return;
    final key = _musicQueueKey;
    final snapshot = jsonEncode({
      'track_id': trackId,
      'songs': [
        for (final track in tracks)
          if (_queueSongs[track.id] case final song?) song.toJson(),
      ],
    });
    unawaited(
      SharedPreferences.getInstance()
          .then((prefs) async {
            await prefs.setString(key, snapshot);
          })
          .catchError((Object _) {}),
    );
  }

  String queueSearchText(Track track) {
    final song = _queueSongs[track.id];
    return [
      track.title,
      song?.displayTitle,
      song?.artist,
      song?.album,
    ].whereType<String>().join(' ');
  }

  void _updateRecentSelection(Work work, Track track, Duration offset) {
    final type = work.contentType;
    final song = _queueSongs[track.id];
    final item = RecentItem(
      work: work,
      song: song,
      position: Position(
        trackId: track.id,
        offsetMs: offset.inMilliseconds,
        touchedAt: DateTime.now(),
      ),
      chapterOrdinal: track.ordinal,
      trackDurationMs: track.durationMs,
    );
    _recentSelections[type] = item;
    recent[type] = item;
    recentLists[type] = [
      item,
      ...(recentLists[type] ?? [])
          .where(
            (entry) => song == null
                ? entry.work.id != work.id
                : entry.song?.id != song.id,
          )
          .take(5),
    ];
  }

  Future<Duration> _rememberedSongOffset(Track track) async {
    var saved = _songOffsets[track.id];
    if (saved == null && !offline) {
      try {
        final data = await api.list(
          '/recent',
          'items',
          query: {
            'content_type': 'music',
            'track_id': '${track.id}',
            'limit': '100',
          },
        );
        for (final row in data) {
          final position = row['position'];
          if (position is Map && position['track_id'] == track.id) {
            saved = (position['offset_ms'] as num?)?.toInt();
            break;
          }
        }
      } catch (_) {
        // 读取历史失败时仍允许开始播放。
      }
    }
    if (saved == null ||
        saved <= 0 ||
        (track.durationMs > 0 && saved >= track.durationMs)) {
      return Duration.zero;
    }
    return Duration(milliseconds: saved);
  }

  Future<void> selectTrack(int index) async {
    if (index < 0 || index >= tracks.length) return;
    final chosen = tracks[index];
    final request = _trackRequest;
    final offset = currentWork?.contentType == 'music'
        ? await _rememberedSongOffset(chosen)
        : position.trackId == chosen.id && !position.finished
        ? Duration(milliseconds: position.offsetMs)
        : Duration.zero;
    if (!_disposed && request == _trackRequest) {
      if (_shuffling && index != trackIndex) _recordShuffleChoice(index);
      await startTrack(index, resume: offset);
    }
  }

  void playNext(Song song) {
    if (currentWork?.contentType != 'music' || currentTrack == null) return;
    final existing = tracks.indexWhere((track) => track.id == song.id);
    if (existing == trackIndex) return;
    if (existing >= 0) {
      tracks.removeAt(existing);
      if (existing < trackIndex) trackIndex--;
    }
    _queueSongs[song.id] = song;
    tracks.insert(trackIndex + 1, song.track);
    _resetShuffle();
    _saveMusicQueue();
    notifyListeners();
  }

  Future<void> _openTracks(
    Work work,
    List<Track> newTracks,
    Position pos, {
    int? requestedTrack,
    required bool localOnly,
    bool resumeRequested = false,
    Duration? requestedOffset,
    Set<int> readMarks = const {},
  }) async {
    final request = _trackRequest;
    final settings = work.contentType == 'audiobook'
        ? await _bookSettings.load(work.id, online: !offline)
        : const <String, num>{};
    if (_disposed || request != _trackRequest) return;
    if (currentWork?.id != work.id || work.contentType != 'audiobook') {
      sleepChapters = null;
    }
    chapterSkips = ChapterSkips(
      intro: settings['intro']?.toInt() ?? 0,
      outro: settings['outro']?.toInt() ?? 0,
    );
    bookSpeed = settings['speed']?.toDouble() ?? 1;
    maxBookSpeed = max(maxBookSpeed, bookSpeed);
    rewindSeconds = settings['rewind']?.toInt() ?? 30;
    forwardSeconds = settings['forward']?.toInt() ?? 30;
    currentWork = work;
    tracks = newTracks;
    _resetShuffle();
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
    final atEnd =
        index >= 0 &&
        tracks[index].durationMs > 0 &&
        pos.offsetMs >= tracks[index].durationMs;
    if (requestedTrack == null && work.contentType == 'audiobook') {
      if (pos.finished) index = -1;
      final start = atEnd && index >= 0 ? index + 1 : max(0, index);
      final after = tracks.indexWhere(
        (track) => !readMarks.contains(track.id),
        start,
      );
      index = after >= 0
          ? after
          : tracks.indexWhere((track) => !readMarks.contains(track.id));
    }
    if (index < 0) index = 0;
    await startTrack(
      index,
      resume:
          requestedOffset ??
          ((requestedTrack == null || resumeRequested) &&
                  !pos.finished &&
                  (requestedTrack != null || !atEnd) &&
                  tracks[index].id == pos.trackId
              ? Duration(milliseconds: pos.offsetMs)
              : Duration.zero),
      saveOld: false,
    );
  }

  Future<void> startTrack(
    int index, {
    Duration resume = Duration.zero,
    bool saveOld = true,
  }) => _startTrack(index, resume: resume, saveOld: saveOld);

  Future<void> _startTrack(
    int index, {
    required Duration resume,
    required bool saveOld,
    bool recovering = false,
    bool remoteOnly = false,
    bool playWhenReady = true,
    bool seamless = false,
  }) async {
    if (_disposed || index < 0 || index >= tracks.length) return;
    _pauseClock = null;
    final request = ++_trackRequest;
    if (_podcastPlayback?.episode != null) {
      await _podcastPlayback!.close();
      if (_disposed || request != _trackRequest) return;
    }
    _nextAfterSleep = null;
    _activity?.setPlaying(false);
    if (saveOld) unawaited(saveProgress());
    _openingTrack = request;
    _wantsPlayback = playWhenReady;
    _recoveryAttempted = recovering;
    _manualRetryOffset = null;
    playbackIssue = null;
    _lastTrackPosition = resume;
    _remoteTrack = false;
    _resume = null;
    _bufferTimeout?.cancel();
    _trackReady = false;
    try {
      if (!seamless) await player.pause();
    } catch (_) {
      if (_openingTrack == request) _openingTrack = null;
      rethrow;
    }
    if (_disposed || request != _trackRequest) return;
    trackIndex = index;
    playbackEnded = false;
    strmPlaybackRoute = null;
    final track = tracks[index];
    final work = _queueSongs[track.id]?.albumWork ?? currentWork!;
    if (currentWork?.id != work.id) {
      position = Position();
      syncingConflict = false;
    }
    currentWork = work;
    lyrics = null;
    musicCoverId = track.cover ? track.id : null;
    musicCoverHash = track.cover ? track.coverHash : '';
    musicCaption = [
      work.author,
      work.title,
    ].where((value) => value.isNotEmpty).join(' · ');
    _lyricsDeferred = false;
    final lyricsRequest = ++_lyricsRequest;
    final music = work.contentType == 'music';
    _updateRecentSelection(work, track, resume);
    if (music) {
      final cached = _musicMetadata[track.id];
      if (cached != null) _applyMusicMetadata(work, track.id, cached);
      // 已知封面时，锁屏不需要再下载整首歌词。保留无封面曲目的元数据查询。
      _lyricsDeferred = _background && (track.cover || cached != null);
      if (!offline && !_lyricsDeferred) {
        unawaited(_loadLyrics(work, track.id, lyricsRequest));
      }
    }
    _endOpening(_openTicket, notify: false);
    notifyListeners();
    try {
      final local = remoteOnly ? null : await cache.uriFor(track.id);
      if (_disposed || request != _trackRequest) return;
      if (local != null) {
        await player.setFilePath(local.toFilePath(), initialPosition: resume);
        if (track.strm && request == _trackRequest) {
          strmPlaybackRoute = StrmPlaybackRoute.cached;
        }
      } else {
        if (_localOnly && !remoteOnly) {
          throw StateError(croonText("此音轨未缓存"));
        }
        _remoteTrack = true;
        await api.prepareAudioSession();
        if (_disposed || request != _trackRequest) return;
        await _loadRemoteTrack(track, resume, request);
      }
      if (_disposed || request != _trackRequest) return;
      if (!music && !recovering) {
        final duration =
            player.duration ?? Duration(milliseconds: track.durationMs);
        final start = chapterSkips.startAt(resume, duration);
        if (start != resume) {
          await player.seek(start);
          if (_disposed || request != _trackRequest) return;
          _lastTrackPosition = start;
        }
      }
      final rate = music ? 1.0 : bookSpeed;
      // 桌面后端加载新媒体会重置实际倍速，Dart 侧的 speed 仍可能是旧值。
      await player.setSpeed(rate);
      if (_disposed || request != _trackRequest) return;
      if (!recovering || _activity?.trackId != track.id) {
        _activity = ListeningActivity(work.id, track.id);
      }
      _trackReady = true;
      _openingTrack = null;
      _clock.refresh();
      cache.updatePlayback(work, tracks, index);
      if (_queueSongs.containsKey(track.id)) {
        _saveMusicQueue();
        if (!recovering) unawaited(_savePosition(finished: false));
      }
      if (_wantsPlayback && !player.playing) {
        unawaited(
          player.play().catchError((Object e) {
            if (request == _trackRequest) _interrupted(error: e);
          }),
        );
      }
      notifyListeners();
    } catch (e) {
      if (_disposed || request != _trackRequest) return;
      if (remoteOnly) rethrow;
      if (_remoteTrack && _wantsPlayback) {
        _interrupted(error: e, offset: resume);
        return;
      }
      error = croonText("无法播放：{0}", [e]);
      notifyListeners();
      rethrow;
    } finally {
      if (_openingTrack == request) {
        _openingTrack = null;
        notifyListeners();
      }
    }
  }

  Future<void> _loadRemoteTrack(
    Track track,
    Duration resume,
    int request,
  ) async {
    final headers = kIsWeb ? null : api.authorization;
    if (track.strm && !kIsWeb) {
      try {
        final data = await api.request(
          'GET',
          '/tracks/${track.id}/strm-target',
          timeout: const Duration(seconds: 5),
        );
        if (_disposed || request != _trackRequest) return;
        final url = data is Map && data['url'] is String
            ? Uri.tryParse(data['url'] as String)
            : null;
        if (url != null &&
            (url.scheme == 'https' || url.scheme == 'http') &&
            url.host.isNotEmpty &&
            url.userInfo.isEmpty) {
          await player
              .setUrl(url.toString(), initialPosition: resume)
              .timeout(const Duration(seconds: 20));
          if (request == _trackRequest) {
            strmPlaybackRoute = StrmPlaybackRoute.direct;
          }
          return;
        }
      } on Exception {
        // The upstream may only be reachable from the server.
      }
      if (_disposed || request != _trackRequest) return;
    }
    final prefersMp3 =
        !kIsWeb &&
        !track.strm &&
        {
          TargetPlatform.iOS,
          TargetPlatform.macOS,
          TargetPlatform.windows,
        }.contains(defaultTargetPlatform) &&
        {'ogg', 'opus'}.contains(track.audioFormat);
    Future<void> load({required bool transcode}) async {
      await player
          .setUrl(
            (transcode
                    ? api.transcodedAudioUri(track.id, includeToken: kIsWeb)
                    : api.audioUri(track.id, includeToken: kIsWeb))
                .toString(),
            headers: headers,
            initialPosition: resume,
          )
          .timeout(Duration(seconds: transcode ? 90 : 20));
      if (track.strm && request == _trackRequest) {
        strmPlaybackRoute = transcode
            ? StrmPlaybackRoute.transcode
            : StrmPlaybackRoute.relay;
      }
    }

    try {
      await load(transcode: prefersMp3);
    } catch (failure) {
      if (failure is! PlayerException && failure is! TimeoutException) rethrow;
      if (_disposed || request != _trackRequest) return;
      // Older servers and STRM files with no format hint can still fall back.
      await load(transcode: !prefersMp3);
    }
  }

  void _watchBuffering(PlayerState state) {
    if (!_remoteTrack ||
        !_wantsPlayback ||
        !state.playing ||
        state.processingState != ProcessingState.buffering) {
      _bufferTimeout?.cancel();
      _bufferTimeout = null;
      if (state.processingState == ProcessingState.ready && state.playing) {
        _recoveryAttempted = false;
        if (_resume?.failure == null) _resume = null;
      }
      return;
    }
    _bufferTimeout ??= Timer(const Duration(seconds: 8), () {
      _bufferTimeout = null;
      if (player.processingState == ProcessingState.buffering) {
        _interrupted();
      }
    });
  }

  void _interrupted({Object? error, Duration? offset}) {
    final track = currentTrack;
    if (_disposed || track == null || !_wantsPlayback) return;
    final activity = _activity;
    if (activity != null) {
      activity.setPlaying(false);
      unawaited(
        activity.checkpoint(
          _outbox,
          (offset ?? player.position).inMilliseconds,
        ),
      );
    }
    if (!_remoteTrack) {
      if (error != null) {
        this.error = croonText("播放失败：{0}", [error]);
        notifyListeners();
      }
      return;
    }
    if (_resume?.failure != null) return;
    _resume = (
      trackId: track.id,
      offset:
          offset ??
          (player.position == Duration.zero
              ? _lastTrackPosition
              : player.position),
      failure: error,
      retry: !_recoveryAttempted || offline,
    );
    notifyListeners();
    unawaited(_connection.checkNow());
  }

  Future<void> _resumeInterruptedTrack() async {
    final resume = _resume;
    if (_disposed ||
        offline ||
        !_wantsPlayback ||
        resume == null ||
        currentTrack?.id != resume.trackId) {
      return;
    }
    if (resume.failure == null &&
        player.processingState != ProcessingState.buffering) {
      _resume = null;
      notifyListeners();
      return;
    }
    _resume = null;
    if (!resume.retry) {
      _wantsPlayback = false;
      _manualRetryOffset = resume.offset;
      playbackIssue = resume.failure == null
          ? croonText("播放连接中断，请重试。")
          : croonText("无法播放：{0}", [resume.failure]);
      notifyListeners();
      try {
        await player.pause();
      } catch (_) {
        // The native player may already have released the failed source.
      }
      return;
    }
    try {
      await _startTrack(
        trackIndex,
        resume: resume.offset,
        saveOld: false,
        recovering: true,
      );
    } catch (e) {
      _manualRetryOffset = resume.offset;
      playbackIssue = croonText("无法播放：{0}", [e]);
      notifyListeners();
    }
  }

  int? _interruptedRequest;

  // 只恢复系统中断前正在播放的那一集。用户暂停、切换或停止后撤销恢复。
  Future<void> audioInterruption({
    required bool begin,
    bool resume = false,
  }) async {
    if (_disposed) return;
    if (begin) {
      if (!player.playing && !(switchingTrack && _wantsPlayback)) return;
      final request = _trackRequest;
      final paused = pausePlayback(waitForProgress: false);
      _interruptedRequest = request;
      await paused;
      return;
    }
    final request = _interruptedRequest;
    _interruptedRequest = null;
    if (!resume ||
        request != _trackRequest ||
        player.playing ||
        currentPodcastPlayback?.episode != null ||
        playbackEnded) {
      return;
    }
    _pauseClock = null;
    if (switchingTrack) {
      _wantsPlayback = true;
      notifyListeners();
    } else {
      await togglePlayback();
    }
  }

  Future<void> pausePlayback({bool waitForProgress = true}) async {
    _interruptedRequest = null;
    if (_trackReady &&
        player.playing &&
        player.processingState == ProcessingState.ready &&
        currentWork?.contentType == 'audiobook') {
      _pauseClock = Stopwatch()..start();
    }
    _wantsPlayback = false;
    _bufferTimeout?.cancel();
    _bufferTimeout = null;
    await player.pause();
    final saved = saveProgress();
    if (waitForProgress) {
      await saved;
    } else {
      unawaited(saved);
    }
    notifyListeners();
  }

  Future<void> stopPlayback({bool waitForProgress = true}) async {
    _pauseClock = null;
    final saved = saveProgress();
    _wantsPlayback = false;
    ++_trackRequest;
    _openingTrack = null;
    _resume = null;
    _remoteTrack = false;
    _bufferTimeout?.cancel();
    _bufferTimeout = null;
    _trackReady = false;
    _nextAfterSleep = null;
    _manualRetryOffset = null;
    playbackIssue = null;
    await player.stop();
    if (waitForProgress) {
      await saved;
    } else {
      unawaited(saved);
    }
    _activity = null;
    notifyListeners();
  }

  bool _changingBookSpeed = false;
  int? _speedRestoredFor;

  // Windows 切换音源时，加载调用可能先返回，随后播放会话才把倍速重置为 1。
  // 等新章节真正开始播放并回报原速后再补设，每次加载最多一次。
  void _restoreWindowsBookSpeed(double speed) {
    if (_disposed ||
        !_trackReady ||
        _changingBookSpeed ||
        _speedRestoredFor == _trackRequest ||
        currentWork?.contentType != 'audiobook' ||
        bookSpeed == 1 ||
        speed != 1 ||
        player.speed != 1 ||
        !player.playing ||
        player.processingState != ProcessingState.ready) {
      return;
    }
    _speedRestoredFor = _trackRequest;
    unawaited(
      player.setSpeed(bookSpeed).catchError((Object e) {
        if (_disposed || _speedRestoredFor != _trackRequest) return;
        error = croonText("无法保存播放设置");
        notifyListeners();
      }),
    );
  }

  Future<void> setBookSpeed(double value) async {
    final work = currentWork;
    if (!value.isFinite ||
        value < .5 ||
        value > 16 ||
        work?.contentType != 'audiobook') {
      return;
    }
    _changingBookSpeed = true;
    try {
      await player.setSpeed(value);
    } finally {
      _changingBookSpeed = false;
    }
    if (_disposed || currentWork?.id != work!.id) return;
    bookSpeed = value;
    _clock.refresh();
    maxBookSpeed = max(maxBookSpeed, value);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await _bookSettings.save(work.id, {'speed': value}, online: !offline);
    await prefs.setDouble(_maxBookSpeedKey, maxBookSpeed);
  }

  Future<Map<String, dynamic>?> _getMusicMetadata(int trackId) =>
      _pendingMusicMetadata.putIfAbsent(trackId, () async {
        try {
          final data = await api.get('/tracks/$trackId/music-metadata');
          _musicMetadata.remove(trackId);
          _musicMetadata[trackId] = data;
          if (_musicMetadata.length > 64) {
            _musicMetadata.remove(_musicMetadata.keys.first);
          }
          return data;
        } catch (_) {
          return _musicMetadata[trackId];
        } finally {
          _pendingMusicMetadata.remove(trackId);
        }
      });

  void _applyMusicMetadata(Work work, int trackId, Map<String, dynamic> data) {
    lyrics = data['lyrics'] as String?;
    final artist = data['artist'] as String? ?? '';
    final album = data['album_title'] as String? ?? '';
    musicCaption = [
      artist.isEmpty ? work.author : artist,
      album.isEmpty ? work.title : album,
    ].where((value) => value.isNotEmpty).join(' · ');
    if (data.containsKey('cover_path')) {
      musicCoverId = data['cover_path'] == null ? null : trackId;
      musicCoverHash = (data['cover_hash'] as String?) ?? musicCoverHash;
    }
  }

  Future<void> _loadLyrics(Work work, int trackId, int request) async {
    final data = await _getMusicMetadata(trackId);
    if (!_disposed && request == _lyricsRequest && data != null) {
      _applyMusicMetadata(work, trackId, data);
      notifyListeners();
    }
  }

  Future<void> togglePlayback() async {
    _interruptedRequest = null;
    if (_podcastPlayback?.episode != null) await _podcastPlayback!.close();
    final retryOffset = _manualRetryOffset;
    if (_nextAfterSleep case final next?) {
      await startTrack(next, saveOld: false);
    } else if (waitingForPlayback || player.playing) {
      await pausePlayback();
    } else if (_resume != null) {
      _wantsPlayback = true;
      notifyListeners();
      await reconnect();
    } else if (retryOffset != null ||
        playbackEnded ||
        (!_trackReady && currentTrack != null)) {
      await startTrack(
        trackIndex,
        resume:
            retryOffset ?? (playbackEnded ? Duration.zero : player.position),
        saveOld: false,
      );
    } else {
      final request = _trackRequest;
      final paused = _pauseClock;
      _pauseClock = null;
      if (paused != null &&
          resumeRewindSeconds > 0 &&
          paused.elapsed >= Duration(seconds: resumeAfterSeconds)) {
        final current = player.position;
        final intro = chapterSkips.startAt(
          Duration.zero,
          player.duration ??
              Duration(milliseconds: currentTrack?.durationMs ?? 0),
        );
        final target = current - Duration(seconds: resumeRewindSeconds);
        if (current > intro) await player.seek(target < intro ? intro : target);
      }
      if (_disposed || request != _trackRequest) return;
      _wantsPlayback = true;
      await player.play();
    }
  }

  void cyclePlaybackMode() {
    playbackMode = (playbackMode + 1) % 3;
    _resetShuffle();
    final mode = playbackMode;
    unawaited(
      SharedPreferences.getInstance()
          .then((prefs) async {
            await prefs.setInt(_playbackModeKey, mode);
          })
          .catchError((Object _) {}),
    );
    notifyListeners();
  }

  bool get _shuffling =>
      currentWork?.contentType == 'music' && playbackMode == 2;

  void _resetShuffle() {
    _shuffleRemaining.clear();
    _shuffleHistory.clear();
  }

  void _fillShuffle() {
    if (_shuffleRemaining.isNotEmpty) return;
    _shuffleRemaining.addAll(
      [
        for (var i = 0; i < tracks.length; i++)
          if (i != trackIndex) i,
      ]..shuffle(_shuffleRandom),
    );
  }

  void _recordShuffleChoice(int index) {
    _fillShuffle();
    _shuffleRemaining.remove(index);
    _shuffleHistory.add(trackIndex);
  }

  int _nextShuffleIndex() {
    _fillShuffle();
    final index = _shuffleRemaining.removeLast();
    _shuffleHistory.add(trackIndex);
    return index;
  }

  bool canSkipTrack(int delta) {
    if (currentTrack == null || opening || switchingTrack) return false;
    if (_shuffling) {
      return delta > 0 ? tracks.length > 1 : _shuffleHistory.isNotEmpty;
    }
    final index = trackIndex + delta;
    return index >= 0 && index < tracks.length;
  }

  Future<void> skipTrack(int delta) async {
    if (!canSkipTrack(delta)) return;
    if (!_shuffling) {
      await startTrack(trackIndex + delta);
    } else if (delta > 0) {
      await startTrack(_nextShuffleIndex());
    } else {
      final previous = _shuffleHistory.removeLast();
      _shuffleRemaining.remove(previous);
      _shuffleRemaining.remove(trackIndex);
      _shuffleRemaining.add(trackIndex);
      await startTrack(previous);
    }
  }

  void _finishCurrentTrack() {
    if (!_trackReady || _completedRequest == _trackRequest) return;
    _completedRequest = _trackRequest;
    unawaited(
      _completeTrack().catchError((Object e) {
        error = croonText("切换音轨失败：{0}", [e]);
        notifyListeners();
      }),
    );
  }

  Future<void> _completeTrack() async {
    final work = currentWork, completed = currentTrack;
    if (work == null || completed == null || !_trackReady) return;
    if (work.contentType == 'audiobook') _chapterFinished(work, completed);
    final music = work.contentType == 'music';
    final last = trackIndex == tracks.length - 1;
    final gap =
        !last &&
        _localOnly &&
        !music &&
        completed.ordinal > 0 &&
        tracks[trackIndex + 1].ordinal > completed.ordinal + 1;
    final remaining = music ? null : sleepChapters;
    final shouldStop = remaining == 1;
    final canAdvance = !last && !gap;
    final next = !music && canAdvance ? trackIndex + 1 : null;
    if (remaining != null) {
      sleepChapters = canAdvance && !shouldStop ? remaining - 1 : null;
    }
    _activity?.setPlaying(false);
    final saved = saveProgress(
      finished: last && !_localOnly && (!music || playbackMode == 0),
      nextChapter: next == null ? null : tracks[next],
    );
    unawaited(saved);
    try {
      int? advanceTo;
      if (music && playbackMode == 1) {
        advanceTo = trackIndex;
      } else if (music && playbackMode == 2 && tracks.length > 1) {
        advanceTo = _nextShuffleIndex();
      } else if (canAdvance && !shouldStop) {
        advanceTo = trackIndex + 1;
      }
      if (advanceTo != null) {
        await _startTrack(
          advanceTo,
          resume: Duration.zero,
          saveOld: false,
          seamless: player.processingState == ProcessingState.completed,
        );
      } else {
        _trackReady = false;
        _wantsPlayback = false;
        _resume = null;
        final request = _trackRequest;
        await player.stop();
        if (_disposed || request != _trackRequest) return;
        _nextAfterSleep = next;
        playbackEnded = true;
        notifyListeners();
      }
    } finally {
      try {
        await cache.trackCompleted(work, completed);
      } catch (_) {
        error = croonText("已听完，但无法清理本地缓存。可在缓存管理中手动删除。");
        notifyListeners();
      }
    }
  }

  Future<void> saveProgress({bool finished = false, Track? nextChapter}) async {
    final activity = _activity;
    final offset = (_resume?.offset ?? _manualRetryOffset ?? player.position)
        .inMilliseconds;
    await Future.wait([
      if (activity != null) activity.checkpoint(_outbox, offset),
      _savePosition(finished: finished, nextChapter: nextChapter),
    ]);
  }

  Future<void> _savePosition({required bool finished, Track? nextChapter}) {
    final work = currentWork, track = nextChapter ?? currentTrack;
    if (work == null || track == null || !_trackReady) return _saveQueue;
    final offset = nextChapter != null
        ? 0
        : (_resume?.offset ?? _manualRetryOffset ?? player.position)
              .inMilliseconds;
    final progress = Position(
      trackId: track.id,
      offsetMs: offset,
      revision: position.revision,
      finished: finished,
    );
    // 有声书的本地断点和待上传进度由 queuePosition 一次写入。
    if (_queueSongs.isNotEmpty ||
        work.contentType != 'audiobook' ||
        syncingConflict) {
      cache.rememberPosition(work.id, progress);
    }
    if (_queueSongs.isNotEmpty) {
      _songOffsets[track.id] = finished ? 0 : offset;
      if (offline || _localOnly) return _saveQueue;
      _saveQueue = _saveQueue.then((_) async {
        if (_disposed) return;
        final endpoint = '/works/${work.id}/position';
        try {
          final previous =
              _musicPositions[work.id] ??
              Position.fromJson(await api.get(endpoint));
          _musicPositions[work.id] = await api.savePosition(
            work.id,
            Position(
              trackId: track.id,
              offsetMs: offset,
              revision: previous.revision,
            ),
          );
        } on ApiException catch (e) {
          if (e.status == 409) _musicPositions.remove(work.id);
        } catch (_) {
          // Music playback continues if the server cannot record listening history.
        }
      });
      return _saveQueue;
    }
    if (syncingConflict) return _saveQueue;
    if (work.contentType == 'audiobook' && cache.available) {
      return cache
          .queuePosition(work.id, progress)
          .then((_) => syncPendingProgress())
          .catchError((Object e) {
            error = croonText("无法保存本地收听进度：{0}", [e]);
            notifyListeners();
          });
    }
    if (_localOnly || offline) return _saveQueue;
    _saveQueue = _saveQueue.then((_) async {
      if (syncingConflict || currentWork?.id != work.id) return;
      try {
        position = await api.savePosition(
          work.id,
          Position(
            trackId: track.id,
            offsetMs: offset,
            revision: position.revision,
            finished: finished,
          ),
        );
        if (finished) unawaited(loadSeriesSuggestions());
      } on ApiException catch (e) {
        if (e.status == 409) {
          syncingConflict = true;
          error = croonText("其他设备更新了播放进度，已暂停同步。请重新打开作品以加载最新进度。");
        } else {
          error = croonText("播放进度保存失败：{0}", [e]);
        }
      } catch (e) {
        error = croonText("播放进度保存失败：{0}", [e]);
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
    sleepChapters = null;
    sleepUntil = duration == null ? null : DateTime.now().add(duration);
    if (duration != null) {
      _sleepTimer = Timer(duration, () {
        sleepUntil = null;
        notifyListeners();
        unawaited(
          pausePlayback().catchError((Object e) {
            error = croonText("播放失败：{0}", [e]);
            notifyListeners();
          }),
        );
      });
    }
    notifyListeners();
  }

  void setChapterSleepTimer(int count) {
    if (count < 1 || currentWork?.contentType != 'audiobook') return;
    _sleepTimer?.cancel();
    sleepUntil = null;
    sleepChapters = count;
    notifyListeners();
  }

  Future<void> addBookmark({String note = ''}) async {
    if (currentWork == null || currentTrack == null) return;
    await api.request(
      'POST',
      '/works/${currentWork!.id}/bookmarks',
      body: {
        'track_id': currentTrack!.id,
        'offset_ms': player.position.inMilliseconds,
        'note': note,
      },
    );
  }

  @override
  void dispose() {
    _disposed = true;
    mediaHandler?.detach(this);
    _connection.dispose();
    _clock.dispose();
    _outbox.close();
    _bufferTimeout?.cancel();
    _timer?.cancel();
    _sleepTimer?.cancel();
    for (final s in _subscriptions) {
      unawaited(s.cancel());
    }
    cache.removeListener(notifyListeners);
    cache.dispose();
    _podcastPlayback?.dispose();
    _podcastCache?.dispose();
    unawaited(player.dispose());
    api.close();
    super.dispose();
  }
}
