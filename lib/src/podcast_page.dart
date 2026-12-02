part of '../main.dart';

class _PodcastsPage extends StatefulWidget {
  const _PodcastsPage({required this.state, required this.navigation});
  final ClientState state;
  final Widget navigation;

  @override
  State<_PodcastsPage> createState() => _PodcastsPageState();
}

class _PodcastsPageState extends State<_PodcastsPage> {
  CroonApi get api => widget.state.api;
  AudioCache get cache => widget.state.podcastCache;
  bool get offline => widget.state.offline;
  List<Map<String, dynamic>> _feeds = [], _episodes = [], _continuing = [];
  int _feed = 0, _offset = 0;
  static const _queue = -1, _downloads = -2, _limit = 30;
  final _scroll = ScrollController();
  bool _busy = false, _playerExpanded = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_run(_reload));
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    if (offline) {
      await cache.ready;
      return;
    }
    final endpoint = switch (_feed) {
      _queue => '/podcast-queue',
      0 || _downloads => '/podcasts/episodes',
      _ => '/podcasts/$_feed/episodes',
    };
    final results = await Future.wait([
      api.list('/podcasts', 'feeds'),
      if (_feed != _downloads)
        api.list(
          endpoint,
          'episodes',
          query: {'limit': '$_limit', 'offset': '$_offset'},
        )
      else
        Future.value(<Map<String, dynamic>>[]),
      if (_feed == 0 && _offset == 0)
        api.list(
          '/podcasts/episodes',
          'episodes',
          query: {'view': 'continue', 'limit': '5'},
        )
      else
        Future.value(<Map<String, dynamic>>[]),
    ]);
    if (!mounted) return;
    setState(() {
      _feeds = results[0];
      _episodes = results[1];
      _continuing = results[2];
    });
  }

  List<Map<String, dynamic>> get _localEpisodes => [
    for (final entry in cache.entries)
      {
        'id': entry.track.id,
        'title': entry.track.title,
        'feed_id': entry.work.id,
        'feed_title': entry.work.title,
        'offset_seconds':
            (cache.localPosition(entry.track.id)?.offsetMs ?? 0) ~/ 1000,
        'finished': cache.localPosition(entry.track.id)?.finished ?? false,
      },
  ];

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _select(int feed, int offset) => _run(() async {
    if (_feed != feed || _offset != offset) {
      _episodes = [];
      _continuing = [];
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }
    _feed = feed;
    _offset = offset;
    await _reload();
  });

  Future<void> _subscribe() async {
    final result = await showDialog<String>(
      context: context,
      builder: (context) => const _PodcastFeedDialog(),
    );
    if (result == null || !mounted) return;
    await _run(() async {
      final response = await api.request(
        'POST',
        '/podcasts',
        body: {'url': result},
        timeout: const Duration(seconds: 40),
      );
      _feed = (response as Map?)?['id'] as int? ?? 0;
      _offset = 0;
      await _reload();
    });
  }

  Future<void> _configure(Map<String, dynamic> feed) async {
    final settings = await showDialog<Map<String, int>>(
      context: context,
      builder: (context) => _PodcastSettingsDialog(feed: feed),
    );
    if (settings == null || !mounted) return;
    await _run(() async {
      await api.request('PUT', '/podcasts/$_feed/settings', body: settings);
      await _reload();
    });
  }

  Future<void> _unsubscribe() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.croonText("取消订阅并删除已下载节目？")),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.croonText("取消")),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.croonText("取消订阅")),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    await _run(() async {
      final feed = _feed;
      await api.request('DELETE', '/podcasts/$feed');
      final playback = widget.state.currentPodcastPlayback;
      if (playback?.episode?['feed_id'] == feed) await playback?.close();
      for (final episode in _episodes) {
        if (episode['feed_id'] == feed) cache.cancel(episode['id'] as int);
      }
      for (final entry in cache.entries.where(
        (entry) => entry.work.id == feed,
      )) {
        await cache.remove(entry.track.id);
      }
      _feed = _offset = 0;
      await _reload();
    });
  }

  Future<void> _play(Map<String, dynamic> episode) {
    final start = _episodes.indexOf(episode);
    final queue = _feed == _queue && start >= 0 && !offline
        ? _episodes.skip(start).toList()
        : [episode];
    return widget.state.podcastPlayback.play(queue);
  }

  Widget _episode(Map<String, dynamic> episode, {bool continuing = false}) {
    final id = episode['id'] as int;
    final path = '/podcast-episodes/$id';
    final downloaded = cache.supported
        ? cache.contains(id)
        : episode['downloaded'] == true;
    final downloading = cache.downloading(id);
    final queued = (episode['queued_at'] as num? ?? 0) > 0;
    final playback = widget.state.currentPodcastPlayback;
    final active = playback?.episodeId == id;
    final playing = active && playback?.player.playing == true;
    final local = playback == null
        ? cache.localPosition(id)
        : playback.positionFor(episode);
    final finished = local?.finished ?? (episode['finished'] == true);
    final offset = finished
        ? 0
        : local != null
        ? local.offsetMs ~/ 1000
        : (episode['offset_seconds'] as int? ?? 0);
    final published = DateTime.tryParse(episode['published'] as String? ?? '');
    final subtitle = [
      if (_feed <= 0 || offline) _podcastFeedTitle(episode),
      if (playing)
        context.croonText("正在播放")
      else if (continuing && offset > 0)
        formatDuration(Duration(seconds: offset))
      else if (published != null)
        MaterialLocalizations.of(context).formatShortDate(published.toLocal()),
      if (downloaded) context.croonText("已下载"),
    ].where((part) => part.isNotEmpty).join(' · ');
    final colors = Theme.of(context).colorScheme;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
    );
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: active
          ? colors.secondaryContainer
          : continuing
          ? colors.surfaceContainer
          : colors.surfaceContainerLow,
      shape: shape,
      child: ListTile(
        shape: shape,
        contentPadding: const EdgeInsetsDirectional.only(start: 12, end: 4),
        title: Text(
          _podcastTitle(episode),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: subtitle.isEmpty
            ? null
            : Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        onTap: () => _play(episode),
        leading: _PodcastMark(
          size: 44,
          icon: playing ? Icons.equalizer : Icons.play_arrow_rounded,
        ),
        trailing: downloading
            ? IconButton(
                tooltip: context.croonText("取消"),
                onPressed: () => cache.cancel(id),
                icon: SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    value: cache.progressFor(id),
                  ),
                ),
              )
            : PopupMenuButton<String>(
                tooltip: context.croonText("更多"),
                enabled: !_busy,
                onSelected: (action) => _run(() async {
                  if (action == 'queue') {
                    await api.request('PATCH', path, body: {'queued': !queued});
                  } else if (cache.supported) {
                    if (downloaded) {
                      await cache.remove(id);
                    } else {
                      await cache.enqueue(
                        Work.fromJson({
                          'id': episode['feed_id'],
                          'source_id': episode['feed_id'],
                          'title': episode['feed_title'],
                          'content_type': 'podcast',
                        }),
                        Track.fromJson(episode),
                      );
                    }
                  } else {
                    await api.request(
                      downloaded ? 'DELETE' : 'POST',
                      '$path/download',
                      timeout: const Duration(minutes: 9),
                    );
                  }
                  await _reload();
                }),
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'download',
                    child: Text(context.croonText(downloaded ? "删除下载" : "下载")),
                  ),
                  if (!offline)
                    PopupMenuItem(
                      value: 'queue',
                      child: Text(context.croonText(queued ? "移出队列" : "加入队列")),
                    ),
                ],
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([cache, widget.state]),
    builder: (context, _) => _buildPage(context),
  );

  Widget _buildPage(BuildContext context) {
    final current = widget.state.currentPodcastPlayback;
    final playback = current?.episode == null ? null : current;
    return LayoutBuilder(
      builder: (context, constraints) {
        final sidePanel =
            playback != null &&
            !playback.loading &&
            constraints.maxWidth >= 740;
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          context.croonText(offline ? "离线缓存" : "媒体库"),
                          style: const TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      if (!offline)
                        Tooltip(
                          message: context.croonText("订阅"),
                          child: FilledButton.tonalIcon(
                            onPressed: _busy ? null : _subscribe,
                            icon: const Icon(Icons.add),
                            label: Text(context.croonText("订阅")),
                          ),
                        ),
                    ],
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: widget.navigation,
                  ),
                ],
              ),
            ),
            if (_busy) const LinearProgressIndicator(),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: sidePanel ? 1180 : 860),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: _episodeList(context)),
                      if (sidePanel)
                        SizedBox(
                          width: 320,
                          child: SingleChildScrollView(
                            padding: const EdgeInsetsDirectional.fromSTEB(
                              0,
                              16,
                              24,
                              24,
                            ),
                            child: _PodcastTransport(playback: playback),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (playback != null && !sidePanel)
              SafeArea(
                top: false,
                child: _playerExpanded && !playback.loading
                    ? ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: constraints.maxHeight * .65,
                        ),
                        child: SingleChildScrollView(
                          child: _PodcastTransport(
                            playback: playback,
                            onOpen: () =>
                                setState(() => _playerExpanded = false),
                          ),
                        ),
                      )
                    : _PodcastTransport(
                        playback: playback,
                        compact: true,
                        onOpen: () => setState(() => _playerExpanded = true),
                      ),
              ),
          ],
        );
      },
    );
  }

  Widget _episodeList(BuildContext context) {
    final feed = _feeds.where((item) => item['id'] == _feed).firstOrNull;
    final localList = offline || _feed == _downloads;
    final episodes = localList ? _localEpisodes : _episodes;
    final playback = widget.state.currentPodcastPlayback;
    final continuing = <Map<String, dynamic>>[];
    if (!offline && _feed == 0 && _offset == 0) {
      final entries = {
        if (playback != null)
          for (final episode in playback.recentEpisodes)
            if (_feeds.any((feed) => feed['id'] == episode['feed_id']))
              episode['id']: episode,
        for (final episode in _continuing) episode['id']: episode,
      };
      continuing.addAll(
        entries.values.where((episode) {
          final position = playback?.positionFor(episode);
          return position == null
              ? episode['finished'] != true &&
                    (episode['offset_seconds'] as int? ?? 0) > 0
              : !position.finished && position.offsetMs > 0;
        }),
      );
      DateTime playedAt(Map<String, dynamic> episode) =>
          playback?.positionFor(episode)?.touchedAt ??
          DateTime.tryParse(episode['played_at'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0);
      continuing.sort((a, b) => playedAt(b).compareTo(playedAt(a)));
    }
    final textTheme = Theme.of(context).textTheme;
    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
          sliver: SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!offline) ...[
                      _filters(context, feed),
                      const SizedBox(height: 18),
                    ],
                    if (_error != null || cache.error != null)
                      ListTile(
                        title: Text('${_error ?? cache.error}'),
                        trailing: TextButton(
                          onPressed: _busy
                              ? null
                              : () => _run(
                                  cache.canRetry ? cache.retry : _reload,
                                ),
                          child: Text(context.croonText("重试")),
                        ),
                      ),
                    if (feed != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: _feedHeader(feed),
                      ),
                    if (!localList && continuing.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(
                          context.croonText("继续收听"),
                          style: textTheme.titleMedium,
                        ),
                      ),
                      for (final episode in continuing.take(5))
                        _episode(episode, continuing: true),
                      const SizedBox(height: 12),
                      const Divider(),
                      const SizedBox(height: 12),
                    ],
                  ],
                ),
              ),
              SliverList.builder(
                itemCount: episodes.length,
                itemBuilder: (context, index) => _episode(episodes[index]),
              ),
              if (episodes.isEmpty && !_busy && _error == null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 36),
                    child: Center(
                      child: Text(
                        context.croonText(
                          _feed == _queue && !offline ? "队列为空" : "暂无节目",
                        ),
                      ),
                    ),
                  ),
                ),
              if (!localList && (_offset > 0 || episodes.length == _limit))
                SliverToBoxAdapter(
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    children: [
                      if (_offset > 0)
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () => _select(_feed, _offset - _limit),
                          child: Text(context.croonText("上一页")),
                        ),
                      if (episodes.length == _limit)
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () => _select(_feed, _offset + _limit),
                          child: Text(context.croonText("下一页")),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _filters(BuildContext context, Map<String, dynamic>? feed) {
    final colors = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final (value, label) in [
          (0, "最新节目"),
          (_queue, "播放队列"),
          if (cache.supported) (_downloads, "已下载"),
        ])
          ChoiceChip(
            label: Text(context.croonText(label)),
            selected: _feed == value,
            onSelected: _busy
                ? null
                : (selected) {
                    if (selected) _select(value, 0);
                  },
          ),
        if (_feeds.isNotEmpty)
          PopupMenuButton<int>(
            enabled: !_busy,
            tooltip: context.croonText("我的订阅"),
            onSelected: (value) => _select(value, 0),
            itemBuilder: (context) => [
              for (final item in _feeds)
                PopupMenuItem(
                  value: item['id'] as int,
                  child: Text(
                    item['title'] as String,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              height: 40,
              decoration: ShapeDecoration(
                color: feed == null ? null : colors.secondaryContainer,
                shape: StadiumBorder(
                  side: BorderSide(color: colors.outlineVariant),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.podcasts, size: 18),
                  const SizedBox(width: 6),
                  Text(context.croonText("我的订阅")),
                  const Icon(Icons.arrow_drop_down, size: 20),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _feedHeader(Map<String, dynamic> feed) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: const _PodcastMark(size: 44),
    title: Text(
      feed['title'] as String,
      style: Theme.of(context).textTheme.titleLarge,
    ),
    subtitle: (feed['last_error'] as String?)?.isNotEmpty == true
        ? Text(feed['last_error'] as String)
        : null,
    trailing: PopupMenuButton<String>(
      tooltip: context.croonText("更多"),
      enabled: !_busy,
      onSelected: (action) async {
        switch (action) {
          case 'refresh':
            await _run(() async {
              await api.request(
                'POST',
                '/podcasts/$_feed/refresh',
                timeout: const Duration(seconds: 40),
              );
              _offset = 0;
              await _reload();
            });
          case 'settings':
            await _configure(feed);
          case 'unsubscribe':
            await _unsubscribe();
        }
      },
      itemBuilder: (context) => [
        for (final (value, label) in [
          ('refresh', "刷新"),
          ('settings', "设置"),
          ('unsubscribe', "取消订阅"),
        ])
          PopupMenuItem(value: value, child: Text(context.croonText(label))),
      ],
    ),
  );
}

String _podcastTitle(Map<String, dynamic> episode) =>
    episode['title'] as String? ?? '';
String _podcastFeedTitle(Map<String, dynamic> episode) =>
    episode['feed_title'] as String? ?? '';

class _PodcastMark extends StatelessWidget {
  const _PodcastMark({required this.size, this.icon = Icons.podcasts});
  final double size;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: colors.primaryContainer,
        borderRadius: BorderRadius.circular(size * .26),
      ),
      child: Icon(icon, size: size * .55, color: colors.onPrimaryContainer),
    );
  }
}

class _PodcastFeedDialog extends StatefulWidget {
  const _PodcastFeedDialog();

  @override
  State<_PodcastFeedDialog> createState() => _PodcastFeedDialogState();
}

class _PodcastFeedDialogState extends State<_PodcastFeedDialog> {
  String _url = '';

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.croonText("订阅")),
    content: TextField(
      autofocus: true,
      keyboardType: TextInputType.url,
      decoration: InputDecoration(labelText: context.croonText("播客 RSS 地址")),
      onChanged: (value) => setState(() => _url = value.trim()),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.croonText("取消")),
      ),
      FilledButton(
        onPressed: _url.isEmpty ? null : () => Navigator.pop(context, _url),
        child: Text(context.croonText("订阅")),
      ),
    ],
  );
}

