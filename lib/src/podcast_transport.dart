part of '../main.dart';

class _PodcastTransport extends StatefulWidget {
  const _PodcastTransport({
    required this.playback,
    this.compact = false,
    this.onOpen,
  });

  final PodcastPlayback playback;
  final bool compact;
  final VoidCallback? onOpen;

  @override
  State<_PodcastTransport> createState() => _PodcastTransportState();
}

class _PodcastTransportState extends State<_PodcastTransport> {
  PodcastPlayback get playback => widget.playback;
  double? _dragPosition;
  int? _dragEpisode;
  int _pendingSeek = 0;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: playback,
    builder: (context, _) {
      final episode = playback.episode;
      if (episode == null) return const SizedBox.shrink();
      return StreamBuilder<Duration>(
        stream: playback.player.positionStream,
        builder: (context, _) {
          final theme = Theme.of(context);
          final colors = theme.colorScheme;
          final title = _podcastTitle(episode);
          final feed = _podcastFeedTitle(episode);
          final duration = playback.ready
              ? playback.player.duration ?? Duration.zero
              : Duration.zero;
          final position = playback.ready
              ? playback.player.position
              : Duration.zero;
          final close = IconButton(
            tooltip: context.croonText("关闭"),
            onPressed: playback.close,
            icon: const Icon(Icons.close_rounded),
          );
          if (widget.compact) {
            return Material(
              color: colors.surfaceContainerHigh,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (playback.loading || playback.buffering)
                    const LinearProgressIndicator(minHeight: 2)
                  else if (duration > Duration.zero)
                    LinearProgressIndicator(
                      minHeight: 2,
                      value: (position.inMilliseconds / duration.inMilliseconds)
                          .clamp(0, 1),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: ListTile(
                          leading: const _PodcastMark(size: 42),
                          title: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            playback.error == null
                                ? feed
                                : context.croonText("无法播放：{0}", [
                                    playback.error,
                                  ]),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          horizontalTitleGap: 10,
                          trailing: widget.onOpen == null
                              ? null
                              : const Icon(
                                  Icons.keyboard_arrow_up_rounded,
                                  size: 20,
                                ),
                          onTap: widget.onOpen,
                        ),
                      ),
                      _playButton(context),
                      close,
                      const SizedBox(width: 4),
                    ],
                  ),
                ],
              ),
            );
          }

          final maximum = duration.inMilliseconds.toDouble();
          final episodeId = playback.episodeId;
          final displayed =
              (_dragEpisode == episodeId
                      ? _dragPosition ?? position.inMilliseconds.toDouble()
                      : position.inMilliseconds.toDouble())
                  .clamp(0.0, maximum);
          final canSeek = maximum > 0 && !playback.loading;
          return Material(
            color: colors.surfaceContainer,
            borderRadius: BorderRadius.circular(18),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          context.croonText("正在播放"),
                          style: theme.textTheme.labelLarge,
                        ),
                      ),
                      if (widget.onOpen != null)
                        IconButton(
                          tooltip: context.croonText("收起"),
                          onPressed: widget.onOpen,
                          icon: const Icon(Icons.expand_more),
                        ),
                      close,
                    ],
                  ),
                  Row(
                    children: [
                      const _PodcastMark(size: 50),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: theme.textTheme.titleMedium,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (feed.isNotEmpty)
                              Text(
                                feed,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (playback.error case final error?)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        context.croonText("无法播放：{0}", [error]),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: colors.error),
                      ),
                    ),
                  if (playback.loading || playback.buffering)
                    const LinearProgressIndicator(minHeight: 2),
                  Slider(
                    max: canSeek ? maximum : 1,
                    value: canSeek ? displayed : 0,
                    semanticFormatterCallback: (value) =>
                        formatDuration(Duration(milliseconds: value.round())),
                    onChangeStart: canSeek ? (_) => _pendingSeek++ : null,
                    onChanged: canSeek
                        ? (value) => setState(() {
                            _dragEpisode = episodeId;
                            _dragPosition = value;
                          })
                        : null,
                    onChangeEnd: canSeek
                        ? (value) async {
                            final request = ++_pendingSeek;
                            try {
                              if (playback.episodeId == episodeId) {
                                await playback.seek(
                                  Duration(milliseconds: value.round()),
                                );
                              }
                            } finally {
                              if (mounted && _pendingSeek == request) {
                                setState(() => _dragPosition = null);
                              }
                            }
                          }
                        : null,
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        formatDuration(
                          Duration(milliseconds: displayed.round()),
                        ),
                      ),
                      Text(maximum > 0 ? formatDuration(duration) : '–:––'),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    alignment: WrapAlignment.center,
                    spacing: 2,
                    children: [
                      IconButton(
                        tooltip: context.croonText("后退 {0} 秒", [10]),
                        onPressed: canSeek
                            ? () => playback.seek(
                                playback.player.position -
                                    const Duration(seconds: 10),
                              )
                            : null,
                        icon: const Icon(Icons.replay_10),
                      ),
                      _playButton(context),
                      IconButton(
                        tooltip: context.croonText("前进 {0} 秒", [30]),
                        onPressed: canSeek
                            ? () => playback.seek(
                                playback.player.position +
                                    const Duration(seconds: 30),
                              )
                            : null,
                        icon: const Icon(Icons.forward_30),
                      ),
                      PopupMenuButton<double>(
                        tooltip: context.croonText("播放倍速"),
                        enabled: playback.ready && !playback.loading,
                        onSelected: playback.setSpeed,
                        itemBuilder: (context) => [
                          for (final speed in [0.75, 1.0, 1.25, 1.5, 1.75, 2.0])
                            CheckedPopupMenuItem(
                              value: speed,
                              checked: playback.speed == speed,
                              child: Text(_speedLabel(speed)),
                            ),
                        ],
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 13,
                          ),
                          child: Text(_speedLabel(playback.speed)),
                        ),
                      ),
                      if (playback.hasNext)
                        IconButton(
                          tooltip: context.croonText("下一集"),
                          onPressed: playback.loading ? null : playback.next,
                          icon: const Icon(Icons.skip_next_rounded),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );

  Widget _playButton(BuildContext context) {
    final loading = playback.loading || playback.buffering;
    final playing = playback.player.playing && playback.ready;
    final retry = playback.error != null;
    return IconButton.filled(
      tooltip: context.croonText(
        loading
            ? "正在加载…"
            : retry
            ? "重试"
            : playing
            ? "暂停"
            : "播放",
      ),
      onPressed: loading
          ? null
          : retry
          ? playback.retry
          : playback.ready
          ? playback.toggle
          : null,
      iconSize: widget.compact ? 24 : 32,
      icon: loading
          ? const _PlaybackSpinner()
          : Icon(
              retry
                  ? Icons.refresh
                  : playing
                  ? Icons.pause_rounded
                  : Icons.play_arrow_rounded,
            ),
    );
  }

  String _speedLabel(double speed) =>
      '${speed % 1 == 0 ? speed.toInt() : speed}×';
}
