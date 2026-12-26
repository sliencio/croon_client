part of '../main.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key, required this.state});
  final ClientState state;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

enum _PlayerAction { settings, bookmarks }

class _PlayerPageState extends State<PlayerPage> {
  static const _immersiveSurface = Color(0xff14231f);
  bool _showLyrics = false;
  ClientState get s => widget.state;
  bool get _immersive {
    final size = MediaQuery.sizeOf(context);
    return size.width < 720 ||
        (!kIsWeb &&
            !DesktopWindow.instance.supported &&
            size.shortestSide < 600);
  }

  late final _position = ValueNotifier(s.player.position);
  late final Listenable _changes = Listenable.merge([s, _position]);
  late final StreamSubscription<Duration> _positions;
  ({int trackId, double fraction})? _scrub;

  @override
  void initState() {
    super.initState();
    _positions = s.positions.listen(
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

  void _queue(bool music) {
    if (music) {
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (sheet) => Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(sheet).bottom,
          ),
          child: FractionallySizedBox(
            heightFactor: .75,
            child: _MusicQueue(
              state: s,
              onSelect: (index) {
                Navigator.pop(sheet);
                if (index != s.trackIndex) {
                  unawaited(_run(() => s.selectTrack(index)));
                }
              },
            ),
          ),
        ),
      );
      return;
    }
    final track = s.currentTrack;
    final embedded = s.tracks.length == 1 && track != null
        ? s.loadEmbeddedChapters(track.id)
        : Future.value(const <EmbeddedChapter>[]);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: FutureBuilder<List<EmbeddedChapter>>(
          future: embedded,
          builder: (context, snapshot) => ListenableBuilder(
            listenable: s,
            builder: (context, _) {
              final chapters = track?.id == s.currentTrack?.id
                  ? snapshot.data ?? const <EmbeddedChapter>[]
                  : const <EmbeddedChapter>[];
              final work = s.currentWork;
              return Column(
                children: [
                  ListTile(
                    title: Text(
                      context.croonText(music ? "播放队列" : "章节目录"),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    trailing:
                        chapters.isNotEmpty && work != null && track != null
                        ? TrackCacheButton(state: s, work: work, track: track)
                        : null,
                  ),
                  Expanded(
                    child: chapters.isEmpty
                        ? _trackQueue(sheet)
                        : _embeddedQueue(sheet, track!.id, chapters),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _trackQueue(BuildContext sheet) => _PositionedChapterList(
    key: const ValueKey('tracks'),
    currentIndex: s.trackIndex,
    itemCount: s.tracks.length,
    itemBuilder: (context, i) {
      final track = s.tracks[i];
      final selected = i == s.trackIndex;
      final work = s.currentWork;
      return ListTile(
        leading: Icon(selected ? Icons.graphic_eq : Icons.play_arrow_rounded),
        title: Text(
          chapterLabel(context, trackNumber(track, i)),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        selected: selected,
        trailing: work != null && (!s.offline || s.cache.contains(track.id))
            ? TrackCacheButton(state: s, work: work, track: track)
            : null,
        onTap: () {
          Navigator.pop(sheet);
          if (!selected) unawaited(_run(() => s.selectTrack(i)));
        },
      );
    },
  );

  Widget _embeddedQueue(
    BuildContext sheet,
    int trackId,
    List<EmbeddedChapter> chapters,
  ) => ValueListenableBuilder<Duration>(
    valueListenable: _position,
    builder: (context, position, _) {
      final current = chapters.lastIndexWhere((item) => item.start <= position);
      return _PositionedChapterList(
        key: const ValueKey('embedded'),
        currentIndex: current,
        itemCount: chapters.length,
        itemBuilder: (context, index) {
          final chapter = chapters[index];
          return ListTile(
            leading: Icon(
              index == current ? Icons.graphic_eq : Icons.play_arrow_rounded,
            ),
            title: Text(chapterLabel(context, index + 1)),
            selected: index == current,
            trailing: Text(formatDuration(chapter.end - chapter.start)),
            onTap: () {
              Navigator.pop(sheet);
              unawaited(
                _run(() async {
                  if (s.currentTrack?.id != trackId) return;
                  if (s.playbackEnded) {
                    await s.startTrack(
                      s.trackIndex,
                      resume: chapter.start,
                      saveOld: false,
                    );
                  } else {
                    await s.seekTo(chapter.start);
                    await s.saveProgress();
                  }
                }),
              );
            },
          );
        },
      );
    },
  );

  Future<void> _sleep(bool music) async {
    final selection = await showModalBottomSheet<({int count, bool chapters})>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _SleepOptions(
        allowChapters: !music,
        remainingChapters: s.sleepChapters,
        active: s.sleepUntil != null || s.sleepChapters != null,
      ),
    );
    if (!mounted || selection == null) return;
    if (selection.chapters) {
      s.setChapterSleepTimer(selection.count);
    } else {
      s.setSleepTimer(
        selection.count == 0 ? null : Duration(minutes: selection.count),
      );
    }
  }

  Future<void> _playbackSettings() async {
    final work = s.currentWork;
    if (work == null || work.contentType != 'audiobook') return;
    final settings = await showDialog<_BookPlaybackSettings>(
      context: context,
      builder: (_) => _PlaybackSettingsDialog(
        initial: s.chapterSkips,
        rewind: s.rewindSeconds,
        forward: s.forwardSeconds,
      ),
    );
    if (mounted && settings != null) {
      await _run(() async {
        await s.setChapterSkips(
          work.id,
          settings.skips,
          rewind: settings.rewind,
          forward: settings.forward,
        );
      });
    }
  }

  void _history() {
    if (s.offline) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.croonText("离线时无法获取收听历史。"))),
      );
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => _HistoryPage(state: s)),
    );
  }

  Widget _speed() => Tooltip(
    message: context.croonText("播放倍速"),
    child: _playerTool(
      Icons.speed,
      '${s.bookSpeed}×',
      onTap: () => _run(_changeSpeed),
    ),
  );

  Future<void> _changeSpeed() async {
    var speed = s.bookSpeed;
    var sliderRevision = 0;
    final maximum = s.maxBookSpeed;
    final applied = await showDialog<double>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          scrollable: true,
          title: Text(context.croonText("播放倍速")),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Slider(
                value: speed.isFinite ? speed.clamp(.5, maximum) : .5,
                min: .5,
                max: maximum,
                label: '$speed×',
                onChanged: (value) => update(() {
                  speed = double.parse(value.toStringAsFixed(2));
                  sliderRevision++;
                }),
              ),
              TextFormField(
                // Recreate only after slider changes, not while editing.
                key: ValueKey(sliderRevision),
                initialValue: '$speed',
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: context.croonText("播放倍速"),
                  suffixText: '×',
                ),
                onChanged: (value) => update(() {
                  speed =
                      double.tryParse(value.replaceAll(',', '.')) ?? double.nan;
                }),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.croonText("取消")),
            ),
            FilledButton(
              onPressed: speed.isFinite && speed >= .5 && speed <= 16
                  ? () => Navigator.pop(context, speed)
                  : null,
              child: Text(context.croonText("保存")),
            ),
          ],
        ),
      ),
    );
    if (applied != null && mounted) await s.setBookSpeed(applied);
  }

  Widget _playerTool(
    IconData icon,
    String label, {
    VoidCallback? onTap,
    bool? selected,
    Widget? detail,
  }) {
    final body = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: _immersive ? Colors.white : context.colors.primary),
          const SizedBox(height: 4),
          Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: _immersive ? Colors.white70 : context.colors.onSurface,
              fontSize: 12,
            ),
          ),
          if (detail != null) ...[const SizedBox(height: 3), detail],
        ],
      ),
    );
    if (onTap == null) return body;
    final radius = BorderRadius.circular(12);
    return Semantics(
      selected: selected,
      child: Material(
        color: selected == true
            ? (_immersive
                  ? Colors.white.withValues(alpha: .16)
                  : context.colors.secondaryContainer)
            : Colors.transparent,
        borderRadius: radius,
        child: InkWell(onTap: onTap, borderRadius: radius, child: body),
      ),
    );
  }

  Widget _tools(bool music) {
    final sleep = s.sleepChapters;
    final deadline = s.sleepUntil;
    final timerActive = deadline != null || sleep != null;
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 4,
      children: [
        if (music) ...[
          _playerTool(
            [Icons.repeat, Icons.repeat_one, Icons.shuffle][s.playbackMode],
            context.croonText(["顺序播放", "单曲循环", "随机播放"][s.playbackMode]),
            onTap: s.cyclePlaybackMode,
          ),
          _playerTool(
            Icons.lyrics_outlined,
            context.croonText("歌词"),
            selected: _showLyrics,
            onTap: () => setState(() => _showLyrics = !_showLyrics),
          ),
        ] else
          _speed(),
        _VolumeControl(
          state: s,
          buttonBuilder: (icon, toggle) =>
              _playerTool(icon, context.croonText("音量"), onTap: toggle),
        ),
        _playerTool(
          timerActive ? Icons.bedtime : Icons.bedtime_outlined,
          context.croonText(timerActive ? "已定时" : "定时关闭"),
          selected: timerActive,
          onTap: () => _sleep(music),
          detail: deadline != null
              ? _SleepCountdown(deadline: deadline, color: _sleepDetailColor)
              : sleep != null
              ? Text(
                  context.croonText("还剩 {0} 章", [sleep]),
                  style: TextStyle(color: _sleepDetailColor, fontSize: 11),
                )
              : null,
        ),
        if (!_immersive)
          _playerTool(
            Icons.format_list_bulleted,
            context.croonText(music ? "播放队列" : "章节目录"),
            onTap: () => _queue(music),
          ),
        if (!music)
          _playerTool(
            Icons.history,
            context.croonText("收听历史"),
            onTap: _history,
          ),
      ],
    );
  }

  /// 打开当前作品的书签页，可在里面编辑书签内容。
  void _openBookmarks() {
    final work = s.currentWork;
    if (work == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BookmarksPage(state: s, work: work),
      ),
    );
  }

  Color get _sleepDetailColor =>
      _immersive ? Colors.white70 : context.colors.onSecondaryContainer;

  Widget _timeline(
    Track? track,
    Duration duration,
    bool music,
    Color foreground,
  ) {
    final total = duration.inMilliseconds;
    final id = track?.id;
    final changing = s.opening || s.switchingTrack;
    final current = changing ? Duration.zero : _position.value;
    final scrub = _scrub;
    final value = !changing && scrub != null && scrub.trackId == id
        ? scrub.fraction
        : total > 0
        ? (current.inMilliseconds / total).clamp(0.0, 1.0)
        : 0.0;
    final elapsed = Text(
      formatDuration(
        total > 0 ? Duration(milliseconds: (total * value).round()) : current,
      ),
    );
    final remaining = Text(formatDuration(duration));
    return Column(
      children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackShape: const RoundedRectSliderTrackShape(),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            overlayShape: SliderComponentShape.noOverlay,
            activeTrackColor: foreground,
            inactiveTrackColor: foreground.withValues(alpha: .24),
            thumbColor: foreground,
          ),
          child: Slider(
            key: ValueKey(id),
            value: value,
            onChanged: changing || id == null || total <= 0
                ? null
                : (value) =>
                      setState(() => _scrub = (trackId: id, fraction: value)),
            onChangeEnd: (value) {
              setState(() => _scrub = null);
              if (changing || id != s.currentTrack?.id || total <= 0) return;
              unawaited(
                _run(() async {
                  await s.seekTo(
                    Duration(milliseconds: (total * value).round()),
                  );
                  await s.saveProgress();
                }),
              );
            },
          ),
        ),
        Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: [
              if (!music) _seekButton(s.rewindSeconds, false, total),
              if (!music) const SizedBox(width: 6),
              elapsed,
              const Spacer(),
              remaining,
              if (!music) const SizedBox(width: 6),
              if (!music) _seekButton(s.forwardSeconds, true, total),
            ],
          ),
        ),
      ],
    );
  }

  Widget _seekButton(int seconds, bool forward, int total) {
    final icon = switch ((forward, seconds)) {
      (false, 5) => Icons.replay_5,
      (false, 10) => Icons.replay_10,
      (false, 30) => Icons.replay_30,
      (true, 5) => Icons.forward_5,
      (true, 10) => Icons.forward_10,
      (true, 30) => Icons.forward_30,
      _ => Icons.replay,
    };
    return IconButton(
      color: Colors.white,
      disabledColor: Colors.white38,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(width: 32, height: 40),
      tooltip: context.croonText(forward ? "前进 {0} 秒" : "后退 {0} 秒", [seconds]),
      onPressed: total <= 0 || s.opening || s.switchingTrack
          ? null
          : () => _run(() async {
              final delta = (forward ? seconds : -seconds) * 1000;
              final offset = (s.player.position.inMilliseconds + delta).clamp(
                0,
                total,
              );
              await s.seekTo(Duration(milliseconds: offset));
              await s.saveProgress();
            }),
      icon: seconds == 5 || seconds == 10 || seconds == 30
          ? Icon(icon)
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Transform.flip(flipX: forward, child: Icon(icon, size: 18)),
                Text(
                  '$seconds',
                  style: TextStyle(
                    fontSize: 10,
                    color: total > 0 ? Colors.white : Colors.white38,
                  ),
                ),
              ],
            ),
    );
  }

  Widget _transport(bool music, Track? track, Color foreground) {
    final loading = s.loadingPlayback;
    final playing =
        (s.player.playing || s.waitingForPlayback) && !s.playbackEnded;
    final immersive = _immersive;
    final previous = IconButton(
      tooltip: context.croonText(music ? "上一首" : "上一章"),
      color: foreground,
      disabledColor: foreground.withValues(alpha: .38),
      onPressed: !s.opening && s.canSkipTrack(-1)
          ? () => _run(() => s.skipTrack(-1))
          : null,
      icon: const Icon(Icons.skip_previous_rounded),
      iconSize: 29,
    );
    final toggle = SizedBox.square(
      dimension: immersive ? 50 : 68,
      child: IconButton(
        color: foreground,
        disabledColor: foreground.withValues(alpha: .38),
        tooltip: context.croonText(
          loading
              ? "正在加载…"
              : playing
              ? "暂停"
              : "播放",
        ),
        onPressed: track == null || loading
            ? null
            : () => _run(s.togglePlayback),
        icon: loading
            ? ProgressIndicatorTheme(
                data: ProgressIndicatorThemeData(color: foreground),
                child: const _PlaybackSpinner(),
              )
            : Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
        iconSize: immersive ? 33 : 42,
      ),
    );
    final next = IconButton(
      tooltip: context.croonText(music ? "下一首" : "下一章"),
      color: foreground,
      disabledColor: foreground.withValues(alpha: .38),
      onPressed: !s.opening && s.canSkipTrack(1)
          ? () => _run(() => s.skipTrack(1))
          : null,
      icon: const Icon(Icons.skip_next_rounded),
      iconSize: 29,
    );

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        if (immersive) const Spacer(),
        for (final button in [previous, toggle, next])
          if (immersive) Expanded(child: Center(child: button)) else button,
        if (immersive)
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: IconButton(
                tooltip: context.croonText(music ? "播放队列" : "章节目录"),
                color: Colors.white,
                icon: const Icon(Icons.format_list_bulleted_rounded),
                onPressed: s.opening ? null : () => _queue(music),
              ),
            ),
          ),
      ],
    );
  }

  Widget _controls(Work work, Track? track, bool music) {
    final details = s.opening
        ? [
            work.author,
            if (music) work.title,
          ].where((value) => value.isNotEmpty).join(' · ')
        : music
        ? s.musicCaption
        : s.currentChapterLabel(context);
    final immersive = _immersive;
    final alignment = immersive ? TextAlign.start : TextAlign.center;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: immersive
          ? CrossAxisAlignment.stretch
          : CrossAxisAlignment.center,
      children: [
        Text(
          music ? track?.title ?? work.title : work.displayTitle,
          textAlign: alignment,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w800,
            color: immersive ? Colors.white : null,
          ),
        ),
        if (details.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              details,
              textAlign: alignment,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: immersive
                    ? Colors.white70
                    : context.colors.onSurfaceVariant,
              ),
            ),
          ),
        if (s.waitingForPlayback)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              context.croonText("正在重新连接…"),
              textAlign: TextAlign.center,
            ),
          ),
        if (s.strmPlaybackRoute case final route? when !s.loadingPlayback)
          Text(
            'STRM · ${context.croonText(switch (route) {
              StrmPlaybackRoute.cached => "本地缓存",
              StrmPlaybackRoute.direct => "音源直连",
              StrmPlaybackRoute.relay => "服务端转发",
              StrmPlaybackRoute.transcode => "服务端转码",
            })}',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: immersive
                  ? Colors.white70
                  : context.colors.onSurfaceVariant,
            ),
          ),
        if (s.playbackIssue case final issue?)
          Text(
            issue,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: immersive ? const Color(0xffffb4ab) : context.colors.error,
            ),
          ),
        const SizedBox(height: 8),
        if (!s.opening) _tools(music),
      ],
    );
  }

  Widget _artwork(
    Work work,
    Track? track,
    double width,
    double height,
    bool music,
  ) => SizedBox(
    width: width,
    height: height,
    child: Stack(
      fit: StackFit.expand,
      children: [
        WorkCover(
          api: s.api,
          work: work,
          size: width,
          offline: s.offline,
          trackCoverId: music ? s.displayedCoverId : null,
          coverHash: music ? s.displayedCoverHash : null,
        ),
        if (music && _showLyrics) ...[
          _lyricsGlass(borderRadius: BorderRadius.circular(10)),
          _lyricsView(track),
        ],
      ],
    ),
  );

  Widget _lyricsGlass({BorderRadius borderRadius = BorderRadius.zero}) =>
      IgnorePointer(
        child: ClipRRect(
          borderRadius: borderRadius,
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x4014231f), Color(0x9914231f)],
                ),
              ),
            ),
          ),
        ),
      );

  Widget _lyricsView(Track? track) => Theme(
    data: Theme.of(context).copyWith(
      colorScheme: context.colors.copyWith(
        primary: const Color(0xffb1e1cc),
        onSurfaceVariant: Colors.white70,
      ),
    ),
    child: LyricsView(
      key: ValueKey(track?.id),
      lyrics: s.displayedLyrics,
      position: s.opening || s.switchingTrack ? Duration.zero : _position.value,
      onSeek: (duration) {
        if (!s.opening && !s.switchingTrack) _run(() => s.seekTo(duration));
      },
    ),
  );

  Widget _immersiveBody(Work work, Track? track, bool music) => LayoutBuilder(
    key: const ValueKey('immersive-player'),
    builder: (context, constraints) {
      final height = constraints.maxHeight;
      final showLyrics = music && _showLyrics;
      final controls = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: SingleChildScrollView(
          reverse: true,
          child: _controls(work, track, music),
        ),
      );
      return Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: showLyrics
                ? height
                : min(constraints.maxWidth * 1.24, height * .91),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ExcludeSemantics(
                  child: WorkCover(
                    api: s.api,
                    work: work,
                    size: constraints.maxWidth,
                    offline: s.offline,
                    trackCoverId: music ? s.displayedCoverId : null,
                    coverHash: music ? s.displayedCoverHash : null,
                    edgeToEdge: true,
                  ),
                ),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color(0x9906110e),
                        Color(0x0006110e),
                        _immersiveSurface,
                      ],
                      stops: [0, .27, 1],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (showLyrics) _lyricsGlass(),
          SafeArea(
            bottom: false,
            child: Padding(
              padding: EdgeInsets.only(top: showLyrics ? 8 : 4, bottom: 4),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (showLyrics) ...[
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                        child: _lyricsView(track),
                      ),
                    ),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: height * .46),
                      child: controls,
                    ),
                  ] else
                    Flexible(child: controls),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _changes,
    builder: (context, _) {
      final work = s.openingWork ?? s.currentWork;
      if (work == null) {
        return Scaffold(
          body: Center(child: Text(context.croonText("没有播放中的作品"))),
        );
      }
      final track = s.opening ? s.openingTrack : s.currentTrack;
      final music = work.contentType == 'music';
      final immersive = _immersive;
      final page = Scaffold(
        extendBodyBehindAppBar: immersive,
        backgroundColor: immersive ? _immersiveSurface : null,
        appBar: AppBar(
          backgroundColor: immersive ? Colors.transparent : null,
          foregroundColor: immersive ? Colors.white : null,
          scrolledUnderElevation: immersive ? 0 : null,
          systemOverlayStyle: immersive ? SystemUiOverlayStyle.light : null,
          leading: immersive && Navigator.canPop(context)
              ? IconButton(
                  tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                  icon: const Icon(Icons.keyboard_arrow_down_rounded),
                  onPressed: () => Navigator.maybePop(context),
                )
              : null,
          title: immersive
              ? null
              : Text(context.croonText(music ? "正在播放" : "正在听书")),
          actions: [
            if (DesktopWindow.instance.supported)
              PopupMenuButton<DesktopWindowMode>(
                icon: const Icon(Icons.picture_in_picture_alt_outlined),
                onSelected: DesktopWindow.instance.setMode,
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: DesktopWindowMode.mini,
                    child: Text(context.croonText("小窗模式")),
                  ),
                  PopupMenuItem(
                    value: DesktopWindowMode.micro,
                    child: Text(context.croonText("小小窗模式")),
                  ),
                ],
              ),
            if (music && track != null)
              TrackCacheButton(state: s, work: work, track: track)
            else if (!music)
              PopupMenuButton<_PlayerAction>(
                tooltip: context.croonText("更多"),
                icon: const Icon(Icons.more_vert),
                onSelected: (action) {
                  switch (action) {
                    case _PlayerAction.settings:
                      _playbackSettings();
                    case _PlayerAction.bookmarks:
                      _openBookmarks();
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: _PlayerAction.settings,
                    child: Text(context.croonText("播放设置")),
                  ),
                  PopupMenuItem(
                    value: _PlayerAction.bookmarks,
                    child: Text(context.croonText("书签")),
                  ),
                ],
              ),
          ],
        ),
        bottomNavigationBar: ColoredBox(
          // 沉浸式布局整页是深色底，播放条跟着深色；普通布局跟页面主题一致。
          color: immersive
              ? _immersiveSurface
              : Theme.of(context).colorScheme.surfaceContainerLow,
          child: DefaultTextStyle.merge(
            style: TextStyle(
              color: immersive
                  ? Colors.white
                  : Theme.of(context).colorScheme.onSurface,
            ),
            child: SafeArea(
              minimum: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _timeline(
                          track,
                          (!s.opening && !s.switchingTrack
                                  ? s.player.duration
                                  : null) ??
                              Duration(milliseconds: track?.durationMs ?? 0),
                          music,
                          immersive
                              ? Colors.white
                              : Theme.of(context).colorScheme.onSurface,
                        ),
                        const SizedBox(height: 6),
                        _transport(
                          music,
                          track,
                          immersive
                              ? Colors.white
                              : Theme.of(context).colorScheme.onSurface,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        body: immersive
            ? _immersiveBody(work, track, music)
            : SafeArea(
                bottom: false,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 840),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        const inset = 24.0;
                        final width = constraints.maxWidth - inset * 2;
                        final height = constraints.maxHeight;
                        final availableHeight = (height - 28).clamp(
                          0.0,
                          double.infinity,
                        );
                        final artwork = min(
                          width * .42,
                          availableHeight.clamp(96.0, 330.0),
                        );
                        final controls = _controls(work, track, music);
                        final visual = _artwork(
                          work,
                          track,
                          artwork,
                          music && _showLyrics
                              ? availableHeight
                              : music
                              ? artwork
                              : artwork * 1.08,
                          music,
                        );
                        return SingleChildScrollView(
                          padding: EdgeInsets.fromLTRB(inset, 12, inset, 16),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: availableHeight,
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                visual,
                                const SizedBox(width: 32),
                                Expanded(child: controls),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
      );
      if (!immersive) return page;
      return Theme(
        data: Theme.of(context).copyWith(
          colorScheme: const ColorScheme.dark(
            primary: Color(0xffb1e1cc),
            onPrimary: Color(0xff14231f),
            surface: _immersiveSurface,
          ),
          textTheme: Theme.of(context).textTheme.apply(
            bodyColor: Colors.white,
            displayColor: Colors.white,
          ),
        ),
        child: page,
      );
    },
  );
}

typedef _BookPlaybackSettings = ({ChapterSkips skips, int rewind, int forward});

class _PositionedChapterList extends StatefulWidget {
  const _PositionedChapterList({
    super.key,
    required this.currentIndex,
    required this.itemCount,
    required this.itemBuilder,
  });

  final int currentIndex, itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<_PositionedChapterList> createState() => _PositionedChapterListState();
}

class _PositionedChapterListState extends State<_PositionedChapterList> {
  double get _rowExtent =>
      max(64, MediaQuery.textScalerOf(context).scale(32) + 24);
  late final _scroll = ScrollController(
    initialScrollOffset: max(0, widget.currentIndex) * _rowExtent,
    keepScrollOffset: false,
  );

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListView.builder(
    controller: _scroll,
    itemExtent: _rowExtent,
    itemCount: widget.itemCount,
    itemBuilder: widget.itemBuilder,
  );
}

class _PlaybackSettingsDialog extends StatefulWidget {
  const _PlaybackSettingsDialog({
    required this.initial,
    required this.rewind,
    required this.forward,
  });
  final ChapterSkips initial;
  final int rewind, forward;

  @override
  State<_PlaybackSettingsDialog> createState() =>
      _PlaybackSettingsDialogState();
}

class _PlaybackSettingsDialogState extends State<_PlaybackSettingsDialog> {
  late int intro = widget.initial.intro;
  late int outro = widget.initial.outro;
  late int rewind = widget.rewind;
  late int forward = widget.forward;

  @override
  Widget build(BuildContext context) {
    Widget field(String label, int value, ValueChanged<String> change) =>
        TextFormField(
          initialValue: value.toString(),
          keyboardType: TextInputType.number,
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(4),
          ],
          decoration: InputDecoration(labelText: context.croonText(label)),
          onChanged: change,
        );

    return AlertDialog(
      scrollable: true,
      title: Text(context.croonText("播放设置")),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          field("跳过片头（秒）", intro, (value) => intro = int.tryParse(value) ?? 0),
          const SizedBox(height: 12),
          field("跳过片尾（秒）", outro, (value) => outro = int.tryParse(value) ?? 0),
          const SizedBox(height: 12),
          field(
            "默认后退（秒）",
            rewind,
            (value) => setState(() => rewind = int.tryParse(value) ?? 0),
          ),
          const SizedBox(height: 12),
          field(
            "默认前进（秒）",
            forward,
            (value) => setState(() => forward = int.tryParse(value) ?? 0),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.croonText("取消")),
        ),
        FilledButton(
          onPressed: rewind < 1 || forward < 1
              ? null
              : () => Navigator.pop(context, (
                  skips: ChapterSkips(intro: intro, outro: outro),
                  rewind: rewind,
                  forward: forward,
                )),
          child: Text(context.croonText("保存")),
        ),
      ],
    );
  }
}