class _PodcastSettingsDialog extends StatefulWidget {
  const _PodcastSettingsDialog({required this.feed});
  final Map<String, dynamic> feed;

  @override
  State<_PodcastSettingsDialog> createState() => _PodcastSettingsDialogState();
}

class _PodcastSettingsDialogState extends State<_PodcastSettingsDialog> {
  late int? _interval = widget.feed['interval_minutes'] as int;
  late int? _keep = widget.feed['keep_count'] as int;

  @override
  Widget build(BuildContext context) {
    final valid =
        (_interval ?? -1) >= 0 &&
        _interval! <= 525600 &&
        (_keep ?? 0) >= 1 &&
        _keep! <= 100;
    return AlertDialog(
      title: Text(context.croonText("设置")),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextFormField(
            initialValue: '$_interval',
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: context.croonText("间隔（分钟，0 为停用）"),
            ),
            onChanged: (value) =>
                setState(() => _interval = int.tryParse(value)),
          ),
          TextFormField(
            initialValue: '$_keep',
            keyboardType: TextInputType.number,
            decoration: InputDecoration(labelText: context.croonText("保留下载数")),
            onChanged: (value) => setState(() => _keep = int.tryParse(value)),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.croonText("取消")),
        ),
        FilledButton(
          onPressed: valid
              ? () => Navigator.pop(context, {
                  'interval_minutes': _interval!,
                  'keep_count': _keep!,
                })
              : null,
          child: Text(context.croonText("保存")),
        ),
      ],
    );
  }
}
