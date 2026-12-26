import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'book_credits.dart';
import 'client_state.dart';
import 'localization.dart';
import 'scrape.dart';

typedef AppliedWorkScrape = ({Work work, String coverUrl});

/// 打开一本书的刮削面板，返回服务端保存后的作品和刚选中的封面。
Future<AppliedWorkScrape?> showWorkScrapeSheet(
  BuildContext context,
  CroonApi api, {
  required int workId,
  required String title,
}) {
  return showModalBottomSheet<AppliedWorkScrape>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _WorkScrapeSheet(api: api, workId: workId, title: title),
  );
}

/// 客户端里的刮削页：只读插件列表、批量刮削和失败清单。
///
/// 插件安装和配置仍然只在网页端做，这里只给管理员看一眼「装了什么、
/// 能不能用」，再顺手把失败的那几本重刮掉。
class ScrapePage extends StatefulWidget {
  const ScrapePage({
    super.key,
    required this.state,
    this.contentType = 'audiobook',
    this.workId = 0,
    this.workTitle = '',
  });

  final ClientState state;
  final String contentType;

  /// 大于 0 时只看这个作品，批量也只跑它。
  final int workId;
  final String workTitle;

  @override
  State<ScrapePage> createState() => _ScrapePageState();
}

class _ScrapePageState extends State<ScrapePage> with WidgetsBindingObserver {
  bool _hidden = false;
  late final ScrapeTools _tools = ScrapeTools(widget.state.api);
  late String _type = widget.contentType;
  var _plugins = const <ScrapePlugin>[];
  var _failures = const <ScrapeFailure>[];
  ScrapeBatch? _batch;
  Timer? _poll;
  bool _loading = true, _starting = false, _incremental = false;
  bool _scanFirst = false;
  String? _error;

