part of '../main.dart';

class _LibraryDropdown<T> extends StatelessWidget {
  const _LibraryDropdown({
    required this.tooltip,
    required this.value,
    required this.options,
    required this.onSelected,
    this.emphasized = false,
    this.expandLabel = false,
    this.compact = false,
  });

  final String tooltip;
  final T value;
  final Map<T, (String, IconData)> options;
  final ValueChanged<T> onSelected;
  final bool emphasized;
  final bool expandLabel;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final (label, icon) = options[value]!;
    const radius = BorderRadius.all(Radius.circular(12));
    final foreground = emphasized
        ? colors.onSecondaryContainer
        : colors.onSurface;
    return Material(
      color: emphasized
          ? colors.secondaryContainer
          : colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(
          color: emphasized
              ? colors.primary.withValues(alpha: .4)
              : colors.outlineVariant,
        ),
      ),
      child: PopupMenuButton<T>(
        tooltip: tooltip,
        borderRadius: radius,
        position: PopupMenuPosition.under,
        offset: const Offset(0, 6),
        constraints: const BoxConstraints(minWidth: 184, maxWidth: 280),
        color: colors.surfaceContainer,
        elevation: 5,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: colors.outlineVariant),
        ),
        onSelected: onSelected,
        itemBuilder: (context) => [
          for (final MapEntry(key: option, value: (name, icon))
              in options.entries)
            PopupMenuItem<T>(
              value: option,
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Semantics(
                selected: option == value,
                child: Ink(
                  decoration: BoxDecoration(
                    color: option == value ? colors.secondaryContainer : null,
                    borderRadius: const BorderRadius.all(Radius.circular(8)),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 9,
                  ),
                  child: Row(
                    children: [
                      Icon(icon, size: 17, color: colors.primary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        width: 16,
                        child: option == value
                            ? Icon(
                                Icons.check_rounded,
                                size: 16,
                                color: colors.primary,
                              )
                            : null,
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 36),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 6 : 9,
              vertical: 7,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: compact ? 14 : 16, color: colors.primary),
                SizedBox(width: compact ? 4 : 6),
                Flexible(
                  fit: expandLabel ? FlexFit.tight : FlexFit.loose,
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: foreground,
                      fontSize: compact ? 12 : 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                SizedBox(width: compact ? 2 : 4),
                Icon(
                  Icons.expand_more_rounded,
                  size: compact ? 14 : 16,
                  color: colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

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
  final song = item.song;
  final alreadyOpen =
      !fromHistory &&
      (song == null
          ? state.currentWork?.id == item.work.id &&
                state.currentTrack != null &&
                state.currentWork?.contentType == 'audiobook'
          : state.currentSongId == song.id);
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final route = MaterialPageRoute<void>(
    builder: (_) => PlayerPage(state: state),
  );
  // Show the player straight away; the audio keeps loading behind it.
  final shown = navigator.push(route);
  try {
    if (!alreadyOpen) {
      if (song == null) {
        await state.openWork(
          item.work,
          requestedTrack: fromHistory ? item.position.trackId : null,
          requestedOffset: fromHistory && item.position.trackId != null
              ? Duration(milliseconds: item.position.offsetMs)
              : null,
        );
      } else if (fromHistory) {
        await state.openSongs(
          [song],
          0,
          offset: Duration(milliseconds: item.position.offsetMs),
        );
      } else {
        await state.resumeSongs(song);
      }
      if (state.tracks.isEmpty) {
        if (route.isActive) navigator.removeRoute(route);
        return;
      }
    } else if (song != null && !state.intendsToPlay) {
      await state.togglePlayback();
    }
    await shown;
    await state.saveProgress();
    await state.refresh();
  } catch (e) {
    if (route.isActive) navigator.removeRoute(route);
    messenger.showSnackBar(SnackBar(content: Text(croonText("播放失败：{0}", [e]))));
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
          _PagedLibraryList<RecentItem>(
            key: const PageStorageKey('audiobook'),
            load: (offset) => state.loadRecent(
              'audiobook',
              offset: offset,
              activity: true,
              groupBooks: true,
            ),
            groupBy: (item) => item.work.id,
            groupBuilder: (context, items) => _BookHistoryTile(
              key: ValueKey(items.first.work.id),
              state: state,
              items: items,
            ),
          ),
          _PagedLibraryList<RecentItem>(
            key: const PageStorageKey('music'),
            load: (offset) =>
                state.loadRecent('music', offset: offset, activity: true),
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
              final subtitle = (song?.artist ?? item.work.author).trim();
              return ListTile(
                leading: WorkCover(
                  api: state.api,
                  work: item.work,
                  size: 48,
                  trackCoverId: song?.trackCover == true ? song!.id : null,
                  coverHash: song?.trackCover == true ? song!.coverHash : null,
                ),
                title: Text(
                  song?.title ?? item.work.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                isThreeLine: true,
                trailing: _historyPosition(context, item),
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
                    _historyDetails(context, details, item.position.device),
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

String _historyChapter(BuildContext context, RecentItem item) =>
    chapterLabel(context, item.chapterOrdinal);

Widget? _historyPosition(BuildContext context, RecentItem item) {
  if (item.position.trackId == null) return null;
  final offset = item.position.offsetMs;
  final duration = item.trackDurationMs ?? item.song?.durationMs ?? 0;
  final label = context.croonText(
    item.position.finished || (duration > 0 && offset >= duration)
        ? "结尾位置"
        : offset <= 0
        ? "开头位置"
        : duration > 0
        ? "中途位置"
        : "记录位置",
  );
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.end,
    children: [
      Text(label, style: Theme.of(context).textTheme.labelSmall),
      Text(
        formatDuration(Duration(milliseconds: offset)),
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ],
  );
}

IconData _deviceIcon(PlaybackDevice device) {
  final platform = device.platform.toLowerCase();
  if (platform.contains('iphone') ||
      platform.contains('ipad') ||
      platform == 'ios') {
    return Icons.apple;
  }
  if (platform.contains('mac')) return Icons.laptop_mac;
  if (platform.contains('android')) return Icons.android;
  if (platform.contains('win')) return Icons.desktop_windows;
  if (platform.contains('linux')) return Icons.computer;
  if (platform.contains('web')) return Icons.language;
  return Icons.devices_other;
}

Widget _historyDetails(
  BuildContext context,
  String text,
  PlaybackDevice device,
) {
  final color = Theme.of(context).colorScheme.onSurfaceVariant;
  final (appName, asset) = switch (device.clientType) {
    'croon' => ('沐声', 'web/icons/Icon-192.png'),
    'vscode' => ('VS Code', 'assets/playback/vscode.png'),
    'jetbrains' => ('JetBrains', 'assets/playback/jetbrains.png'),
    _ => (context.croonText("未知播放应用"), null),
  };
  return Row(
    children: [
      Tooltip(
        message: device.label.isEmpty
            ? context.croonText("未知设备")
            : device.label,
        child: Icon(_deviceIcon(device), size: 16, color: color),
      ),
      const SizedBox(width: 6),
      Tooltip(
        message: appName,
        child: asset == null
            ? Icon(Icons.apps, size: 16, color: color)
            : Image.asset(
                asset,
                width: 16,
                height: 16,
                excludeFromSemantics: true,
              ),
      ),
      if (text.isNotEmpty) ...[
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    ],
  );
}

class _BookHistoryTile extends StatefulWidget {
  const _BookHistoryTile({super.key, required this.state, required this.items});
  final ClientState state;
  final List<RecentItem> items;

  @override
  State<_BookHistoryTile> createState() => _BookHistoryTileState();
}

class _BookHistoryTileState extends State<_BookHistoryTile> {
  final _entries = <RecentItem>[];
  bool _loading = false;
  int? _total;
  Object? _error;

  Future<void> _load({bool reset = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await widget.state.loadRecent(
        'audiobook',
        offset: reset ? 0 : _entries.length,
        limit: 10,
        activity: true,
        workId: widget.items.first.work.id,
      );
      if (!mounted) return;
      setState(() {
        if (reset) _entries.clear();
        _entries.addAll(page.items);
        _total = page.total;
      });
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.items.first;
    final work = item.work;
    final chapter = _historyChapter(context, item);
    final serverGroups = item.canLoadBookHistory;
    final items = serverGroups
        ? (_total == null ? [item] : _entries)
        : widget.items;
    return ExpansionTile(
      leading: WorkCover(api: widget.state.api, work: work, size: 48),
      title: Row(
        children: [
          Expanded(
            child: Text(
              bookName(work),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (chapter.isNotEmpty) ...[
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                chapter,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ],
      ),
      subtitle: _historyDetails(context, work.narrator, item.position.device),
      onExpansionChanged: (expanded) {
        if (expanded && serverGroups && _total == null) unawaited(_load());
      },
      children: [
        for (final record in items) _record(context, record),
        if (_loading)
          const Padding(
            padding: EdgeInsets.all(12),
            child: CircularProgressIndicator(),
          )
        else if (_error != null)
          TextButton(onPressed: _load, child: Text(context.croonText("重试")))
        else if (_entries.length < (_total ?? 0))
          TextButton(onPressed: _load, child: Text(context.croonText("加载更多"))),
      ],
    );
  }

  Widget _record(BuildContext context, RecentItem item) {
    final chapter = _historyChapter(context, item);
    final local = item.position.touchedAt?.toLocal();
    final translations = MaterialLocalizations.of(context);
    final meta = [
      if (local != null) translations.formatCompactDate(local),
      if (local != null)
        translations.formatTimeOfDay(
          TimeOfDay.fromDateTime(local),
          alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
        ),
      if (item.position.device.label.isNotEmpty) item.position.device.label,
    ].join(' · ');
    return ListTile(
      contentPadding: const EdgeInsetsDirectional.only(start: 32, end: 16),
      title: Text(
        chapter.isEmpty ? bookName(item.work) : chapter,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: _historyDetails(context, meta, item.position.device),
      trailing: _historyPosition(context, item),
      onTap: () async {
        await _openRecent(context, widget.state, item, fromHistory: true);
        if (!context.mounted) return;
        if (widget.items.first.canLoadBookHistory) await _load(reset: true);
        if (context.mounted) {
          await _PagedLibraryList.reload<RecentItem>(context);
        }
      },
    );
  }
}

class _ReadCheck extends StatelessWidget {
  const _ReadCheck();

  @override
  Widget build(BuildContext context) => Tooltip(
    message: context.croonText("已读"),
    child: const DecoratedBox(
      decoration: BoxDecoration(
        color: Color(0xff237a48),
        shape: BoxShape.circle,
      ),
      child: Padding(
        padding: EdgeInsets.all(3),
        child: Icon(Icons.check, size: 14, color: Colors.white),
      ),
    ),
  );
}

class _BookShelfTile extends StatelessWidget {
  const _BookShelfTile({
    required this.state,
    required this.work,
    required this.onTap,
    this.series,
    this.cachedCount,
  });

  final ClientState state;
  final Work work;
  final VoidCallback onTap;
  final String? series;
  final int? cachedCount;

  @override
  Widget build(BuildContext context) {
    final read = series == null && state.isBookRead(work);
    final details = [
      if (series != null) context.croonText("系列"),
      if (work.author.isNotEmpty) work.author,
      if (work.narrator.isNotEmpty) work.narrator,
      if (series == null)
        context.croonText("{0} 集", [cachedCount ?? work.trackCount]),
    ];
    return ListTile(
      leading: WorkCover(
        api: state.api,
        work: work,
        size: 48,
        offline: cachedCount != null,
        progress: state.shelfProgressFor(work)?.fraction(work.trackCount),
      ),
      title: Text(
        series ?? bookName(work),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        details.join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: read ? const _ReadCheck() : null,
      onTap: onTap,
    );
  }
}

class _SeriesPage extends StatefulWidget {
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

  @override
  State<_SeriesPage> createState() => _SeriesPageState();
}

class _SeriesPageState extends State<_SeriesPage> {
  late String title = widget.title;
  bool saving = false;

  Future<void> _rename() async {
    final next = await _playlistTitle(
      context,
      "系列名称",
      initial: title,
      editing: true,
    );
    if (next == null || next == title || !mounted) return;
    setState(() => saving = true);
    try {
      await widget.state.api.request(
        'PATCH',
        '/collections/${widget.id}',
        body: {'title': next},
      );
      if (mounted) setState(() => title = next);
      await widget.state.refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.croonText("保存失败：{0}", [e]))),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<({List<Work> items, int total})> _load(int offset) async {
    final data = await widget.state.api.get(
      '/collections/${widget.id}/works',
      query: {
        'content_type': 'audiobook',
        'limit': '50',
        'offset': '$offset',
        if (widget.sourceId != null) 'source_id': '${widget.sourceId}',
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
    appBar: AppBar(
      title: Text(title),
      actions: [
        if (widget.state.api.member?['admin'] == true && !widget.state.offline)
          TextButton(
            onPressed: saving ? null : _rename,
            child: Text(context.croonText("编辑")),
          ),
      ],
    ),
    body: _PagedLibraryList<Work>(
      autoLoad: true,
      load: _load,
      itemBuilder: (context, work) => _BookShelfTile(
        state: widget.state,
        work: work,
        onTap: () async {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => WorkPage(state: widget.state, work: work),
            ),
          );
          if (context.mounted) await _PagedLibraryList.reload<Work>(context);
        },
      ),
    ),
  );
}

class _PagedLibraryList<T> extends StatefulWidget {
  const _PagedLibraryList({
    super.key,
    required this.load,
    this.itemBuilder,
    this.section,
    this.groupBy,
    this.groupBuilder,
    this.autoLoad = false,
  }) : assert(itemBuilder != null || (groupBy != null && groupBuilder != null));
  final Future<({List<T> items, int total})> Function(int offset) load;
  final Widget Function(BuildContext, T item)? itemBuilder;
  final String? Function(BuildContext, T item)? section;
  final Object Function(T item)? groupBy;
  final Widget Function(BuildContext, List<T> group)? groupBuilder;
  final bool autoLoad;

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
    final rows = reset && widget.autoLoad ? <T>[] : _items;
    var firstPage = reset;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      do {
        final page = await widget.load(firstPage ? 0 : rows.length);
        if (!mounted || generation != _generation) return;
        setState(() {
          if (firstPage) rows.clear();
          rows.addAll(page.items);
          _hasMore = page.items.isNotEmpty && rows.length < page.total;
          _loading = widget.autoLoad && _hasMore;
          if (!_loading && !identical(rows, _items)) {
            _items
              ..clear()
              ..addAll(rows);
          }
        });
        firstPage = false;
      } while (_loading);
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
    final grouped = <Object, List<T>>{};
    if (widget.groupBy case final groupBy?) {
      for (final item in _items) {
        (grouped[groupBy(item)] ??= []).add(item);
      }
    }
    final groups = grouped.values.toList();
    final visibleCount = widget.groupBuilder == null
        ? _items.length
        : groups.length;
    return RefreshIndicator(
      onRefresh: () => _load(reset: true),
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: visibleCount + 1,
        itemBuilder: (context, i) {
          if (i < visibleCount) {
            if (widget.groupBuilder case final groupBuilder?) {
              return groupBuilder(context, groups[i]);
            }
            final item = _items[i];
            final row = widget.itemBuilder!(context, item);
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
  late Future<({Map<String, dynamic> summary, List<RecentItem> books})> _future;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<({Map<String, dynamic> summary, List<RecentItem> books})> _load() =>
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

  String _duration(Object? value) => _durationText(context, value);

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
                    ..._content(context, data.summary, data.books)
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

  List<Widget> _content(
    BuildContext context,
    Map<String, dynamic> data,
    List<RecentItem> books,
  ) {
    final music = widget.type == 'music';
    final ranking = (data['ranking'] as List? ?? [])
        .cast<Map<String, dynamic>>();
    final (:dates, :durations) = _trendSeries(data);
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
      Text(context.croonText("收听趋势"), style: titleStyle),
      const SizedBox(height: 8),
      if (durations.any((value) => value != null))
        _ListeningTrend(
          dates: dates,
          durations: durations,
          durationLabel: _duration,
        )
      else
        Text(context.croonText("暂无收听统计")),
      if (!music) ...[
        const SizedBox(height: 20),
        Text(context.croonText("最近收听书籍"), style: titleStyle),
        const SizedBox(height: 8),
        if (books.isEmpty) Text(context.croonText("暂无收听记录，去媒体库选择一部作品吧。")),
        for (final book in books)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: WorkCover(
              api: widget.state.api,
              work: book.work,
              size: 42,
            ),
            title: Text(
              bookName(book.work),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: _historyDetails(
              context,
              book.work.narrator,
              book.position.device,
            ),
            onTap: () async {
              await _openRecent(context, widget.state, book, fromHistory: true);
              if (mounted) await _reload();
            },
          ),
      ],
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
}

String _durationText(BuildContext context, Object? value) {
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

({List<DateTime> dates, List<int?> durations}) _trendSeries(
  Map<String, dynamic> data,
) {
  final days = <String, int>{
    for (final row
        in (data['days'] as List? ?? []).cast<Map<String, dynamic>>())
      if ((row['listened_ms'] as num) > 0)
        (row['date'] as String): (row['listened_ms'] as num).toInt(),
  };
  final now = DateTime.now();
  final today = DateTime.utc(now.year, now.month, now.day);
  final period = ((data['period_days'] as num?)?.toInt() ?? 7).clamp(1, 90);
  final dates = [
    for (var i = period - 1; i >= 0; i--) today.subtract(Duration(days: i)),
  ];
  return (
    dates: dates,
    durations: [
      for (final date in dates) days[date.toIso8601String().substring(0, 10)],
    ],
  );
}

class _ListeningTrend extends StatefulWidget {
  const _ListeningTrend({
    super.key,
    required this.dates,
    required this.durations,
    required this.durationLabel,
  });

  final List<DateTime> dates;
  final List<int?> durations;
  final String Function(Object?) durationLabel;

  @override
  State<_ListeningTrend> createState() => _ListeningTrendState();
}

class _ListeningTrendState extends State<_ListeningTrend> {
  int? _selected;

  @override
  Widget build(BuildContext context) {
    const height = 144.0;
    final dates = widget.dates, durations = widget.durations;
    final durationLabel = widget.durationLabel;
    final maximum = durations.whereType<int>().fold(0, (a, b) => a > b ? a : b);
    final unit = maximum >= 60000 ? 60000 : 1000;
    final step = ((maximum + unit * 3 - 1) ~/ (unit * 3)) * unit;
    final labels = MaterialLocalizations.of(context);
    final shortDate = labels.formatShortMonthDay;
    final style = Theme.of(context).textTheme.labelSmall;
    final axisLabels = [
      for (final tick in [3, 2, 1, 0]) durationLabel(tick * step),
    ];
    final axisWidth = axisLabels
        .map((label) {
          final measure = TextPainter(
            text: TextSpan(text: label, style: style),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout();
          final width = measure.width;
          measure.dispose();
          return width;
        })
        .reduce((a, b) => a > b ? a : b)
        .ceilToDouble();
    final daysWithListening = [
      for (final (index, duration) in durations.indexed)
        if (duration != null)
          '${shortDate(dates[index])} ${durationLabel(duration)}',
    ];
    final selected = _selected;
    final selection = selected != null && selected < durations.length
        ? durations[selected]
        : null;
    return Semantics(
      label: '${context.croonText("收听趋势")}\n${daysWithListening.join('\n')}',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(context.croonText("收听时长"), style: style),
          const SizedBox(height: 4),
          Directionality(
            textDirection: TextDirection.ltr,
            child: Row(
              children: [
                SizedBox(
                  height: height + 12,
                  width: axisWidth,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      for (final label in axisLabels) Text(label, style: style),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SizedBox(
                    height: height,
                    child: LayoutBuilder(
                      builder: (context, constraints) => GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (event) {
                          final index =
                              (event.localPosition.dx /
                                      constraints.maxWidth *
                                      (durations.length - 1))
                                  .round()
                                  .clamp(0, durations.length - 1);
                          setState(
                            () => _selected = durations[index] == null
                                ? null
                                : index,
                          );
                        },
                        child: CustomPaint(
                          painter: _ListeningTrendPainter(
                            durations: durations,
                            maximum: step * 3,
                            line: context.colors.primary,
                            grid: context.colors.outlineVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Padding(
            padding: EdgeInsets.only(left: axisWidth + 8),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(shortDate(dates.first), style: style),
                  if (dates.length > 2)
                    Text(
                      shortDate(dates[(dates.length - 1) ~/ 2]),
                      style: style,
                    ),
                  if (dates.length > 1)
                    Text(shortDate(dates.last), style: style),
                ],
              ),
            ),
          ),
          Text(context.croonText("日期"), textAlign: TextAlign.end, style: style),
          if (selection != null)
            Text(
              '${shortDate(dates[selected!])} · ${durationLabel(selection)}',
            ),
        ],
      ),
    );
  }
}

class _ListeningTrendPainter extends CustomPainter {
  const _ListeningTrendPainter({
    required this.durations,
    required this.maximum,
    required this.line,
    required this.grid,
  });

  final List<int?> durations;
  final int maximum;
  final Color line, grid;

  @override
  void paint(Canvas canvas, Size size) {
    final guides = Paint()..color = grid;
    final stroke = Paint()
      ..color = line
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (var i = 0; i <= 3; i++) {
      final y = size.height * i / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), guides);
    }
    final points = [
      for (final (index, duration) in durations.indexed)
        if (duration != null)
          Offset(
            durations.length == 1
                ? size.width / 2
                : size.width * index / (durations.length - 1),
            size.height * (1 - duration / maximum),
          ),
    ];
    if (points.length > 1) {
      final trend = Path()..addPolygon(points, false);
      final area = Path.from(trend)
        ..lineTo(points.last.dx, size.height)
        ..lineTo(points.first.dx, size.height)
        ..close();
      canvas.drawPath(
        area,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [line.withValues(alpha: 0.28), line.withValues(alpha: 0)],
          ).createShader(Offset.zero & size),
      );
      canvas.drawPath(trend, stroke);
    }
    final marker = Paint()..color = line;
    for (final point in points) {
      canvas.drawCircle(point, 3, marker);
    }
  }

  @override
  bool shouldRepaint(covariant _ListeningTrendPainter oldDelegate) =>
      oldDelegate.durations != durations ||
      oldDelegate.maximum != maximum ||
      oldDelegate.line != line ||
      oldDelegate.grid != grid;
}

class _AboutPage extends StatefulWidget {
  const _AboutPage({required this.api});
  final CroonApi api;
  @override
  State<_AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<_AboutPage> {
  late final Future<PackageInfo> _clientInfo = PackageInfo.fromPlatform();
  late final Future<Map<String, dynamic>> _serverInfo = widget.api.get(
    '/about',
  );

  @override
  void initState() {
    super.initState();
    unawaited(UpdateNotice.instance.refresh());
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.croonText("关于"))),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text('沐声', style: Theme.of(context).textTheme.headlineMedium),
            const SizedBox(height: 16),
            FutureBuilder<PackageInfo>(
              future: _clientInfo,
              builder: (context, info) => ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.croonText("客户端版本")),
                subtitle: Text(
                  info.connectionState != ConnectionState.done
                      ? context.croonText("正在加载…")
                      : info.data?.version ?? context.croonText("无法获取"),
                ),
              ),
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
            if (Updater.supported)
              ListenableBuilder(
                listenable: UpdateNotice.instance,
                builder: (context, _) {
                  final info = UpdateNotice.instance.info;
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.system_update_alt),
                    title: Text(context.croonText("检查更新")),
                    subtitle: Text(
                      context.croonText(
                        Updater.target?.opensReleasePage == true
                            ? "前往 GitHub 下载"
                            : "从官方 Release 下载并覆盖安装",
                      ),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (info != null) ...[
                          Container(
                            key: const ValueKey('about-update-dot'),
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.error,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        const Icon(Icons.chevron_right),
                      ],
                    ),
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (_) => UpdateDialog(info: info),
                    ),
                  );
                },
              ),
            const SizedBox(height: 16),
            Text(
              context.croonText(
                "沐声 由个人开发和维护。沐声 原创部分的版权归项目作者所有。第三方组件遵循各自的开源许可证。",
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

  Future<void> _schedule(int id) async {
    final path = '/library/sources/$id/schedule';
    try {
      final job = await state.api.get(path);
      if (!mounted) return;
      const units = {10080: '周', 1440: '天', 60: '小时', 1: '分钟'};
      final interval = (job['interval_minutes'] as num).toInt();
      var enabled = interval > 0;
      var auto = job['auto_scrape'] == true;
      final minutes = enabled ? interval : 360;
      var unit = units.keys.firstWhere((n) => minutes % n == 0);
      var amount = (minutes ~/ unit).toString();
      final settings = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, update) {
            final value = int.tryParse(amount) ?? 0;
            final valid = value > 0 && value <= 525600 ~/ unit;
            return AlertDialog(
              title: Text(context.croonText("定时扫描")),
              scrollable: true,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(context.croonText("启用定时增量扫描")),
                    value: enabled,
                    onChanged: (v) => update(() => enabled = v),
                  ),
                  if (enabled) ...[
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            initialValue: amount,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: context.croonText("每隔"),
                              errorText: valid ? null : '1–${525600 ~/ unit}',
                            ),
                            onChanged: (v) => update(() => amount = v),
                          ),
                        ),
                        const SizedBox(width: 16),
                        DropdownButton<int>(
                          value: unit,
                          items: [
                            for (final entry in units.entries)
                              DropdownMenuItem(
                                value: entry.key,
                                child: Text(context.croonText(entry.value)),
                              ),
                          ],
                          onChanged: (v) => update(() => unit = v!),
                        ),
                      ],
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(context.croonText("扫描后自动增量刮削")),
                      subtitle: Text(
                        context.croonText("只刮削新增或替换的音频。同类刮削正在运行时，定时任务会顺延。"),
                      ),
                      value: auto,
                      onChanged: (v) => update(() => auto = v),
                    ),
                  ],
                  if (job['last_error']?.toString().isNotEmpty == true)
                    Text(job['last_error'].toString()),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(context.croonText("取消")),
                ),
                FilledButton(
                  onPressed: enabled && !valid
                      ? null
                      : () => Navigator.pop(context, <String, dynamic>{
                          'interval_minutes': enabled ? value * unit : 0,
                          'auto_scrape': enabled && auto,
                        }),
                  child: Text(context.croonText("保存")),
                ),
              ],
            );
          },
        ),
      );
      if (settings == null || !mounted) return;
      await state.api.request('PUT', path, body: settings);
      _notice("定时扫描设置已保存");
    } catch (e) {
      _notice("定时扫描设置失败：{0}", [e]);
    }
  }

  Future<void> _scan(int id, {bool full = false}) async {
    setState(() => scanning.add(id));
    try {
      final result = await state.api.request(
        'POST',
        '/library/sources/$id/scan',
        query: full ? {'mode': 'full'} : null,
        timeout: const Duration(minutes: 10),
      );
      await _reload();
      _notice("扫描完成，跳过 {0} 部未变作品。", [result['skipped'] ?? 0]);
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

  Widget _sourceCard(Map<String, dynamic> source) {
    final id = source['id'] as int;
    final kind = source['kind'] as String? ?? 'local';
    final enabled = source['enabled'] != false;
    final busy = scanning.contains(id);
    final path = source['root_path'] as String? ?? '';
    final scanDate = DateTime.tryParse(source['scanned_at'] as String? ?? '');
    final status = scanDate == null
        ? context.croonText("未扫描")
        : context.croonText("已扫描：{0}", [
            MaterialLocalizations.of(
              context,
            ).formatCompactDate(scanDate.toLocal()),
          ]);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: context.colors.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: context.colors.secondaryContainer,
              child: Icon(
                kind == 'webdav' ? Icons.cloud_outlined : Icons.folder_outlined,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${source['title']}',
                    style: Theme.of(context).textTheme.titleSmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (path.isNotEmpty)
                    Tooltip(
                      message: path,
                      child: Text(
                        path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  Text(
                    [
                      _sourceKind(context, kind),
                      enabled ? status : context.croonText("已停用"),
                    ].join(' · '),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            if (admin) ...[
              IconButton(
                tooltip: context.croonText("增量扫描"),
                onPressed: enabled && !busy ? () => _scan(id) : null,
                icon: busy
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sync),
              ),
              PopupMenuButton<String>(
                tooltip: context.croonText("更多"),
                enabled: !busy,
                onSelected: (action) {
                  if (action == 'full') {
                    unawaited(_scan(id, full: true));
                  } else if (action == 'schedule') {
                    unawaited(_schedule(id));
                  } else if (action == 'edit') {
                    unawaited(_edit(source));
                  } else {
                    unawaited(_delete(source));
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'full',
                    enabled: enabled,
                    child: Text(context.croonText("全量扫描")),
                  ),
                  PopupMenuItem(
                    value: 'schedule',
                    child: Text(context.croonText("定时扫描")),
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
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) {
      final groups = [
        for (final (type, label) in [('audiobook', "有声书"), ('music', "音乐")])
          (
            label: label,
            sources: state.sources.where(
              (item) => (item['content_type'] ?? 'audiobook') == type,
            ),
          ),
      ];
      return Scaffold(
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
            ? Center(
                child: admin
                    ? FilledButton.icon(
                        onPressed: _edit,
                        icon: const Icon(Icons.add),
                        label: Text(context.croonText("添加媒体源")),
                      )
                    : Text(context.croonText("暂无媒体源")),
              )
            : Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: RefreshIndicator(
                    onRefresh: _reload,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                      children: [
                        for (final group in groups)
                          if (group.sources.isNotEmpty) ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
                              child: Text(
                                context.croonText(group.label),
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                            ...group.sources.map(_sourceCard),
                          ],
                      ],
                    ),
                  ),
                ),
              ),
      );
    },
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
  bool _pickingFolder = false;
  String? _error;

  bool get _editing => widget.source != null;

  bool get _canPickFolder {
    if (kIsWeb || _kind == 'webdav') return false;
    return switch (defaultTargetPlatform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => const {
        'localhost',
        '127.0.0.1',
        '::1',
      }.contains(widget.api.baseUri.host),
      _ => false,
    };
  }

  @override
  void dispose() {
    for (final controller in [_title, _path, _username, _password]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _pickFolder() async {
    setState(() {
      _pickingFolder = true;
      _error = null;
    });
    try {
      final current = _path.text.trim();
      final selected = await getDirectoryPath(
        initialDirectory: current.isEmpty ? null : current,
      );
      if (mounted && selected != null) _path.text = selected;
    } catch (e) {
      if (mounted) _error = context.croonText("打开失败：{0}", [e]);
    } finally {
      if (mounted) setState(() => _pickingFolder = false);
    }
  }

  Future<void> _save() async {
    if (_saving || _pickingFolder || !_form.currentState!.validate()) return;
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
    Widget? suffixIcon,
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
        suffixIcon: suffixIcon,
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
      onChanged: _saving || _pickingFolder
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
                  disabled: _pickingFolder,
                  suffixIcon: _canPickFolder
                      ? IconButton(
                          icon: const Icon(Icons.folder_open_outlined),
                          tooltip: context.croonText("选择"),
                          onPressed: _saving || _pickingFolder
                              ? null
                              : _pickFolder,
                        )
                      : null,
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
                  onPressed: _saving || _pickingFolder ? null : _save,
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
