part of '../main.dart';

Future<void> _openRecent(
  BuildContext context,
  ClientState state,
  RecentItem item, {
  bool fromHistory = false,
}) async {
  if (item.work.contentType == 'music' && item.song == null) {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WorkPage(state: state, work: item.work),
      ),
    );
    return;
  }
  try {
    final song = item.song;
    if (song == null) {
      await state.openWork(
        item.work,
        requestedTrack: fromHistory ? item.position.trackId : null,
        requestedOffset: fromHistory && item.position.trackId != null
            ? Duration(milliseconds: item.position.offsetMs)
            : null,
      );
    } else {
      await state.openSongs(
        [song],
        0,
        offset: Duration(milliseconds: item.position.offsetMs),
      );
    }
    if (!context.mounted || state.tracks.isEmpty) return;
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => PlayerPage(state: state)));
    await state.saveProgress();
    await state.refresh();
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.croonText("播放失败：{0}", [e]))),
      );
    }
  }
}

class _HistoryPage extends StatelessWidget {
  const _HistoryPage({required this.state, this.initialType = 'audiobook'});
  final ClientState state;
  final String initialType;

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 2,
    initialIndex: initialType == 'music' ? 1 : 0,
    child: Scaffold(
      appBar: AppBar(
        title: Text(context.croonText("收听历史")),
        bottom: TabBar(
          tabs: [
            Tab(text: context.croonText("有声书")),
            Tab(text: context.croonText("音乐")),
          ],
        ),
      ),
      body: TabBarView(
        children: [
          for (final type in ['audiobook', 'music'])
            _PagedLibraryList<RecentItem>(
              key: PageStorageKey(type),
              load: (offset) =>
                  state.loadRecent(type, offset: offset, activity: true),
              section: (context, item) {
                final date = item.position.touchedAt?.toLocal();
                if (date == null) return null;
                return MaterialLocalizations.of(context).formatFullDate(date);
              },
              itemBuilder: (context, item) {
                final song = item.song;
                final device = item.position.device.label;
                final time = item.position.touchedAt?.toLocal();
                final details = [
                  if (time != null)
                    MaterialLocalizations.of(context).formatTimeOfDay(
                      TimeOfDay.fromDateTime(time),
                      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(
                        context,
                      ),
                    ),
                  if (device.isNotEmpty) device,
                ].join(' · ');
                final subtitle = type == 'music'
                    ? (song?.artist ?? item.work.author).trim()
                    : context.croonText("{0} 集", [item.work.trackCount]);
                return ListTile(
                  leading: WorkCover(
                    api: state.api,
                    work: item.work,
                    size: 48,
                    trackCoverId: song?.trackCover == true ? song!.id : null,
                  ),
                  title: Text(
                    song?.title ?? item.work.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  isThreeLine: details.isNotEmpty,
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        subtitle.isNotEmpty
                            ? subtitle
                            : context.croonText("未知歌手"),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (details.isNotEmpty)
                        Text(
                          details,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                  onTap: () async {
                    await _openRecent(context, state, item, fromHistory: true);
                    if (context.mounted) {
                      await _PagedLibraryList.reload<RecentItem>(context);
                    }
                  },
                );
              },
            ),
        ],
      ),
    ),
  );
}

class _SeriesPage extends StatelessWidget {
  const _SeriesPage({
    required this.state,
    required this.id,
    required this.title,
    this.sourceId,
  });
  final ClientState state;
  final int id;
  final int? sourceId;
  final String title;

  Future<({List<Work> items, int total})> _load(int offset) async {
    final data = await state.api.get(
      '/collections/$id/works',
      query: {
        'content_type': 'audiobook',
        'limit': '50',
        'offset': '$offset',
        if (sourceId != null) 'source_id': '$sourceId',
      },
    );
    final rows = (data['works'] as List? ?? [])
        .map((row) => Work.fromJson(Map<String, dynamic>.from(row as Map)))
        .toList();
    return (
      items: rows,
      total: (data['total'] as num?)?.toInt() ?? offset + rows.length,
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: _PagedLibraryList<Work>(
      load: _load,
      itemBuilder: (context, work) => ListTile(
        leading: WorkCover(api: state.api, work: work, size: 48),
        title: Text(work.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(context.croonText("{0} 集", [work.trackCount])),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => WorkPage(state: state, work: work),
          ),
        ),
      ),
    ),
  );
}

class _PagedLibraryList<T> extends StatefulWidget {
  const _PagedLibraryList({
    super.key,
    required this.load,
    required this.itemBuilder,
    this.section,
  });
  final Future<({List<T> items, int total})> Function(int offset) load;
  final Widget Function(BuildContext, T item) itemBuilder;
  final String? Function(BuildContext, T item)? section;

