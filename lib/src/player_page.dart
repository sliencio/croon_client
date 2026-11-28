part of '../main.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key, required this.state});
  final ClientState state;
  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  bool showLyrics = false;
  ClientState get s => widget.state;
  final _position = ValueNotifier(Duration.zero);
  late final Listenable _changes = Listenable.merge([s, _position]);
  late final StreamSubscription<Duration> _positions;

  @override
  void initState() {
    super.initState();
    _positions = s.player.positionStream.listen(
      (value) => _position.value = value,
    );
  }

  @override
  void dispose() {
    unawaited(_positions.cancel());
    _position.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  void _queue(bool music) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Column(
        children: [
          ListTile(
            title: Text(
              music ? context.croonText("播放队列") : context.croonText("章节目录"),
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: s.tracks.length,
              itemBuilder: (_, i) => ListTile(
                leading: Icon(
                  s.cache.contains(s.tracks[i].id)
                      ? Icons.download_done
                      : i == s.trackIndex
                      ? Icons.graphic_eq
                      : Icons.play_arrow,
                ),
                title: Text(
                  s.tracks[i].title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                selected: i == s.trackIndex,
                onTap: () {
                  Navigator.pop(sheet);
                  unawaited(_run(() => s.startTrack(i)));
                },
              ),
            ),
          ),
        ],
      ),
    ),
  );

  void _sleep() => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(title: Text(context.croonText("定时关闭"))),
          for (final minutes in [15, 30, 45, 60])
            ListTile(
              title: Text(context.croonText("{0} 分钟后", [minutes])),
              onTap: () {
                s.setSleepTimer(Duration(minutes: minutes));
                Navigator.pop(sheet);
              },
            ),
          ListTile(
            title: Text(context.croonText("取消定时")),
            onTap: () {
              s.setSleepTimer(null);
              Navigator.pop(sheet);
            },
          ),
        ],
      ),
    ),
  );

  Widget _speed() => PopupMenuButton<double>(
    tooltip: context.croonText("播放倍速"),
    initialValue: s.bookSpeed,
    onSelected: (value) => _run(() => s.setBookSpeed(value)),
    itemBuilder: (_) => [
      for (final speed in [0.75, 1.0, 1.25, 1.5, 1.75, 2.0])
        PopupMenuItem(value: speed, child: Text('$speed×')),
    ],
    child: _playerTool(Icons.speed, '${s.bookSpeed}×'),
  );

  Widget _playerTool(IconData icon, String label, [VoidCallback? action]) {
    final body = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: context.colors.primary),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(color: context.colors.onSurface, fontSize: 12),
          ),
        ],
      ),
    );
    return action == null
        ? body
        : InkWell(
            onTap: action,
            borderRadius: BorderRadius.circular(12),
            child: body,
          );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _changes,
    builder: (context, _) {
      final work = s.currentWork;
      if (work == null) {
        return Scaffold(
          body: Center(child: Text(context.croonText("没有播放中的作品"))),
        );
      }
      final track = s.currentTrack;
      final music = work.contentType == 'music';
      final duration =
          s.player.duration ?? Duration(milliseconds: track?.durationMs ?? 0);
      final total = duration.inMilliseconds;
      final position = s.player.position.inMilliseconds;
      final headline = music ? track?.title ?? work.title : work.title;
      final details = music ? s.musicCaption : track?.title ?? '';
      final playing =
          (s.player.playing || s.waitingForPlayback) && !s.playbackEnded;

      void jump(int seconds) {
        if (total <= 0) return;
        final offset = (position + seconds * 1000).clamp(0, total);
        unawaited(_run(() => s.player.seek(Duration(milliseconds: offset))));
      }

      return Scaffold(
        appBar: AppBar(
          title: Text(
            music ? context.croonText("正在播放") : context.croonText("正在听书"),
          ),
          actions: [
            if (track != null)
              TrackCacheButton(state: s, work: work, track: track),
            if (!music)
              IconButton(
                tooltip: context.croonText("添加书签"),
                onPressed: () => _run(() async {
                  await s.addBookmark();
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(context.croonText("书签已保存"))),
                    );
                  }
                }),
                icon: const Icon(Icons.bookmark_add_outlined),
              ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: LayoutBuilder(
                builder: (_, constraints) {
                  final artWidth = (constraints.maxHeight * .40).clamp(
                    130.0,
                    270.0,
                  );
                  return ListView(
                    padding: const EdgeInsets.fromLTRB(24, 12, 24, 18),
                    children: [
                      Center(
                        child: SizedBox(
                          width: music && showLyrics
                              ? double.infinity
                              : artWidth,
                          height: music ? artWidth : artWidth * 1.15,
                          child: music && showLyrics
                              ? LyricsView(
                                  key: ValueKey(track?.id),
                                  lyrics: s.lyrics,
                                  position: s.player.position,
                                  onSeek: (duration) =>
                                      _run(() => s.player.seek(duration)),
                                )
                              : WorkCover(
                                  api: s.api,
                                  work: work,
                                  trackCoverId: music ? s.musicCoverId : null,
                                ),
                        ),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        headline,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 25,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (details.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Text(
                            details,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: context.colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      if (track != null && s.cache.contains(track.id))
                        Padding(
                          padding: EdgeInsets.only(top: 6),
                          child: Text(
                            context.croonText("已缓存"),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: context.colors.primary,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      const SizedBox(height: 12),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 4,
                        children: [
                          if (music)
                            _playerTool(
                              [
                                Icons.repeat,
                                Icons.repeat_one,
                                Icons.shuffle,
                              ][s.playbackMode],
                              [
                                context.croonText("顺序播放"),
                                context.croonText("单曲循环"),
                                context.croonText("随机播放"),
                              ][s.playbackMode],
                              s.cyclePlaybackMode,
                            )
                          else
                            _speed(),
                          if (music)
                            _playerTool(
                              Icons.lyrics_outlined,
                              showLyrics
                                  ? context.croonText("封面")
                                  : context.croonText("歌词"),
                              () => setState(() => showLyrics = !showLyrics),
                            )
                          else
                            _playerTool(
                              Icons.history,
                              context.croonText("收听历史"),
                              () => Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                  builder: (_) => _HistoryPage(state: s),
                                ),
                              ),
                            ),
                          _playerTool(
                            Icons.bedtime_outlined,
                            s.sleepUntil == null
                                ? context.croonText("定时关闭")
                                : context.croonText("已定时"),
                            _sleep,
                          ),
                          _playerTool(
                            Icons.format_list_bulleted,
                            music
                                ? context.croonText("播放队列")
                                : context.croonText("章节目录"),
                            () => _queue(music),
                          ),
                        ],
                      ),
                      if (s.waitingForPlayback)
                        Text(
                          context.croonText("正在重新连接…"),
                          style: TextStyle(
                            color: context.colors.onSurfaceVariant,
                          ),
                        ),
                      if (s.playbackIssue case final issue?)
                        Text(
                          issue,
                          style: TextStyle(color: context.colors.error),
                        ),
                      Slider(
                        value: total > 0
                            ? (position / total).clamp(0.0, 1.0)
                            : 0,
                        onChanged: total <= 0
                            ? null
                            : (value) => unawaited(
                                _run(
                                  () => s.player.seek(
                                    Duration(
                                      milliseconds: (total * value).round(),
                                    ),
                                  ),
                                ),
                              ),
                        onChangeEnd: (_) => unawaited(s.saveProgress()),
                        activeColor: context.colors.primary,
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            formatDuration(s.player.position),
                            style: TextStyle(
                              color: context.colors.onSurfaceVariant,
                            ),
                          ),
                          Text(
                            formatDuration(duration),
                            style: TextStyle(
                              color: context.colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          if (!music)
                            IconButton(
                              tooltip: context.croonText("后退 15 秒"),
                              onPressed: () => jump(-15),
                              icon: const Text(
                                '−15',
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
                            ),
                          IconButton(
                            tooltip: music
                                ? context.croonText("上一首")
                                : context.croonText("上一章"),
                            onPressed: s.trackIndex > 0
                                ? () =>
                                      _run(() => s.startTrack(s.trackIndex - 1))
                                : null,
                            icon: const Icon(Icons.skip_previous),
                          ),
                          FilledButton(
                            onPressed: track == null
                                ? null
                                : () => _run(s.togglePlayback),
                            style: FilledButton.styleFrom(
                              shape: const CircleBorder(),
                              padding: const EdgeInsets.all(20),
                            ),
                            child: Icon(
                              playing ? Icons.pause : Icons.play_arrow,
                              semanticLabel: playing
                                  ? context.croonText("暂停")
                                  : context.croonText("播放"),
                            ),
                          ),
                          IconButton(
                            tooltip: music
                                ? context.croonText("下一首")
                                : context.croonText("下一章"),
                            onPressed:
                                track != null &&
                                    s.trackIndex + 1 < s.tracks.length
                                ? () =>
                                      _run(() => s.startTrack(s.trackIndex + 1))
                                : null,
                            icon: const Icon(Icons.skip_next),
                          ),
                          if (!music)
                            IconButton(
                              tooltip: context.croonText("前进 30 秒"),
                              onPressed: () => jump(30),
                              icon: const Icon(Icons.forward_30),
                            ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
    },
  );
}

class LyricsView extends StatefulWidget {
  const LyricsView({
    super.key,
    required this.lyrics,
    required this.position,
    required this.onSeek,
  });
  final String? lyrics;
  final Duration position;
  final ValueChanged<Duration> onSeek;

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  final _scroll = ScrollController();
  List<({Duration? time, String text})> _lines = [];
  int _active = -1;
  static const _lineHeight = 44.0;

  @override
  void initState() {
    super.initState();
    _read();
    _sync();
  }

  @override
  void didUpdateWidget(LyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lyrics != widget.lyrics) _read();
    _sync();
  }

  void _read() {
    final stamp = RegExp(r'\[(\d+):(\d{2})(?:[.:](\d{1,3}))?\]');
    final timed = <({Duration? time, String text})>[];
    final plain = <({Duration? time, String text})>[];
    for (final raw in (widget.lyrics ?? '').split('\n')) {
      final text = raw.replaceAll(RegExp(r'\[[^\]]*\]'), '').trim();
      if (text.isEmpty) continue;
      final tags = stamp.allMatches(raw);
      if (tags.isEmpty) plain.add((time: null, text: text));
      for (final tag in tags) {
        final time = Duration(
          minutes: int.parse(tag[1]!),
          seconds: int.parse(tag[2]!),
          milliseconds: int.parse((tag[3] ?? '').padRight(3, '0')),
        );
        timed.add((time: time, text: text));
      }
    }
    timed.sort((a, b) => a.time!.compareTo(b.time!));
    _lines = timed.isEmpty ? plain : timed;
    _active = -1;
  }

  void _sync() {
    final next = _lines.lastIndexWhere(
      (line) => line.time != null && line.time! <= widget.position,
    );
    if (next == _active) return;
    _active = next;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || next != _active) return;
      final offset =
          (next * _lineHeight -
                  _scroll.position.viewportDimension / 2 +
                  _lineHeight / 2)
              .clamp(0.0, _scroll.position.maxScrollExtent);
      _scroll.animateTo(
        offset,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_lines.isEmpty) {
      return Center(
        child: Text(
          context.croonText("暂无歌词"),
          style: TextStyle(color: context.colors.onSurfaceVariant),
        ),
      );
    }
    return ListView.builder(
      controller: _scroll,
      itemExtent: _lineHeight,
      itemCount: _lines.length,
      itemBuilder: (_, index) {
        final line = _lines[index];
        final time = line.time;
        return InkWell(
          onTap: time == null ? null : () => widget.onSeek(time),
          child: Center(
            child: Text(
              line.text,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: _active == index
                    ? context.colors.primary
                    : context.colors.onSurfaceVariant,
                fontWeight: _active == index
                    ? FontWeight.w700
                    : FontWeight.normal,
              ),
            ),
          ),
        );
      },
    );
  }
}
