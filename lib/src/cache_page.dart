import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'audio_cache.dart';
import 'chapter_label.dart';
import 'client_state.dart';
import 'localization.dart';

Future<void> cacheTrack(
  BuildContext context,
  ClientState state,
  Work work,
  Track track,
) async {
  try {
    await state.cache.enqueue(work, track);
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$error')));
    }
  }
}

class TrackCacheButton extends StatelessWidget {
  const TrackCacheButton({
    super.key,
    required this.state,
    required this.work,
    required this.track,
  });
  final ClientState state;
  final Work work;
  final Track track;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state.cache,
    builder: (context, _) {
      final cache = state.cache;
      if (!cache.available) return const SizedBox.shrink();
      final cached = cache.contains(track.id);
      final downloading = cache.downloading(track.id);
      final progress = cache.progressFor(track.id);
      return IconButton(
        tooltip: cached
            ? context.croonText("已缓存")
            : downloading
            ? progress == null
                  ? context.croonText("正在缓存")
                  : context.croonText("正在缓存 · {0}%", [(progress * 100).round()])
            : context.croonText("缓存音轨"),
        icon: downloading
            ? SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  value: progress,
                ),
              )
            : Icon(cached ? Icons.download_done : Icons.download_outlined),
        onPressed: cached || downloading
            ? null
            : () => cacheTrack(context, state, work, track),
      );
    },
  );
}