  static Future<void> reload<T>(BuildContext context) async {
    await context.findAncestorStateOfType<_PagedLibraryListState<T>>()?._load(
      reset: true,
    );
  }

  @override
  State<_PagedLibraryList<T>> createState() => _PagedLibraryListState<T>();
}

class _PagedLibraryListState<T> extends State<_PagedLibraryList<T>>
    with AutomaticKeepAliveClientMixin {
  final _items = <T>[];
  bool _loading = false, _hasMore = true;
  Object? _error;
  int _generation = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load({bool reset = false}) async {
    if (!reset && (_loading || !_hasMore)) return;
    if (reset) ++_generation;
    final generation = _generation;
    final offset = reset ? 0 : _items.length;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await widget.load(offset);
      if (!mounted || generation != _generation) return;
      setState(() {
        if (reset) _items.clear();
        _items.addAll(page.items);
        _hasMore = page.items.isNotEmpty && _items.length < page.total;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_loading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    return RefreshIndicator(
      onRefresh: () => _load(reset: true),
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: _items.length + 1,
        itemBuilder: (context, i) {
          if (i < _items.length) {
            final item = _items[i];
            final row = widget.itemBuilder(context, item);
            final section = widget.section?.call(context, item);
            if (section == null ||
                (i > 0 &&
                    section == widget.section?.call(context, _items[i - 1]))) {
              return row;
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                  child: Text(
                    section,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                row,
              ],
            );
          }
          return Center(
            child: switch ((_loading, _error, _hasMore)) {
              (true, _, _) => const Padding(
                padding: EdgeInsets.all(12),
                child: CircularProgressIndicator(),
              ),
              (_, Object error, _) => Column(
                children: [
                  Text(context.croonText("加载失败：{0}", [error])),
                  TextButton(
                    onPressed: () => _load(reset: _items.isEmpty),
                    child: Text(context.croonText("重试")),
                  ),
                ],
              ),
              (_, _, true) => TextButton(
                onPressed: _load,
                child: Text(context.croonText("加载更多")),
              ),
              _ =>
                _items.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(context.croonText("暂无内容")),
                      )
                    : const SizedBox(height: 12),
            },
          );
        },
      ),
    );
  }
}

class StatsPage extends StatelessWidget {
  const StatsPage({
    super.key,
    required this.state,
    this.initialType = 'audiobook',
  });
  final ClientState state;
  final String initialType;

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 2,
    initialIndex: initialType == 'music' ? 1 : 0,
    child: Scaffold(
      appBar: AppBar(
        title: Text(context.croonText("收听统计")),
        bottom: TabBar(
          tabs: [
            Tab(text: context.croonText("有声书")),
            Tab(text: context.croonText("音乐")),
          ],
        ),
      ),
      body: TabBarView(
        children: [
          for (final type in ['audiobook', 'music'])
            _ListeningStatsTab(state: state, type: type),
        ],
      ),
    ),
  );
}

class _ListeningStatsTab extends StatefulWidget {
  const _ListeningStatsTab({required this.state, required this.type});

  final ClientState state;
  final String type;

  @override
  State<_ListeningStatsTab> createState() => _ListeningStatsTabState();
}

