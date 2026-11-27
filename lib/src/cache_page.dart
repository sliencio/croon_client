import 'package:flutter/material.dart';

import 'api.dart';
import 'audio_cache.dart';
import 'client_state.dart';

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
      return IconButton(
        tooltip: cached
            ? '已缓存'
            : downloading
            ? '正在缓存'
            : '缓存音轨',
        icon: downloading
            ? const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Icon(cached ? Icons.download_done : Icons.download_outlined),
        onPressed: cached || downloading
            ? null
            : () async {
                try {
                  await cache.enqueue(work, track);
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(SnackBar(content: Text('$e')));
                  }
                }
              },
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
    this.logout,
  });
  final ClientState state;
  final Future<void> Function(CachedTrack track) open;
  final VoidCallback? offlineAction, logout;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(state.offline ? '离线缓存' : '缓存管理'),
      actions: [
        if (offlineAction != null)
          TextButton(
            onPressed: offlineAction,
            child: Text(state.sessionExpired ? '重新登录' : '连接其他服务器'),
          ),
        if (logout != null)
          IconButton(
            onPressed: logout,
            tooltip: '退出登录',
            icon: const Icon(Icons.logout),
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
          return Center(child: Text(cache.error ?? '此平台不支持音频离线缓存。'));
        }
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            const ListTile(title: Text('有声书缓存策略')),
            SwitchListTile(
              title: const Text('Wi-Fi 下自动缓存后续章节'),
              subtitle: const Text('听完一集后自动清理这一集的缓存。'),
              value: cache.autoEnabled,
              onChanged: (value) =>
                  _perform(context, () => cache.setPolicy(enabled: value)),
            ),
            ListTile(
              title: const Text('自动缓存集数'),
              subtitle: Text(cache.onWifi ? '当前已连接 Wi-Fi' : '连接 Wi-Fi 后开始自动缓存'),
              trailing: DropdownButton<int>(
                value: cache.episodeCount,
                items: List.generate(
                  20,
                  (i) =>
                      DropdownMenuItem(value: i + 1, child: Text('${i + 1} 集')),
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
              title: const Text('有声书自动缓存上限'),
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
              title: Text('缓存占用 ${_size(cache.bytesUsed)}'),
              subtitle: Text(
                cache.freeBytes == null
                    ? '设备剩余空间不可用'
                    : '设备剩余 ${_size(cache.freeBytes!)}',
              ),
            ),
            if (cache.activeTitle != null)
              ListTile(
                title: Text(
                  '正在缓存 · ${cache.activeTitle}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: LinearProgressIndicator(
                  value: (cache.activeTotal ?? 0) > 0
                      ? (cache.activeBytes / cache.activeTotal!).clamp(0.0, 1.0)
                      : null,
                ),
                trailing: IconButton(
                  onPressed: () => cache.cancel(cache.activeId!),
                  tooltip: '取消缓存',
                  icon: const Icon(Icons.close),
                ),
              ),
            if (cache.pendingCount > 1)
              ListTile(title: Text('${cache.pendingCount - 1} 个等待缓存')),
            if (cache.error != null)
              ListTile(
                title: Text(cache.error!),
                trailing: cache.canRetry && !state.offline
                    ? TextButton(
                        onPressed: () => _perform(context, cache.retry),
                        child: const Text('重试'),
                      )
                    : null,
              ),
            const Divider(),
            _items(
              context,
              '有声书',
              cache.entries.where((e) => e.work.contentType == 'audiobook'),
            ),
            _items(
              context,
              '音乐',
              cache.entries.where((e) => e.work.contentType == 'music'),
            ),
          ],
        );
      },
    ),
  );

  Widget _items(
    BuildContext context,
    String label,
    Iterable<CachedTrack> entries,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ListTile(
        title: Text('$label · ${entries.length}'),
        trailing: entries.isEmpty
            ? null
            : TextButton(
                onPressed: () => _perform(
                  context,
                  () => _deleteBatch(context, label, entries),
                ),
                child: const Text('批量移除'),
              ),
        subtitle: label == '音乐' ? const Text('已缓存的歌曲可重复播放，可手动移除。') : null,
      ),
      if (entries.isEmpty) const ListTile(title: Text('暂无缓存')),
      for (final entry in entries)
        ListTile(
          leading: Icon(label == '音乐' ? Icons.music_note : Icons.headphones),
          title: Text(
            entry.track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            '${entry.work.title} · ${(entry.bytes / (1024 * 1024)).toStringAsFixed(1)} MB',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: IconButton(
            tooltip: '移除缓存',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _perform(context, () async {
              if (state.currentTrack?.id == entry.track.id &&
                  !state.playbackEnded) {
                throw StateError('请先切换音轨再移除当前缓存');
              }
              await state.cache.remove(entry.track.id);
            }),
          ),
          onTap: () => _perform(context, () => open(entry)),
        ),
    ],
  );

  String _size(int bytes) => bytes >= 1024 * 1024 * 1024
      ? '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB'
      : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

  Future<void> _deleteBatch(
    BuildContext context,
    String label,
    Iterable<CachedTrack> entries,
  ) async {
    final ids = entries
        .map((entry) => entry.track.id)
        .where((id) => id != state.currentTrack?.id || state.playbackEnded)
        .toList();
    if (ids.isEmpty) throw StateError('请先切换音轨再移除当前缓存');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('移除 ${ids.length} 个$label缓存？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    for (final id in ids) {
      if (id != state.currentTrack?.id || state.playbackEnded) {
        await state.cache.remove(id);
      }
    }
  }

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