class CachePage extends StatelessWidget {
  const CachePage({
    super.key,
    required this.state,
    required this.open,
    this.offlineAction,
  });
  final ClientState state;
  final Future<void> Function(CachedTrack track) open;
  final VoidCallback? offlineAction;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        state.offline ? context.croonText("离线缓存") : context.croonText("缓存管理"),
      ),
      actions: [
        if (offlineAction != null)
          TextButton(
            onPressed: offlineAction,
            child: Text(context.croonText("切换账号")),
          ),
      ],
    ),
    body: ListenableBuilder(
      listenable: state.cache,
      builder: (context, _) {
        final cache = state.cache;
        if (!cache.initialized) {
          return const Center(child: CircularProgressIndicator());
        }
        if (!cache.available) {
          return Center(
            child: Text(cache.error ?? context.croonText("此平台不支持音频离线缓存。")),
          );
        }
        final activeId = cache.activeId;
        final waiting = cache.pendingCount - (activeId == null ? 0 : 1);
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            ListTile(title: Text(context.croonText("有声书缓存策略"))),
            SwitchListTile(
              title: Text(context.croonText("自动缓存后续章节")),
              subtitle: Text(context.croonText("听完一集后自动清理这一集的缓存。")),
              value: cache.autoEnabled,
              onChanged: (value) =>
                  _perform(context, () => cache.setPolicy(enabled: value)),
            ),
            SwitchListTile(
              title: Text(context.croonText("加载完成后预缓存下一集")),
              subtitle: Text(context.croonText("关闭自动缓存后续章节时，只预缓存下一集。")),
              value: cache.prefetchNext,
              onChanged: (value) =>
                  _perform(context, () => cache.setPolicy(prefetchNext: value)),
            ),
            SwitchListTile(
              title: Text(context.croonText("允许使用蜂窝网络缓存")),
              subtitle: Text(context.croonText("Wi-Fi 和有线网络不受此设置限制。")),
              value: cache.allowCellular,
              onChanged: (value) => _perform(context, () async {
                await Future.wait([
                  cache.setPolicy(allowCellular: value),
                  state.podcastCache.setPolicy(allowCellular: value),
                ]);
              }),
            ),
            ListTile(
              title: Text(context.croonText("自动缓存集数")),
              subtitle: cache.cellularBlocked
                  ? Text(context.croonText("蜂窝网络缓存已关闭"))
                  : null,
              trailing: DropdownButton<int>(
                value: cache.episodeCount,
                items: List.generate(
                  20,
                  (i) => DropdownMenuItem(
                    value: i + 1,
                    child: Text(context.croonText("{0} 集", [i + 1])),
                  ),
                ),
                onChanged: !cache.autoEnabled
                    ? null
                    : (value) {
                        if (value != null) {
                          _perform(
                            context,
                            () => cache.setPolicy(count: value),
                          );
                        }
                      },
              ),
            ),
            ListTile(
              title: Text(context.croonText("有声书自动缓存上限")),
              trailing: DropdownButton<int>(
                value: cache.autoLimitMiB,
                items: [
                  for (final mb in [128, 256, 512, 1024, 2048, 4096, 8192])
                    DropdownMenuItem(
                      value: mb,
                      child: Text(_size(mb * 1024 * 1024)),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) {
                    _perform(context, () => cache.setPolicy(limitMiB: value));
                  }
                },
              ),
            ),
            ListTile(
              title: Text(
                context.croonText("缓存占用 {0}", [_size(cache.bytesUsed)]),
              ),
              subtitle: Text(
                cache.freeBytes == null
                    ? context.croonText("设备剩余空间不可用")
                    : context.croonText("设备剩余 {0}", [_size(cache.freeBytes!)]),
              ),
            ),
            if (activeId != null)
              ListTile(
                title: Text(
                  context.croonText("正在缓存 · {0}", [cache.activeTitle]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    LinearProgressIndicator(value: cache.progressFor(activeId)),
                    const SizedBox(height: 4),
                    Text(
                      (cache.activeTotal ?? 0) > 0
                          ? '${_size(cache.activeBytes)} / ${_size(cache.activeTotal!)}'
                          : context.croonText("已下载 {0}", [
                              _size(cache.activeBytes),
                            ]),
                    ),
                  ],
                ),
                trailing: IconButton(
                  onPressed: () => cache.cancel(activeId),
                  tooltip: context.croonText("取消缓存"),
                  icon: const Icon(Icons.close),
                ),
              ),
            if (waiting > 0)
              ListTile(title: Text(context.croonText("{0} 个等待缓存", [waiting]))),
            if (cache.error != null)
              ListTile(
                title: Text(cache.error!),
                trailing: cache.canRetry && !state.offline
                    ? TextButton(
                        onPressed: () => _perform(context, cache.retry),
                        child: Text(context.croonText("重试")),
                      )
                    : null,
              ),
            const Divider(),
            _items(
              context,
              false,
              cache.entries.where((e) => e.work.contentType == 'audiobook'),
            ),
            _items(
              context,
              true,
              cache.entries.where((e) => e.work.contentType == 'music'),
            ),
          ],
        );
      },
    ),
  );

  Widget _items(
    BuildContext context,
    bool music,
    Iterable<CachedTrack> entries,
  ) {
    final label = music ? context.croonText("音乐") : context.croonText("有声书");
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          title: Text('$label · ${entries.length}'),
          trailing: entries.isEmpty
              ? null
              : TextButton(
                  onPressed: () =>
                      _perform(context, () => _deleteBatch(context, entries)),
                  child: Text(context.croonText("批量移除")),
                ),
          subtitle: music
              ? Text(context.croonText("已缓存的歌曲可重复播放，可手动移除。"))
              : null,
        ),
        if (entries.isEmpty) ListTile(title: Text(context.croonText("暂无缓存"))),
        for (final entry in entries)
          ListTile(
            leading: Icon(music ? Icons.music_note : Icons.headphones),
            title: Text(
              music
                  ? entry.track.title
                  : chapterLabel(context, trackNumber(entry.track, 0)),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              '${bookName(entry.work)} · ${(entry.bytes / (1024 * 1024)).toStringAsFixed(1)} MB',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: IconButton(
              tooltip: context.croonText("移除缓存"),
              icon: const Icon(Icons.delete_outline),
              onPressed: () => _perform(context, () async {
                final id = entry.track.id;
                if (state.usesCurrentCache(id)) {
                  final confirmed = await _confirmDelete(
                    context,
                    context.croonText("移除当前音轨的缓存？"),
                    includesCurrent: true,
                  );
                  if (!confirmed || !context.mounted) return;
                }
                await state.removeCachedTrack(id);
              }),
            ),
            onTap: () => _perform(context, () => open(entry)),
          ),
      ],
    );
  }

  String _size(int bytes) => bytes >= 1024 * 1024 * 1024
      ? '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB'
      : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

  Future<void> _deleteBatch(
    BuildContext context,
    Iterable<CachedTrack> entries,
  ) async {
    final ids = entries.map((entry) => entry.track.id).toSet();
    final current = ids.where(state.usesCurrentCache).firstOrNull;
    final confirmed = await _confirmDelete(
      context,
      context.croonText("{0} 项已缓存，是否移除？", [ids.length]),
      includesCurrent: current != null,
    );
    if (!confirmed || !context.mounted) return;
    if (current != null && ids.remove(current)) {
      await state.removeCachedTrack(current);
    }
    for (final id in ids) {
      await state.removeCachedTrack(id);
    }
  }

  Future<bool> _confirmDelete(
    BuildContext context,
    String title, {
    required bool includesCurrent,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(title),
          content: includesCurrent
              ? Text(
                  context.croonText(
                    state.offline
                        ? "当前处于离线状态，移除此缓存会停止播放。"
                        : "将重新加载在线音频，并恢复到当前播放位置。",
                  ),
                )
              : null,
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(context.croonText("取消")),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(context.croonText("移除")),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _perform(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    try {
      await action();
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }
}