class _ListeningStatsTabState extends State<_ListeningStatsTab>
    with AutomaticKeepAliveClientMixin {
  late Future<Map<String, dynamic>> _future;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<Map<String, dynamic>> _load() =>
      widget.state.loadListeningStatistics(widget.type);

  Future<void> _reload() async {
    final request = _load();
    setState(() => _future = request);
    try {
      await request;
    } catch (_) {
      // FutureBuilder shows the error and retry action.
    }
  }

  String _duration(Object? value) {
    final duration = Duration(milliseconds: (value as num?)?.toInt() ?? 0);
    if (duration.inHours > 0) {
      return context.croonText("{0} 小时 {1} 分钟", [
        duration.inHours,
        duration.inMinutes.remainder(60),
      ]);
    }
    if (duration.inMinutes > 0) {
      return context.croonText("{0} 分钟", [duration.inMinutes]);
    }
    return context.croonText("{0} 秒", [duration.inSeconds]);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return FutureBuilder(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done &&
            !snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        return RefreshIndicator(
          onRefresh: _reload,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(20),
                children: [
                  if (snapshot.data case final data?)
                    ..._content(context, data)
                  else if (snapshot.error case final error?) ...[
                    Text(
                      error is ApiException && error.status == 404
                          ? context.croonText("请更新服务器以查看收听统计。")
                          : context.croonText("加载失败：{0}", [error]),
                      textAlign: TextAlign.center,
                    ),
                    TextButton(
                      onPressed: _reload,
                      child: Text(context.croonText("重试")),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  List<Widget> _content(BuildContext context, Map<String, dynamic> data) {
    final music = widget.type == 'music';
    final ranking = (data['ranking'] as List? ?? [])
        .cast<Map<String, dynamic>>();
    final days = {
      for (final row
          in (data['days'] as List? ?? []).cast<Map<String, dynamic>>())
        row['date'] as String: row['listened_ms'] as int,
    };
    final maximum = days.values.fold<int>(1, (a, b) => a > b ? a : b);
    final now = DateTime.now();
    final today = DateTime.utc(now.year, now.month, now.day);
    final dates = [
      for (var i = 6; i >= 0; i--) today.subtract(Duration(days: i)),
    ];
    final titleStyle = Theme.of(context).textTheme.titleMedium;

    return [
      metric(
        context,
        context.croonText("累计收听时长"),
        _duration(data['listened_ms']),
      ),
      const SizedBox(height: 10),
      Row(
        children: [
          Expanded(
            child: metric(
              context,
              context.croonText(music ? "听过的歌曲" : "听过的有声书"),
              '${data['item_count'] ?? 0}',
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: metric(
              context,
              context.croonText("播放次数"),
              '${data['session_count'] ?? 0}',
            ),
          ),
        ],
      ),
      const SizedBox(height: 20),
      Text(context.croonText("近七天收听"), style: titleStyle),
      const SizedBox(height: 8),
      for (final date in dates)
        _day(
          context,
          date,
          days[date.toIso8601String().substring(0, 10)] ?? 0,
          maximum,
        ),
      const SizedBox(height: 20),
      Text(context.croonText("收听排行"), style: titleStyle),
      const SizedBox(height: 8),
      if (ranking.isEmpty) Text(context.croonText("暂无收听统计")),
      for (final (index, row) in ranking.indexed)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Text('${index + 1}'),
          title: Text(
            '${row['title']}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: switch (row['artist']) {
            final String artist when artist.isNotEmpty => Text(
              artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            _ => null,
          },
          trailing: Text(_duration(row['listened_ms'])),
        ),
    ];
  }

  Widget _day(
    BuildContext context,
    DateTime date,
    int milliseconds,
    int maximum,
  ) {
    final label = MaterialLocalizations.of(context).formatShortDate(date);
    final duration = _duration(milliseconds);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Text(label),
          const SizedBox(width: 12),
          Expanded(
            child: LinearProgressIndicator(
              value: milliseconds / maximum,
              minHeight: 6,
              borderRadius: BorderRadius.circular(6),
              semanticsLabel: label,
              semanticsValue: duration,
            ),
          ),
          const SizedBox(width: 12),
          Text(duration),
        ],
      ),
    );
  }
}

class _AboutPage extends StatefulWidget {
  const _AboutPage({required this.api});
  final CroonApi api;
  @override
  State<_AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<_AboutPage> {
  late final Future<Map<String, dynamic>> _serverInfo = widget.api.get(
    '/about',
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.croonText("关于"))),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text('Croon', style: Theme.of(context).textTheme.headlineMedium),
            const SizedBox(height: 16),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.croonText("客户端版本")),
              subtitle: const Text('0.2.4'),
            ),
            FutureBuilder<Map<String, dynamic>>(
              future: _serverInfo,
              builder: (context, info) => ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.croonText("服务器版本")),
                subtitle: Text(
                  info.connectionState != ConnectionState.done
                      ? context.croonText("正在加载…")
                      : info.data?['version']?.toString() ??
                            context.croonText("无法获取"),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              context.croonText(
                "Croon 由个人开发和维护。Croon 原创部分的版权归项目作者所有。第三方组件遵循各自的开源许可证。",
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class SourcesPage extends StatefulWidget {
  const SourcesPage({super.key, required this.state});
  final ClientState state;
  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  final Set<int> scanning = {};
  ClientState get state => widget.state;
  bool get admin => state.api.member?['admin'] == true;

  void _notice(String source, [List<Object?> args = const []]) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.croonText(source, args))));
  }

  Future<void> _reload() async {
    state.invalidateLibrary();
    await state.refresh();
  }

  Future<void> _scan(int id) async {
    setState(() => scanning.add(id));
    try {
      await state.api.request(
        'POST',
        '/library/sources/$id/scan',
        timeout: const Duration(minutes: 10),
      );
      await _reload();
      _notice("扫描完成，媒体库已刷新。");
    } catch (e) {
      _notice("扫描失败：{0}", [e]);
    } finally {
      if (mounted) setState(() => scanning.remove(id));
    }
  }

  Future<void> _edit([Map<String, dynamic>? source]) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _SourceEditor(api: state.api, source: source),
      ),
    );
    if (mounted && changed == true) await _reload();
  }

  Future<void> _delete(Map<String, dynamic> source) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(dialog.croonText("删除媒体源？")),
        content: Text(dialog.croonText("将从媒体库移除此媒体源及其作品，磁盘上的文件不会被删除。")),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(dialog.croonText("取消")),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(dialog.croonText("删除")),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    try {
      await state.api.request('DELETE', '/library/sources/${source['id']}');
      await _reload();
    } catch (e) {
      _notice("删除失败：{0}", [e]);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) => Scaffold(
      appBar: AppBar(
        title: Text(context.croonText("媒体源")),
        actions: [
          IconButton(
            onPressed: _reload,
            icon: const Icon(Icons.refresh),
            tooltip: context.croonText("刷新"),
          ),
          if (admin)
            IconButton(
              onPressed: _edit,
              icon: const Icon(Icons.add),
              tooltip: context.croonText("添加媒体源"),
            ),
        ],
      ),
      body: state.sources.isEmpty
          ? Center(child: Text(context.croonText("暂无媒体源")))
          : ListView.builder(
              itemCount: state.sources.length,
              itemBuilder: (context, index) {
                final source = state.sources[index];
                final id = source['id'] as int;
                final kind = source['kind'] as String? ?? 'local';
                return ListTile(
                  leading: Icon(Icons.storage, color: context.colors.primary),
                  title: Text(
                    '${source['title']}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    [
                      if (source['content_type'] == 'music')
                        context.croonText("音乐")
                      else
                        context.croonText("有声书"),
                      _sourceKind(context, kind),
                      if (source['enabled'] == false) context.croonText("已停用"),
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: admin
                      ? PopupMenuButton<String>(
                          enabled: !scanning.contains(id),
                          icon: scanning.contains(id)
                              ? const SizedBox.square(
                                  dimension: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.more_vert),
                          onSelected: (action) {
                            switch (action) {
                              case 'scan':
                                unawaited(_scan(id));
                              case 'edit':
                                unawaited(_edit(source));
                              case 'delete':
                                unawaited(_delete(source));
                            }
                          },
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              value: 'scan',
                              child: Text(context.croonText("扫描")),
                            ),
                            PopupMenuItem(
                              value: 'edit',
                              child: Text(context.croonText("编辑")),
                            ),
                            PopupMenuItem(
                              value: 'delete',
                              child: Text(context.croonText("删除")),
                            ),
                          ],
                        )
                      : null,
                );
              },
            ),
    ),
  );
}