class _SleepCountdown extends StatefulWidget {
  const _SleepCountdown({required this.deadline, required this.color});

  final DateTime deadline;
  final Color color;

  @override
  State<_SleepCountdown> createState() => _SleepCountdownState();
}

class _SleepCountdownState extends State<_SleepCountdown> {
  Timer? _tick;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onHide: () => _tick?.cancel(),
      onShow: () {
        setState(_startTick);
      },
    );
    _startTick();
  }

  void _startTick() {
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.deadline.difference(DateTime.now());
    final rounded = Duration(seconds: (remaining.inMilliseconds / 1000).ceil());
    return Text(
      formatDuration(rounded),
      style: TextStyle(color: widget.color, fontSize: 11),
    );
  }
}

class _SleepOptions extends StatefulWidget {
  const _SleepOptions({
    required this.allowChapters,
    required this.remainingChapters,
    required this.active,
  });
  final bool allowChapters, active;
  final int? remainingChapters;

  @override
  State<_SleepOptions> createState() => _SleepOptionsState();
}

class _SleepOptionsState extends State<_SleepOptions> {
  late bool _chapters =
      widget.allowChapters && widget.remainingChapters != null;
  int? _custom;
  final _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _select(int count) =>
      Navigator.pop(context, (count: count, chapters: count > 0 && _chapters));

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        24,
        4,
        24,
        20 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            context.croonText("定时关闭"),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          if (widget.allowChapters) ...[
            const SizedBox(height: 12),
            SegmentedButton<bool>(
              segments: [
                ButtonSegment(
                  value: false,
                  label: Text(context.croonText("按分钟")),
                ),
                ButtonSegment(
                  value: true,
                  label: Text(context.croonText("按章节")),
                ),
              ],
              selected: {_chapters},
              onSelectionChanged: (value) => setState(() {
                _chapters = value.single;
                _input.clear();
                _custom = null;
              }),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final count in (_chapters ? [1, 2, 3, 4] : [15, 30, 45, 60]))
                OutlinedButton(
                  onPressed: () => _select(count),
                  child: Text(
                    _chapters && count == 1
                        ? context.croonText("播完本章")
                        : context.croonText(
                            _chapters ? "播完 {0} 章" : "{0} 分钟后",
                            [count],
                          ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(3),
                  ],
                  decoration: InputDecoration(
                    labelText: context.croonText(
                      _chapters ? "自定义章节数" : "自定义分钟数",
                    ),
                  ),
                  onChanged: (value) =>
                      setState(() => _custom = int.tryParse(value)),
                  onSubmitted: (_) {
                    if ((_custom ?? 0) > 0) _select(_custom!);
                  },
                ),
              ),
              const SizedBox(width: 12),
              FilledButton(
                onPressed: (_custom ?? 0) > 0 ? () => _select(_custom!) : null,
                child: Text(context.croonText("设置")),
              ),
            ],
          ),
          if (widget.active)
            TextButton.icon(
              onPressed: () => _select(0),
              icon: const Icon(Icons.close_rounded),
              label: Text(context.croonText("取消定时")),
            ),
        ],
      ),
    ),
  );
}

