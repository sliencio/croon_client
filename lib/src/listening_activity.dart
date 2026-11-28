import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'playback_device.dart';

/// Measures wall-clock time spent in the player's ready and playing states.
/// The playhead is retained for resuming history, but never used as a clock.
class ListeningActivity {
  ListeningActivity(this.workId, this.trackId)
    : id = List.generate(
        16,
        (_) => _random.nextInt(256),
      ).map((value) => value.toRadixString(16).padLeft(2, '0')).join();

  static final _random = Random.secure();
  final String id;
  final int workId, trackId;
  final _clock = Stopwatch();
  DateTime? _started, _lastPlayed;
  int _savedMs = 0;

  void setPlaying(bool playing) {
    if (playing) {
      _started ??= DateTime.now().toUtc();
      _clock.start();
    } else if (_clock.isRunning) {
      _clock.stop();
      _lastPlayed = DateTime.now().toUtc();
    }
  }

  Future<void> checkpoint(ActivityOutbox outbox, int offsetMs) async {
    final started = _started;
    final elapsed = _clock.elapsedMilliseconds;
    if (started == null || elapsed <= _savedMs) return;
    _savedMs = elapsed;
    final touched = _clock.isRunning
        ? DateTime.now().toUtc()
        : _lastPlayed ?? started;
    try {
      final device = await PlaybackDevice.current;
      await outbox.enqueue(id, {
        'work_id': workId,
        'track_id': trackId,
        'started_at': started.toIso8601String(),
        'touched_at': (touched.isBefore(started) ? started : touched)
            .toIso8601String(),
        'listened_ms': elapsed,
        'offset_ms': max(0, offsetMs),
        ...device.toJson(),
      });
    } catch (_) {
      if (_savedMs == elapsed) _savedMs = 0;
    }
  }
}

/// Persists cumulative snapshots before sending. Acknowledging an older
/// snapshot leaves any newer checkpoint of that event in the outbox.
class ActivityOutbox {
  ActivityOutbox(this.api, this.canSync)
    : _key = 'croon.activity.${sha256.convert(utf8.encode(api.cacheIdentity))}';

  final CroonApi api;
  final bool Function() canSync;
  final String _key;
  Future<void>? _sync;
  Future<void> _writing = Future.value();
  bool _closed = false, _queuedWhileSyncing = false;

  Map<String, dynamic> _read(SharedPreferences preferences) =>
      jsonDecode(preferences.getString(_key) ?? '{}') as Map<String, dynamic>;

  Future<void> _update(bool Function(Map<String, dynamic>) change) {
    final next = _writing.then((_) async {
      final preferences = await SharedPreferences.getInstance();
      final items = _read(preferences);
      if (change(items) &&
          !await preferences.setString(_key, jsonEncode(items))) {
        throw StateError('Could not save listening activity');
      }
    });
    _writing = next.catchError((Object _) {});
    return next;
  }

  Future<void> enqueue(String id, Map<String, Object?> snapshot) async {
    await _update((items) {
      final current = items[id] as Map?;
      if ((current?['listened_ms'] as int? ?? 0) >=
          (snapshot['listened_ms'] as int)) {
        return false;
      }
      items[id] = snapshot;
      return true;
    });
    if (_sync != null) _queuedWhileSyncing = true;
    unawaited(sync());
  }

  Future<void> sync() {
    if (_closed || !canSync() || api.serverId == null) return Future.value();
    return _sync ??= _drain().whenComplete(() => _sync = null);
  }

  Future<void> _drain() async {
    do {
      _queuedWhileSyncing = false;
      await _send();
    } while (_queuedWhileSyncing && !_closed && canSync());
  }

  Future<void> _send() async {
    try {
      await _writing;
      final preferences = await SharedPreferences.getInstance();
      for (final entry in _read(preferences).entries) {
        if (_closed || !canSync()) break;
        final snapshot = entry.value as Map;
        try {
          await api.request(
            'PUT',
            '/history/activity/${entry.key}',
            body: snapshot,
            timeout: const Duration(seconds: 5),
          );
        } on ApiException catch (error) {
          // An item can be removed or lose its source permission while offline.
          if (![400, 403, 404].contains(error.status) ||
              error.body?['error'] is! Map) {
            break;
          }
        }
        if (_closed) break;
        await _update((items) {
          if ((items[entry.key] as Map?)?['listened_ms'] !=
              snapshot['listened_ms']) {
            return false;
          }
          items.remove(entry.key);
          return true;
        });
      }
    } catch (_) {
      // Keep the persisted data for the next heartbeat or checkpoint.
    }
  }

  void close() => _closed = true;
}
