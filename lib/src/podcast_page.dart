part of '../main.dart';

class _PodcastsPage extends StatefulWidget {
  const _PodcastsPage({required this.state});
  final ClientState state;

  @override
  State<_PodcastsPage> createState() => _PodcastsPageState();
}

class _PodcastsPageState extends State<_PodcastsPage> {
  CroonApi get api => widget.state.api;
  List<Map<String, dynamic>> _feeds = [], _episodes = [];
  int _feed = 0, _offset = 0;
  static const _limit = 30;
  bool _busy = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_run(_reload));
  }

  Future<void> _reload() async {
    final results = await Future.wait([
      api.list('/podcasts', 'feeds'),
      api.list(
        _feed == 0 ? '/podcast-queue' : '/podcasts/$_feed/episodes',
        'episodes',
        query: {'limit': '$_limit', 'offset': '$_offset'},
      ),
    ]);
    if (!mounted) return;
    setState(() {
      _feeds = results[0];
      _episodes = results[1];
    });
  }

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
      await api.request(
        'POST',
        '/podcasts',
        body: {'url': result},
        timeout: const Duration(seconds: 40),
      );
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
      await api.request('DELETE', '/podcasts/$_feed');
      _feed = _offset = 0;
      await _reload();
    });
  }

  Future<void> _play(Map<String, dynamic> episode) => _run(() async {
    await widget.state.pausePlayback();
    if (!mounted) return;
    final start = _episodes.indexOf(episode);
    final queue = _feed == 0
        ? _episodes
              .skip(start)
              .where((item) => item['downloaded'] == true)
              .toList()
        : [episode];
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => _PodcastPlayer(api: api, queue: queue),
      ),
    );
    await _reload();
  });

  Widget _episode(Map<String, dynamic> episode) {
    final id = episode['id'] as int;
    final path = '/podcast-episodes/$id';
    final downloaded = episode['downloaded'] == true;
    final queued = (episode['queued_at'] as num? ?? 0) > 0;
    final offset = (episode['offset_seconds'] as int?) ?? 0;
    return ListTile(
      title: Text(episode['title'] as String? ?? ''),
      subtitle: offset > 0
          ? Text(formatDuration(Duration(seconds: offset)))
          : null,
      onTap: downloaded && !_busy ? () => _play(episode) : null,
      leading: Icon(downloaded ? Icons.play_circle_outline : Icons.podcasts),
      trailing: PopupMenuButton<String>(
        enabled: !_busy,
        onSelected: (action) => _run(() async {
          if (action == 'queue') {
            await api.request('PATCH', path, body: {'queued': !queued});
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
          PopupMenuItem(
            value: 'queue',
            child: Text(context.croonText(queued ? "移出队列" : "加入队列")),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final feed = _feeds.where((item) => item['id'] == _feed).firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: Text(context.croonText("播客")),
        actions: [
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
          if (_error != null)
            ListTile(
              title: Text('$_error'),
              trailing: TextButton(
                onPressed: _busy ? null : () => _run(_reload),
                child: Text(context.croonText("重试")),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: DropdownButton<int>(
              isExpanded: true,
              value: feed == null ? 0 : _feed,
              items: [
                DropdownMenuItem(
                  value: 0,
                  child: Text(context.croonText("播放队列")),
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
          if (feed != null)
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
              itemCount: _episodes.length + 1,
              itemBuilder: (context, index) {
                if (index < _episodes.length) return _episode(_episodes[index]);
                if (_episodes.isEmpty && !_busy && _error == null) {
                  return ListTile(
                    title: Text(
                      context.croonText(_feed == 0 ? "队列为空" : "暂无节目"),
                    ),
                  );
                }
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
  const _PodcastPlayer({required this.api, required this.queue});
  final CroonApi api;
  final List<Map<String, dynamic>> queue;

  @override
  State<_PodcastPlayer> createState() => _PodcastPlayerState();
}

class _PodcastPlayerState extends State<_PodcastPlayer> {
  final _player = AudioPlayer(useProxyForRequestHeaders: false);
  late final StreamSubscription<ProcessingState> _states;
  late final Timer _checkpoint;
  Future<void> _writes = Future.value();
  int _index = 0, _last = 0;
  bool _ready = false, _opening = false;
  Object? _error;
  int get _id => widget.queue[_index]['id'] as int;
  String get _path => '/podcast-episodes/$_id';

  @override
  void initState() {
    super.initState();
    _states = _player.processingStateStream.listen((status) {
      if (status == ProcessingState.completed && _ready && !_opening) {
        _save();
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

  void _save() {
    if (!_ready) return;
    final seconds = _player.position.inSeconds;
    if (seconds == _last) return;
    _last = seconds;
    final endpoint = _path;
    final api = widget.api;
    _writes = _writes.then((_) async {
      try {
        await api.request('PATCH', endpoint, body: {'offset_seconds': seconds});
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
      if (kIsWeb) await widget.api.prepareAudioSession();
      if (!mounted) return;
      final target = widget.api.uri(
        '$_path/audio',
        kIsWeb ? {'token': widget.api.token ?? ''} : null,
      );
      final duration = await _player.setAudioSource(
        AudioSource.uri(
          target,
          headers: kIsWeb ? null : widget.api.authorization,
        ),
      );
      if (!mounted) return;
      final saved = widget.queue[index]['offset_seconds'] as int? ?? 0;
      if (saved > 0 && (duration == null || saved < duration.inSeconds)) {
        await _player.seek(Duration(seconds: saved));
      }
      if (!mounted) return;
      _last = _player.position.inSeconds;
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