  bool get _music => _type == 'music';
  bool get _running => _batch?.running == true;
  List<ScrapePlugin> get _availablePlugins => _plugins
      .where((p) => p.enabled && p.contentType == _type)
      .toList(growable: false);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) return;
    _hidden = state != AppLifecycleState.resumed;
    _syncPoll();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    super.dispose();
  }

  void _notice(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final plugins = await _tools.plugins();
      final failures = await _tools.failures(_type, workId: widget.workId);
      final batch = await _tools.batch(_type, workId: widget.workId);
      if (!mounted) return;
      setState(() {
        _plugins = plugins;
        _failures = failures;
        _batch = batch;
      });
      _syncPoll();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadFailures() async {
    try {
      final failures = await _tools.failures(_type, workId: widget.workId);
      if (mounted) setState(() => _failures = failures);
    } catch (_) {
      // 列表刷新失败不影响页面本身。
    }
  }

  void _syncPoll() {
    if (!_hidden && _running && _poll == null) {
      _poll = Timer.periodic(
        const Duration(seconds: 1),
        (_) => unawaited(_pollBatch()),
      );
    } else if (_hidden || !_running) {
      _poll?.cancel();
      _poll = null;
    }
  }

  Future<void> _pollBatch() async {
    if (!mounted) return;
    try {
      final batch = await _tools.batch(_type, workId: widget.workId);
      if (!mounted) return;
      final wasRunning = _running;
      setState(() => _batch = batch);
      _syncPoll();
      if (wasRunning && batch?.running != true) {
        if (_music && (batch?.matched ?? 0) > 0) {
          unawaited(widget.state.checkMusicLibraryRevision(force: true));
        }
        await _loadFailures();
      }
    } catch (_) {
      // 网络抖一下就等下一拍，别把正在跑的任务显示成失败。
    }
  }

  bool _cancelling = false;
  Future<void> _cancel() async {
    setState(() => _cancelling = true);
    try {
      await _tools.cancelBatch(_batch!.id);
      await _pollBatch();
    } catch (e) {
      if (mounted) _notice(context.croonText("操作失败：{0}", [e]));
    } finally {
      if (mounted) setState(() => _cancelling = false);
    }
  }

  Future<void> _start() async {
    if (_starting || _running) return;
    if (_availablePlugins.isEmpty) {
      _notice(context.croonText("没有适用于此类型的已启用插件"));
      return;
    }
    setState(() => _starting = true);
    try {
      final batch = await _tools.startBatch(
        contentType: _type,
        workId: widget.workId,
        incremental: _incremental,
        scanFirst: _scanFirst,
        // 音乐是逐首请求插件，限制并发，避免把插件那边打出限流。
        parallel: _music ? 2 : 1,
      );
      if (!mounted) return;
      setState(() => _batch = batch);
      _syncPoll();
    } on ApiException catch (e) {
      _notice(e.message);
    } catch (e) {
      _notice(context.croonText("操作失败：{0}", [e]));
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _retry(ScrapeFailure failure) async {
    if (failure.isTrack) {
      try {
        final result = await _tools.scrapeTrack(failure.trackId);
        if (!mounted) return;
        if (result['matched'] == true) {
          unawaited(widget.state.checkMusicLibraryRevision(force: true));
        }
        _notice(
          result['matched'] == true
              ? context.croonText("刮削完成")
              : (result['reason']?.toString() ?? context.croonText("没有匹配的结果")),
        );
        await _loadFailures();
        unawaited(widget.state.refresh());
      } on ApiException catch (e) {
        _notice(e.message);
      } catch (e) {
        if (mounted) _notice(context.croonText("操作失败：{0}", [e]));
      }
      return;
    }
    final applied = await showWorkScrapeSheet(
      context,
      widget.state.api,
      workId: failure.workId,
      title: failure.title,
    );
    if (applied == null || !mounted) return;
    widget.state.applyScrapedWork(applied.work);
    await _loadFailures();
  }

  /// 名字刮不对的时候就地改名再刮，不用回网页端。
  Future<void> _rename(ScrapeFailure failure) async {
    final controller = TextEditingController(text: failure.title);
    final title = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(dialog.croonText("修改名称")),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(labelText: dialog.croonText("标题")),
          onSubmitted: (value) => Navigator.pop(dialog, value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(dialog.croonText("取消")),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, controller.text.trim()),
            child: Text(dialog.croonText("保存")),
          ),
        ],
      ),
    );
    if (!mounted || title == null || title.isEmpty) return;
    if (title == failure.title.trim()) return;
    try {
      await widget.state.api.request(
        'PATCH',
        '/works/${failure.workId}',
        body: {'title': title},
      );
      await _loadFailures();
      if (!mounted) return;
      final applied = await showWorkScrapeSheet(
        context,
        widget.state.api,
        workId: failure.workId,
        title: title,
      );
      if (applied == null || !mounted) return;
      widget.state.applyScrapedWork(applied.work);
      await _loadFailures();
    } on ApiException catch (e) {
      _notice(e.message);
    } catch (e) {
      if (mounted) _notice(context.croonText("操作失败：{0}", [e]));
    }
  }

  String _progressText() {
    final batch = _batch!;
    final summary = context.croonText("成功 {0} · 未匹配 {1} · 失败 {2}", [
      batch.matched,
      batch.missed,
      batch.failed,
    ]);
    String text;
    if (batch.cancelled) {
      text =
          '${context.croonText(batch.running ? "正在取消刮削…" : "刮削已取消")} · $summary';
    } else if (batch.scanning) {
      text = context.croonText("正在同步媒体库…");
    } else if (batch.running) {
      text = _music
          ? context.croonText("{0}/{1} · 同时处理 {2} 项", [
              batch.done,
              batch.total,
              batch.active,
            ])
          : context.croonText("{0}/{1} · 正在刮削《{2}》", [
              batch.done,
              batch.total,
              batch.current.isEmpty ? '…' : batch.current,
            ]);
    } else if (batch.error.isNotEmpty) {
      text = '$summary · ${batch.error}';
    } else if (batch.total == 0) {
      text = context.croonText("暂无待刮削项目");
    } else {
      text = '${context.croonText("刮削完成")} · $summary';
    }
    if (batch.automatic) {
      text = '${context.croonText("自动增量刮削")} · $text';
    }
    if (batch.skipped > 0) {
      text += ' · ${context.croonText("已跳过 {0} 项", [batch.skipped])}';
    }
    return text;
  }

  @override
  Widget build(BuildContext context) {
    final pages = widget.workId > 0;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          pages ? context.croonText("刮削") : context.croonText("刮削与插件"),
        ),
        actions: [
          IconButton(
            tooltip: context.croonText("刷新"),
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                _batchCard(pages),
                if (!pages) ...[
                  _sectionTitle(context.croonText("插件")),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                    child: Text(
                      context.croonText("插件由服务器管理员在网页端安装和配置。"),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (_plugins.isEmpty)
                    _empty(context.croonText("暂无插件"))
                  else
                    ..._plugins.map(_pluginCard),
                ],
                _sectionTitle(context.croonText("失败清单")),
                if (_failures.isEmpty)
                  _empty(context.croonText("暂无失败项"))
                else
                  ..._failures.map(_failureCard),
              ],
            ),
    );
  }

  Widget _sectionTitle(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );

  Widget _empty(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );

  Widget _batchCard(bool scoped) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (scoped)
              Text(
                widget.workTitle,
                style: Theme.of(context).textTheme.titleMedium,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              )
            else
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(
                    value: 'audiobook',
                    label: Text(context.croonText("有声书")),
                    icon: const Icon(Icons.menu_book_outlined),
                  ),
                  ButtonSegment(
                    value: 'music',
                    label: Text(context.croonText("音乐")),
                    icon: const Icon(Icons.music_note_outlined),
                  ),
                ],
                selected: {_type},
                showSelectedIcon: false,
                onSelectionChanged: _running
                    ? null
                    : (value) {
                        setState(() {
                          _type = value.first;
                          _batch = null;
                        });
                        unawaited(_load());
                      },
              ),
            const SizedBox(height: 8),
            if (!scoped)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.croonText("刮削前先同步媒体库")),
                value: _scanFirst,
                onChanged: _running || _starting
                    ? null
                    : (value) => setState(() => _scanFirst = value),
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.croonText("增量刮削")),
              value: _incremental,
              onChanged: _running
                  ? null
                  : (value) => setState(() => _incremental = value),
            ),
            const SizedBox(height: 4),
            if (_availablePlugins.isEmpty) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  context.croonText("没有适用于此类型的已启用插件"),
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: scheme.error),
                ),
              ),
            ],
            FilledButton.icon(
              onPressed: _starting || _running || _availablePlugins.isEmpty
                  ? null
                  : _start,
              icon: const Icon(Icons.auto_fix_high_outlined),
              label: Text(
                _starting || _running
                    ? context.croonText("刮削中…")
                    : context.croonText("开始刮削"),
              ),
            ),
            if (_running &&
                !_batch!.automatic &&
                !_batch!.cancelled &&
                _batch!.id.isNotEmpty)
              OutlinedButton.icon(
                onPressed: _cancelling ? null : _cancel,
                icon: const Icon(Icons.stop_circle_outlined),
                label: Text(context.croonText("取消刮削")),
              ),
            if (_batch != null) ...[
              const SizedBox(height: 14),
              LinearProgressIndicator(
                value: _batch!.running || _batch!.total > 0
                    ? _batch!.fraction
                    : null,
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: 8),
              Text(
                _progressText(),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _pluginCard(ScrapePlugin plugin) {
    final scheme = Theme.of(context).colorScheme;
    final detail = plugin.kind == 'wasm'
        ? 'WASM · ${(plugin.wasmSize / 1024).ceil().clamp(1, 1 << 20)} KB'
        : 'HTTP · ${plugin.baseUrl}';
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: scheme.surfaceContainerLow,
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: scheme.secondaryContainer,
          child: Icon(
            plugin.kind == 'wasm'
                ? Icons.extension_outlined
                : Icons.cloud_outlined,
          ),
        ),
        title: Row(
          children: [
            Flexible(
              child: Text(
                plugin.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (plugin.isDefault) ...[
              const SizedBox(width: 8),
              _tag(context.croonText("默认"), scheme.primaryContainer),
            ],
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(
              [
                plugin.music
                    ? context.croonText("音乐")
                    : context.croonText("有声书"),
                plugin.enabled
                    ? context.croonText("已启用")
                    : context.croonText("已停用"),
              ].join(' · '),
            ),
          ],
        ),
        trailing: Icon(
          plugin.enabled ? Icons.check_circle_outline : Icons.block,
          color: plugin.enabled
              ? scheme.primary
              : scheme.onSurfaceVariant.withValues(alpha: .6),
        ),
      ),
    );
  }

  Widget _tag(String text, Color background) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: Theme.of(
          context,
        ).textTheme.labelSmall?.copyWith(color: scheme.onPrimaryContainer),
      ),
    );
  }

  Widget _failureCard(ScrapeFailure failure) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: scheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    failure.displayTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  if (failure.reason.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        failure.reason,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            IconButton(
              tooltip: context.croonText("重试"),
              onPressed: () => unawaited(_retry(failure)),
              icon: const Icon(Icons.refresh),
            ),
            if (!failure.isTrack)
              IconButton(
                tooltip: context.croonText("修改名称"),
                onPressed: () => unawaited(_rename(failure)),
                icon: const Icon(Icons.edit_outlined),
              ),
          ],
        ),
      ),
    );
  }
}

