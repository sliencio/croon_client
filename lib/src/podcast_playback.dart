import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import 'api.dart';
import 'audio_cache.dart';
import 'playback_clock.dart';

class PodcastPlayback extends ChangeNotifier {
  PodcastPlayback({
    required this.api,
    required this.cache,
    required this.isOffline,
    required this.pauseOtherAudio,
    AudioPlayer? audioPlayer,
  }) : player =
           audioPlayer ??
           AudioPlayer(
             useProxyForRequestHeaders:
                 !kIsWeb && defaultTargetPlatform == TargetPlatform.windows,
           ) {
    _states = player.playerStateStream.listen((state) {
      if (_disposed || episode == null) return;
      if (state.playing &&
          state.processingState == ProcessingState.completed &&
          player.processingState == ProcessingState.completed &&
          ready) {
        _save(finished: true);
        if (hasNext) {
          unawaited(next());
        } else {
          unawaited(toggle());
        }
      }
      notifyListeners();
    });
    _errors = player.errorStream.listen((failure) {
      if (_disposed || !ready || loading) return;
      error = failure;
      notifyListeners();
    });
    _clock = PlaybackClock(player);
  }

  late final PlaybackClock _clock;
  Stream<Duration> get positions => _clock.positions;

  void setBackground(bool value) => _clock.background = value;

  final CroonApi api;
  final AudioCache cache;
  final bool Function() isOffline;
  final Future<void> Function() pauseOtherAudio;
  final AudioPlayer player;
  late final StreamSubscription<PlayerState> _states;
  late final StreamSubscription<PlayerException> _errors;
  List<Map<String, dynamic>> _queue = [];
  final _positions = <int, Position>{};
  final _recentEpisodes = <int, Map<String, dynamic>>{};
  Future<void> _writes = Future.value();
  Future<void> _stop = Future.value();
  int _index = 0, _request = 0, _last = 0;
  bool _lastFinished = false, _disposed = false;
  bool loading = false, ready = false;
  Object? error;
  double speed = 1;

  Map<String, dynamic>? get episode => _queue.isEmpty ? null : _queue[_index];
  int? get episodeId => episode?['id'] as int?;
  bool get buffering =>
      player.playing && player.processingState == ProcessingState.buffering;
  bool get hasNext => _index + 1 < _queue.length;
  Iterable<Map<String, dynamic>> get recentEpisodes => _recentEpisodes.values;

  Position? positionFor(Map<String, dynamic> selected) {
    final id = selected['id'] as int;
    final local = _positions[id] ?? cache.localPosition(id);
    if (local == null || isOffline()) return local;
    final remoteTime = DateTime.tryParse(
      selected['played_at'] as String? ?? '',
    );
    return remoteTime == null || (local.touchedAt?.isAfter(remoteTime) ?? false)
        ? local
        : null;
  }

  Future<void> play(List<Map<String, dynamic>> queue) async {
    if (queue.isEmpty || loading || _disposed) return;
    if (episodeId == queue.first['id'] && ready && error == null) {
      if (queue.length > 1) {
        _queue = queue;
        _index = 0;
        notifyListeners();
      }
      if (!player.playing) await toggle();
      return;
    }
    await _open(queue, 0);
  }

  Future<void> next() async {
    if (hasNext && !loading) await _open(_queue, _index + 1);
  }

  Future<void> retry() => _open(_queue, _index);