class _MusicQueue extends StatefulWidget {
  const _MusicQueue({required this.state, required this.onSelect});

  final ClientState state;
  final ValueChanged<int> onSelect;

  @override
  State<_MusicQueue> createState() => _MusicQueueState();
}

class _MusicQueueState extends State<_MusicQueue> {
  final _scroll = ScrollController();
  var _search = '';
  var _itemExtent = 60.0;
  late int _current = widget.state.trackIndex;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onPlaybackChanged);
    _revealCurrent();
  }

  @override
  void dispose() {
    widget.state.removeListener(_onPlaybackChanged);
    _scroll.dispose();
    super.dispose();
  }

  void _onPlaybackChanged() {
    final index = widget.state.trackIndex;
    if (_current == index) return;
    _current = index;
    if (_search.isEmpty) _revealCurrent();
  }

  void _revealCurrent() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_scroll.hasClients ||
          _search.isNotEmpty ||
          _current < 0) {
        return;
      }
      final position = _scroll.position;
      final center =
          _itemExtent * (_current + .5) - position.viewportDimension / 2;
      _scroll.jumpTo(center.clamp(0.0, position.maxScrollExtent));
    });
  }

  @override
  Widget build(BuildContext context) {
    _itemExtent = max(60, MediaQuery.textScalerOf(context).scale(32) + 20);
    final state = widget.state;
    return SafeArea(
      child: Column(
        children: [
          ListTile(
            title: Text(
              context.croonText("播放队列"),
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              decoration: InputDecoration(
                hintText: context.croonText("搜索队列"),
                prefixIcon: const Icon(Icons.search),
                isDense: true,
              ),
              onChanged: (value) {
                setState(() => _search = value.trim().toLowerCase());
                if (_search.isEmpty) {
                  _revealCurrent();
                } else if (_scroll.hasClients) {
                  _scroll.jumpTo(0);
                }
              },
            ),
          ),
          Expanded(
            child: ListenableBuilder(
              listenable: state,
              builder: (context, _) {
                final tracks = state.tracks;
                final search = MediaSearch(_search);
                final matches = [
                  for (final (index, track) in tracks.indexed)
                    if (search.matches(state.queueSearchText(track)))
                      index,
                ];
                if (matches.isEmpty) {
                  return Center(child: Text(context.croonText("没有匹配结果")));
                }
                return ListView.builder(
                  controller: _scroll,
                  itemCount: matches.length,
                  itemExtent: _itemExtent,
                  itemBuilder: (context, i) {
                    final index = matches[i];
                    final selected = index == state.trackIndex;
                    return ListTile(
                      leading: Icon(
                        selected ? Icons.graphic_eq : Icons.play_arrow_rounded,
                      ),
                      selected: selected,
                      title: Text(
                        tracks[index].title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => widget.onSelect(index),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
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
