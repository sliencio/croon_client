part of '../main.dart';

class _PodcastsPage extends StatefulWidget {
  const _PodcastsPage({required this.state});
  final ClientState state;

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
  bool _busy = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_run(_reload));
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

  Future<void> _play(Map<String, dynamic> episode) => _run(() async {
    await widget.state.pausePlayback();
    if (!mounted) return;
    final start = _episodes.indexOf(episode);
    final queue = _feed == _queue && start >= 0 && !offline
        ? _episodes.skip(start).toList()
        : [episode];
    final closed = Completer<void>();
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => _PodcastPlayer(
          state: widget.state,
          queue: queue,
          onClosed: closed.complete,
        ),
      ),
    );
    await closed.future;
    if (!mounted) return;
    await _reload();
  });

  Widget _episode(Map<String, dynamic> episode) {
    final id = episode['id'] as int;
    final path = '/podcast-episodes/$id';
    final downloaded = cache.supported
        ? cache.contains(id)
        : episode['downloaded'] == true;
    final downloading = cache.downloading(id);
    final queued = (episode['queued_at'] as num? ?? 0) > 0;
    final offset = episode['finished'] == true
        ? 0
        : (episode['offset_seconds'] as int? ?? 0);
    final subtitle = [
      if (episode['feed_title'] case final String name when name.isNotEmpty)
        name,
      if (offset > 0) formatDuration(Duration(seconds: offset)),
      if (downloaded && cache.supported) context.croonText("已下载"),
    ].join(' · ');
    return ListTile(
      title: Text(episode['title'] as String? ?? ''),
      subtitle: subtitle.isEmpty ? null : Text(subtitle),
      onTap: _busy ? null : () => _play(episode),
      leading: const Icon(Icons.play_circle_outline),
      trailing: downloading
          ? IconButton(
              tooltip: context.croonText("取消"),
              onPressed: () => cache.cancel(id),
              icon: const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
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
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([cache, widget.state]),
    builder: (context, _) => _buildPage(context),
  );

  Widget _buildPage(BuildContext context) {
    final feed = _feeds.where((item) => item['id'] == _feed).firstOrNull;
    final localList = offline || _feed == _downloads;
    final episodes = localList ? _localEpisodes : _episodes;
    return Scaffold(
      appBar: AppBar(
        title: Text(context.croonText("播客")),
        actions: [
          if (!offline)
            IconButton(
              tooltip: context.croonText("订阅"),
              onPressed: _busy ? null : _subscribe,
              icon: const Icon(Icons.add),
            ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_busy) const LinearProgressIndicator(),
          if (_error != null || cache.error != null)
            ListTile(
              title: Text('${_error ?? cache.error}'),
              trailing: TextButton(
                onPressed: _busy
                    ? null
                    : () => _run(cache.canRetry ? cache.retry : _reload),
                child: Text(context.croonText("重试")),
              ),
            ),
          if (!offline)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: DropdownButton<int>(
                isExpanded: true,
                value: _feed <= 0 || feed != null ? _feed : 0,
                items: [
                  DropdownMenuItem(
                    value: 0,
                    child: Text(context.croonText("最新节目")),
                  ),
                  DropdownMenuItem(
                    value: _queue,
                    child: Text(context.croonText("播放队列")),
                  ),
                  if (cache.supported)
                    DropdownMenuItem(
                      value: _downloads,
                      child: Text(context.croonText("已下载")),
                    ),
                  for (final item in _feeds)
                    DropdownMenuItem(
                      value: item['id'] as int,
                      child: Text(
                        item['title'] as String,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (value) {
                        if (value != null) _select(value, 0);
                      },
              ),
            ),
          if (!offline && feed != null)
            ListTile(
              title: Text(feed['title'] as String),
              subtitle: (feed['last_error'] as String?)?.isNotEmpty == true
                  ? Text(feed['last_error'] as String)
                  : null,
              trailing: PopupMenuButton<String>(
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
                  PopupMenuItem(
                    value: 'refresh',
                    child: Text(context.croonText("刷新")),
                  ),
                  PopupMenuItem(
                    value: 'settings',
                    child: Text(context.croonText("设置")),
                  ),
                  PopupMenuItem(
                    value: 'unsubscribe',
                    child: Text(context.croonText("取消订阅")),
                  ),
                ],
              ),
            ),
          Expanded(
            child: ListView.builder(
              itemCount:
                  episodes.length +
                  1 +
                  (localList
                      ? 0
                      : _continuing.length + (_continuing.isEmpty ? 0 : 2)),
              itemBuilder: (context, index) {
                if (!localList && _continuing.isNotEmpty) {
                  if (index == 0 || index == _continuing.length + 1) {
                    return ListTile(
                      title: Text(
                        context.croonText(index == 0 ? "继续收听" : "最新节目"),
                      ),
                    );
                  }
                  if (index <= _continuing.length) {
                    return _episode(_continuing[index - 1]);
                  }
                  index -= _continuing.length + 2;
                }
                if (index < episodes.length) return _episode(episodes[index]);
                if (episodes.isEmpty && !_busy && _error == null) {
                  return ListTile(
                    title: Text(
                      context.croonText(
                        _feed == _queue && !offline ? "队列为空" : "暂无节目",
                      ),
                    ),
                  );
                }
                if (localList) return const SizedBox.shrink();
                return Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    if (_offset > 0)
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => _select(_feed, _offset - _limit),
                        child: Text(context.croonText("上一页")),
                      ),
                    if (_episodes.length == _limit)
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => _select(_feed, _offset + _limit),
                        child: Text(context.croonText("下一页")),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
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

class _PodcastPlayer extends StatefulWidget {
  const _PodcastPlayer({
    required this.state,
    required this.queue,
    required this.onClosed,
  });
  final ClientState state;
  final List<Map<String, dynamic>> queue;
  final VoidCallback onClosed;

  @override
  State<_PodcastPlayer> createState() => _PodcastPlayerState();
}

class _PodcastPlayerState extends State<_PodcastPlayer> {
  final _player = AudioPlayer(useProxyForRequestHeaders: false);
  late final StreamSubscription<ProcessingState> _states;
  late final Timer _checkpoint;
  Future<void> _writes = Future.value();
  int _index = 0, _last = 0;
  bool _lastFinished = false;
  bool _ready = false, _opening = false;
  Object? _error;
  int get _id => widget.queue[_index]['id'] as int;
  String get _path => '/podcast-episodes/$_id';
  CroonApi get api => widget.state.api;
  AudioCache get cache => widget.state.podcastCache;

  @override
  void initState() {
    super.initState();
    _states = _player.processingStateStream.listen((status) {
      if (status == ProcessingState.completed && _ready && !_opening) {
        _save(finished: true);
        if (_index + 1 < widget.queue.length) {
          unawaited(_open(_index + 1));
        } else {
          unawaited(_player.pause());
        }
      }
    });
    _checkpoint = Timer.periodic(const Duration(seconds: 15), (_) => _save());
    unawaited(_open(0));
  }

  void _save({bool finished = false}) {
    if (!_ready) return;
    final seconds = _player.position.inSeconds;
    finished = finished || _player.processingState == ProcessingState.completed;
    if (seconds == _last && finished == _lastFinished) return;
    _last = seconds;
    _lastFinished = finished;
    cache.rememberPosition(
      _id,
      Position(
        trackId: _id,
        offsetMs: seconds * 1000,
        finished: finished,
        touchedAt: DateTime.now().toUtc(),
      ),
    );
    if (widget.state.offline) return;
    final endpoint = _path;
    _writes = _writes.then((_) async {
      try {
        await api.request(
          'PATCH',
          endpoint,
          body: {'offset_seconds': seconds, 'finished': finished},
          timeout: const Duration(seconds: 5),
        );
      } catch (_) {
        // Playback remains available if a progress checkpoint fails.
      }
    });
  }

  Future<void> _open(int index) async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _ready = false;
      _error = null;
      _index = index;
    });
    try {
      final local = await cache.uriFor(_id);
      if (local == null) await api.prepareAudioSession();
      if (!mounted) return;
      final target =
          local ??
          api.uri('$_path/audio', kIsWeb ? {'token': api.token ?? ''} : null);
      final duration = await _player.setAudioSource(
        AudioSource.uri(
          target,
          headers: local != null || kIsWeb ? null : api.authorization,
        ),
      );
      if (!mounted) return;
      final episode = widget.queue[index];
      final cached = cache.localPosition(_id);
      final remoteTime = DateTime.tryParse(
        episode['played_at'] as String? ?? '',
      );
      final preferLocal =
          cached != null &&
          (widget.state.offline ||
              (cached.touchedAt?.isAfter(
                    remoteTime ?? DateTime.fromMillisecondsSinceEpoch(0),
                  ) ??
                  false));
      final finished = preferLocal
          ? cached.finished
          : episode['finished'] == true;
      final saved = finished
          ? 0
          : preferLocal
          ? cached.offsetMs ~/ 1000
          : episode['offset_seconds'] as int? ?? 0;
      if (saved > 0 && (duration == null || saved < duration.inSeconds)) {
        await _player.seek(Duration(seconds: saved));
      }
      if (!mounted) return;
      _last = _player.position.inSeconds;
      _lastFinished = finished;
      _ready = true;
      unawaited(_start());
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _start() async {
    try {
      await _player.play();
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  void dispose() {
    _save();
    unawaited(_writes.whenComplete(widget.onClosed));
    _checkpoint.cancel();
    unawaited(_states.cancel());
    unawaited(_player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.queue[_index]['title'] as String)),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_opening) const LinearProgressIndicator(),
              if (_error != null) ...[
                Text('$_error'),
                TextButton(
                  onPressed: () => _open(_index),
                  child: Text(context.croonText("重试")),
                ),
              ],
              if (_ready) ...[
                StreamBuilder<Duration>(
                  stream: _player.positionStream,
                  builder: (context, snapshot) {
                    final position = snapshot.data ?? _player.position;
                    final duration = _player.duration ?? Duration.zero;
                    final maximum = duration.inMilliseconds.toDouble();
                    return Column(
                      children: [
                        Slider(
                          max: maximum > 0 ? maximum : 1,
                          value: position.inMilliseconds.toDouble().clamp(
                            0,
                            maximum,
                          ),
                          onChanged: maximum <= 0
                              ? null
                              : (value) => _player.seek(
                                  Duration(milliseconds: value.round()),
                                ),
                        ),
                        Text(
                          '${formatDuration(position)} / ${formatDuration(duration)}',
                        ),
                      ],
                    );
                  },
                ),
                StreamBuilder<bool>(
                  stream: _player.playingStream,
                  builder: (context, snapshot) {
                    final playing = snapshot.data ?? _player.playing;
                    return IconButton(
                      tooltip: context.croonText(playing ? "暂停" : "播放"),
                      iconSize: 48,
                      icon: Icon(
                        playing ? Icons.pause_circle : Icons.play_circle,
                      ),
                      onPressed: () async {
                        if (playing) {
                          await _player.pause();
                          _save();
                        } else {
                          if (_player.processingState ==
                              ProcessingState.completed) {
                            await _player.seek(Duration.zero);
                          }
                          unawaited(_start());
                        }
                      },
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}
