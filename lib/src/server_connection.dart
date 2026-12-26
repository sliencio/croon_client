import 'dart:async';

import 'api.dart';

enum ServerStatus { online, offline, expired }

/// Probes the current server without overlapping requests. A missed heartbeat
/// gets a quick second check before the app reports a connection loss.
class ServerConnection {
  ServerConnection({
    required this.probe,
    required this.onStatusChanged,
    required this.onReachable,
    required ServerStatus initialStatus,
    this.enabled = true,
  }) : _status = initialStatus {
    _schedule(_status == ServerStatus.online ? heartbeat : retryStart);
  }

  static const heartbeat = Duration(seconds: 30);
  static const retryStart = Duration(seconds: 3);

  final bool enabled;
  final Future<void> Function() probe;
  final void Function(ServerStatus) onStatusChanged;
  final void Function() onReachable;
  ServerStatus _status;
  ServerStatus get status => _status;
  Future<bool>? _inFlight;
  Timer? _timer;
  int _failures = 0;
  bool _disposed = false;

  bool _background = false;

  // 隐藏期间不做例行探活，失败重试和播放中断触发的主动检查仍然有效。
  void setBackground(bool value) {
    _background = value;
    if (_failures == 0 && _status == ServerStatus.online) _schedule(heartbeat);
  }

  Future<bool> checkNow() {
    if (!enabled || _disposed || _status == ServerStatus.expired) {
      return Future.value(false);
    }
    _timer?.cancel();
    return _inFlight ??= _check().whenComplete(() => _inFlight = null);
  }

  Future<bool> _check() async {
    try {
      await probe();
      if (_disposed || _status == ServerStatus.expired) return false;
      _failures = 0;
      _change(ServerStatus.online);
      _schedule(heartbeat);
      onReachable();
      return true;
    } catch (error) {
      if (_disposed || _status == ServerStatus.expired) return false;
      if (error is ApiException && error.status == 401) {
        expire();
        return false;
      }
      _failures++;
      if (_failures >= 2) _change(ServerStatus.offline);
      final seconds = switch (_failures) {
        1 || 2 => 3,
        3 => 6,
        4 => 12,
        5 => 24,
        _ => 30,
      };
      _schedule(Duration(seconds: seconds));
      return false;
    }
  }

  void expire() {
    if (_disposed) return;
    _timer?.cancel();
    _change(ServerStatus.expired);
  }

  void _change(ServerStatus status) {
    if (status == _status) return;
    _status = status;
    onStatusChanged(status);
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    if (_background && _failures == 0 && _status == ServerStatus.online) return;
    if (enabled && !_disposed && _status != ServerStatus.expired) {
      _timer = Timer(delay, () => unawaited(checkNow()));
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
  }
}