  Future<void> _open(List<Map<String, dynamic>> queue, int index) async {
    if (_disposed || loading || queue.isEmpty) return;
    _save();
    final request = ++_request;
    _queue = queue;
    _index = index;
    ready = false;
    loading = true;
    error = null;
    notifyListeners();
    final selected = queue[index];
    final id = selected['id'] as int;
    try {
      await _stop;
      if (_disposed || request != _request) return;
      await pauseOtherAudio();
      if (_disposed || request != _request) return;
      await player.pause();
      if (_disposed || request != _request) return;
      final local = await cache.uriFor(id);
      if (local == null) {
        if (isOffline()) {
          throw StateError('Downloaded episode is unavailable');
        }
        await api.prepareAudioSession();
      }
      if (_disposed || request != _request) return;
      final target =
          local ??
          api.uri(
            '/podcast-episodes/$id/audio',
            kIsWeb ? {'token': api.token ?? ''} : null,
          );
      final saved = positionFor(selected);
      final finished = saved?.finished ?? (selected['finished'] == true);
      final initial = finished
          ? Duration.zero
          : Duration(
              milliseconds:
                  saved?.offsetMs ??
                  ((selected['offset_seconds'] as int? ?? 0) * 1000),
            );
      final duration = await player
          .setUrl(
            target.toString(),
            headers: local != null || kIsWeb ? null : api.authorization,
            initialPosition: initial,
          )
          .timeout(const Duration(seconds: 30));
      if (_disposed || request != _request) return;
      if (duration != null && initial >= duration) {
        await player.seek(Duration.zero);
      }
      if (_disposed || request != _request) return;
      _last = player.position.inSeconds;
      _lastFinished = finished;
      ready = true;
      unawaited(_start(request));
    } catch (failure) {
      if (!_disposed && request == _request) error = failure;
    } finally {
      if (!_disposed && request == _request) {
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> _perform(int request, Future<void> Function() action) async {
    try {
      await action();
    } catch (failure) {
      if (!_disposed && request == _request) {
        error = failure;
        notifyListeners();
      }
    }
  }

  Future<void> _start(int request) => _perform(request, player.play);

  Future<void> toggle() async {
    if (!ready || loading) return;
    final request = _request;
    await _perform(request, () async {
      if (player.playing) {
        await player.pause();
        if (request == _request) _save();
      } else {
        if (player.processingState == ProcessingState.completed) {
          await player.seek(Duration.zero);
        }
        if (!_disposed && request == _request) unawaited(_start(request));
      }
    });
  }

  Future<void> seek(Duration target) async {
    final duration = player.duration;
    if (!ready || duration == null) return;
    final request = _request;
    final offset = target.inMilliseconds.clamp(0, duration.inMilliseconds);
    await _perform(request, () async {
      await player.seek(Duration(milliseconds: offset));
      if (request == _request) _save();
    });
  }

  Future<void> setSpeed(double value) => _perform(_request, () async {
    await player.setSpeed(value);
    speed = value;
    if (!_disposed) notifyListeners();
  });

  void checkpoint() => _save();

  void _save({bool finished = false}) {
    final id = episodeId;
    if (!ready || id == null) return;
    final seconds = player.position.inSeconds;
    finished = finished || player.processingState == ProcessingState.completed;
    if (_last == seconds && _lastFinished == finished) return;
    _last = seconds;
    _lastFinished = finished;
    final position = Position(
      trackId: id,
      offsetMs: seconds * 1000,
      finished: finished,
      touchedAt: DateTime.now().toUtc(),
    );
    _positions[id] = position;
    _recentEpisodes[id] = episode!;
    cache.rememberPosition(id, position);
    if (!_disposed) notifyListeners();
    if (isOffline()) return;
    _writes = _writes.then((_) async {
      try {
        await api.request(
          'PATCH',
          '/podcast-episodes/$id',
          body: {'offset_seconds': seconds, 'finished': finished},
          timeout: const Duration(seconds: 5),
        );
      } catch (_) {
        // A failed checkpoint must not interrupt playback.
      }
    });
  }

  Future<void> close() async {
    if (episode == null || _disposed) return;
    _save();
    final request = ++_request;
    _queue = [];
    ready = loading = false;
    error = null;
    _stop = _perform(request, player.stop);
    notifyListeners();
    await _stop;
  }

  @override
  void dispose() {
    _disposed = true;
    _save();
    _clock.dispose();
    unawaited(_states.cancel());
    unawaited(_errors.cancel());
    unawaited(player.dispose());
    super.dispose();
  }
}
