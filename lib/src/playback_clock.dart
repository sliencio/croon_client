import 'dart:async';

import 'package:just_audio/just_audio.dart';

/// 所有播放界面共用一个可停止的进度时钟。原生播放事件（包括跳转）
/// 始终送给播放逻辑，界面不可见时只保留断点恢复和跳片尾所需的采样。
class PlaybackClock {
  PlaybackClock(this.player, {this.onPosition, this.idleInterval}) {
    _positions = StreamController<Duration>.broadcast(
      onListen: refresh,
      onCancel: refresh,
    );
    _events = player.playerEventStream.listen((_) => refresh());
  }

  final AudioPlayer player;
  final void Function(Duration)? onPosition;
  final Duration? Function(Duration)? idleInterval;
  late final StreamSubscription<PlayerEvent> _events;
  late final StreamController<Duration> _positions;
  late final Stream<Duration> positions = _positions.stream.distinct();
  Timer? _tick;
  bool _background = false;

  set background(bool value) {
    if (_background == value) return;
    _background = value;
    refresh();
  }

  void refresh() {
    _tick?.cancel();
    if (_positions.isClosed) return;
    final position = player.position;
    onPosition?.call(position);
    final visible = !_background && _positions.hasListener;
    if (visible) _positions.add(position);
    if (!player.playing || player.processingState != ProcessingState.ready) {
      return;
    }
    final delay = visible
        ? Duration(
            milliseconds: ((player.duration?.inMilliseconds ?? 160000) ~/ 800)
                .clamp(50, 200),
          )
        : idleInterval?.call(position);
    if (delay != null) _tick = Timer(delay, refresh);
  }

  void dispose() {
    _tick?.cancel();
    unawaited(_events.cancel());
    unawaited(_positions.close());
  }
}