String _sourceKind(BuildContext context, String kind) => switch (kind) {
  'webdav' => 'WebDAV',
  'strm' => 'STRM',
  _ => context.croonText("本地目录"),
};

class _SourceEditor extends StatefulWidget {
  const _SourceEditor({required this.api, this.source});
  final CroonApi api;
  final Map<String, dynamic>? source;

  @override
  State<_SourceEditor> createState() => _SourceEditorState();
}

class _SourceEditorState extends State<_SourceEditor> {
  final _form = GlobalKey<FormState>();
  late final _title = TextEditingController(
    text: widget.source?['title'] as String?,
  );
  late final _path = TextEditingController(
    text: widget.source?['root_path'] as String?,
  );
  final _username = TextEditingController(),
      _password = TextEditingController();
  late String _kind = widget.source?['kind'] as String? ?? 'local';
  late String _type = widget.source?['content_type'] as String? ?? 'audiobook';
  late String _layout = widget.source?['layout'] == 'dir' ? 'dir' : 'book';
  late bool _enabled = widget.source?['enabled'] != false;
  bool _clearCredentials = false;
  bool _saving = false;
  String? _error;

  bool get _editing => widget.source != null;

  @override
  void dispose() {
    for (final controller in [_title, _path, _username, _password]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final remote = _kind == 'webdav';
      final path = _path.text.trim();
      final payload = {
        'title': _title.text.trim(),
        'content_type': _type,
        'layout': _type == 'music' ? 'dir' : _layout,
        if (_editing) 'enabled': _enabled else 'kind': _kind,
        if (!_editing || path != widget.source?['root_path'])
          (remote ? 'url' : 'root_path'): path,
        if (remote && (_clearCredentials || _username.text.isNotEmpty))
          'username': _clearCredentials ? '' : _username.text,
        if (remote && (_clearCredentials || _password.text.isNotEmpty))
          'password': _clearCredentials ? '' : _password.text,
      };
      await widget.api.request(
        _editing ? 'PATCH' : 'POST',
        _editing
            ? '/library/sources/${widget.source!['id']}'
            : '/library/sources',
        body: payload,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = context.croonText("保存失败：{0}", [e]);
        });
      }
    }
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    bool required = false,
    bool secret = false,
    bool disabled = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: TextFormField(
      controller: controller,
      obscureText: secret,
      enabled: !_saving && !disabled,
      autocorrect: false,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
      validator: required
          ? (value) => value?.trim().isNotEmpty == true
                ? null
                : context.croonText("请填写此项")
          : null,
    ),
  );

  Widget _select(
    String label,
    String value,
    List<(String, String)> items,
    ValueChanged<String> change, {
    Key? key,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: DropdownButtonFormField<String>(
      key: key,
      initialValue: value,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
      items: [
        for (final (key, label) in items)
          DropdownMenuItem(value: key, child: Text(label)),
      ],
      onChanged: _saving
          ? null
          : (value) {
              if (value != null) setState(() => change(value));
            },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final remote = _kind == 'webdav';
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _editing ? context.croonText("编辑媒体源") : context.croonText("添加媒体源"),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: Form(
            key: _form,
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                _field(_title, context.croonText("名称"), required: true),
                if (!_editing)
                  _select(
                    context.croonText("媒体源类型"),
                    _kind,
                    [
                      for (final kind in ['local', 'strm', 'webdav'])
                        (kind, _sourceKind(context, kind)),
                    ],
                    (value) {
                      if ((_kind == 'webdav') != (value == 'webdav')) {
                        _path.clear();
                      }
                      _kind = value;
                    },
                  ),
                _select(context.croonText("内容类型"), _type, [
                  ('audiobook', context.croonText("有声书")),
                  ('music', context.croonText("音乐")),
                ], (value) => _type = value),
                if (_type == 'audiobook')
                  _select(
                    context.croonText("分组方式"),
                    _layout,
                    [
                      ('book', context.croonText("按书目录")),
                      ('dir', context.croonText("按音频目录")),
                    ],
                    (value) => _layout = value,
                    key: const ValueKey('source-layout'),
                  ),
                _field(
                  _path,
                  remote ? 'WebDAV URL' : context.croonText("服务器目录"),
                  required: true,
                ),
                if (remote) ...[
                  _field(
                    _username,
                    context.croonText("账号"),
                    disabled: _clearCredentials,
                  ),
                  _field(
                    _password,
                    context.croonText("密码"),
                    secret: true,
                    disabled: _clearCredentials,
                  ),
                  if (_editing)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(context.croonText("清除已保存的 WebDAV 凭据")),
                      subtitle: Text(context.croonText("留空会保留原有凭据。")),
                      value: _clearCredentials,
                      onChanged: _saving
                          ? null
                          : (value) => setState(
                              () => _clearCredentials = value == true,
                            ),
                    ),
                ],
                if (_editing)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(context.croonText("启用媒体源")),
                    value: _enabled,
                    onChanged: _saving
                        ? null
                        : (value) => setState(() => _enabled = value),
                  ),
                if (_error != null)
                  Text(_error!, style: TextStyle(color: context.colors.error)),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: _saving ? null : _save,
                  child: Text(
                    _saving
                        ? context.croonText("正在加载…")
                        : context.croonText("保存"),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