class _WorkScrapeSheet extends StatefulWidget {
  const _WorkScrapeSheet({
    required this.api,
    required this.workId,
    required this.title,
  });

  final CroonApi api;
  final int workId;
  final String title;

  @override
  State<_WorkScrapeSheet> createState() => _WorkScrapeSheetState();
}

class _WorkScrapeSheetState extends State<_WorkScrapeSheet> {
  late final ScrapeTools _tools = ScrapeTools(widget.api);
  var _candidates = const <ScrapeCandidate>[];
  var _failures = const <String>[];
  bool _loading = true;
  int? _applying;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _tools.scrapeWork(widget.workId);
      if (!mounted) return;
      setState(() {
        _candidates = result.candidates;
        _failures = result.failures;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _apply(ScrapeCandidate candidate, int index) async {
    if (_applying != null) return;
    setState(() => _applying = index);
    try {
      final saved = await _tools.applyWork(widget.workId, candidate);
      if (mounted) {
        Navigator.pop(context, (
          work: saved,
          coverUrl: saved.cover ? candidate.coverUrl : '',
        ));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _applying = null);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.croonText("操作失败：{0}", [e]))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final height = MediaQuery.sizeOf(context).height * .72;
    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.title,
              style: Theme.of(context).textTheme.titleMedium,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            Text(
              _loading ? context.croonText("刮削中…") : context.croonText("选择结果"),
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _candidates.isEmpty
                  ? ListView(
                      children: [
                        if (_error != null)
                          Text(_error!, style: TextStyle(color: scheme.error)),
                        if (_error == null)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Text(
                              context.croonText("没有匹配的结果"),
                              textAlign: TextAlign.center,
                              style: TextStyle(color: scheme.onSurfaceVariant),
                            ),
                          ),
                        for (final reason in _failures)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Text(
                              reason,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ),
                        const SizedBox(height: 12),
                        Center(
                          child: OutlinedButton.icon(
                            onPressed: _run,
                            icon: const Icon(Icons.refresh),
                            label: Text(context.croonText("重试")),
                          ),
                        ),
                      ],
                    )
                  : ListView.separated(
                      itemCount: _candidates.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final candidate = _candidates[index];
                        return _BookCandidateCard(
                          candidate: candidate,
                          busy: _applying == index,
                          onTap: _applying == null
                              ? () => unawaited(_apply(candidate, index))
                              : null,
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BookCandidateCard extends StatelessWidget {
  const _BookCandidateCard({
    required this.candidate,
    required this.busy,
    required this.onTap,
  });

  final ScrapeCandidate candidate;
  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hasCredit =
        candidate.author.isNotEmpty || candidate.narrator.isNotEmpty;
    return Material(
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _ScrapeCandidateCover(candidate.coverUrl),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Tooltip(
                            message: candidate.title,
                            child: Text(
                              candidate.displayTitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                        if (busy)
                          const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          Icon(
                            Icons.chevron_right,
                            color: colors.primary,
                            size: 20,
                          ),
                      ],
                    ),
                    if (hasCredit) ...[
                      const SizedBox(height: 6),
                      BookCredits(
                        author: candidate.author,
                        narrator: candidate.narrator,
                      ),
                    ],
                    if (candidate.preview.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        candidate.preview,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          height: 1.5,
                        ),
                      ),
                    ],
                    if (candidate.plugin.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.primaryContainer,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          child: Text(
                            candidate.sourceLabel,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colors.onPrimaryContainer,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ScrapeCandidateCover extends StatelessWidget {
  const _ScrapeCandidateCover(this.url);

  final String url;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
      color: colors.secondaryContainer,
      child: Center(
        child: Icon(Icons.headphones, color: colors.onSecondaryContainer),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 72,
        height: 94,
        child: scrapeCoverPreview(url, fallback: () => placeholder),
      ),
    );
  }
}

/// Reuses the candidate image already decoded in the result list while the
/// saved cover is fetched from the server.
Widget scrapeCoverPreview(String url, {required Widget Function() fallback}) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return fallback();
  }
  return Image.network(
    uri.toString(),
    fit: BoxFit.cover,
    webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
    frameBuilder: (_, child, frame, _) => frame == null ? fallback() : child,
    errorBuilder: (_, _, _) => fallback(),
  );
}
