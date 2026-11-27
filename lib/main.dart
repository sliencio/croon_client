import 'dart:async';
import 'package:flutter/material.dart';
import 'src/api.dart';
import 'src/client_state.dart';

void main() => runApp(const CroonApp());
const ink = Color(0xff243a32);
const green = Color(0xff386957);
const muted = Color(0xff74877c);
const paper = Color(0xfff6f6f0);
const soft = Color(0xffe5ede5);

class CroonApp extends StatelessWidget {
  const CroonApp({super.key, this.apiFactory});
  final CroonApi Function(Uri)? apiFactory;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Croon',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: green, surface: paper),
      scaffoldBackgroundColor: paper,
      appBarTheme: const AppBarTheme(
        backgroundColor: paper,
        foregroundColor: ink,
      ),
      textTheme: ThemeData.light().textTheme.apply(
        bodyColor: ink,
        displayColor: ink,
      ),
    ),
    home: LoginPage(apiFactory: apiFactory),
  );
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, this.apiFactory});
  final CroonApi Function(Uri)? apiFactory;
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final address = TextEditingController(),
      handle = TextEditingController(),
      secret = TextEditingController();
  bool busy = false;
  String? error;
  @override
  void dispose() {
    address.dispose();
    handle.dispose();
    secret.dispose();
    super.dispose();
  }

  Future<void> login() async {
    CroonApi? api;
    try {
      final uri = CroonApi.parseAddress(address.text);
      if (handle.text.trim().isEmpty || secret.text.isEmpty) {
        throw const FormatException('请输入账号和密码');
      }
      setState(() {
        busy = true;
        error = null;
      });
      api = widget.apiFactory?.call(uri) ?? CroonApi(uri);
      await api.login(handle.text.trim(), secret.text);
      if (!mounted) {
        api.close();
        return;
      }
      secret.clear();
      final state = ClientState(api);
      unawaited(state.refresh());
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => ClientShell(state: state)),
      );
    } catch (e) {
      api?.close();
      if (mounted) setState(() => error = '连接失败：$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(28),
            children: [
              const Text(
                '听',
                style: TextStyle(
                  color: green,
                  fontSize: 42,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                '连接你的声音',
                style: TextStyle(fontSize: 27, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              const Text('输入 Croon 服务端地址与账号', style: TextStyle(color: muted)),
              const SizedBox(height: 28),
              TextField(
                controller: address,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: '服务器地址',
                  hintText: 'https://example.com',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: handle,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: '账号',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: secret,
                obscureText: true,
                onSubmitted: (_) {
                  if (!busy) login();
                },
                decoration: const InputDecoration(
                  labelText: '密码',
                  border: OutlineInputBorder(),
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Text(
                    error!,
                    style: const TextStyle(color: Colors.red),
                  ),
                ),
              const SizedBox(height: 22),
              FilledButton(
                onPressed: busy ? null : login,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(busy ? '正在连接…' : '登录'),
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                '账号仅保存在当前会话。公网连接建议使用 HTTPS。',
                style: TextStyle(color: muted, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class ClientShell extends StatefulWidget {
  const ClientShell({super.key, required this.state});
  final ClientState state;
  @override
  State<ClientShell> createState() => _ClientShellState();
}

class _ClientShellState extends State<ClientShell> with WidgetsBindingObserver {
  int tab = 0;
  String query = '';
  String contentType = 'audiobook';
  String musicView = '歌曲';
  int? source;
  ClientState get s => widget.state;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      unawaited(s.saveProgress());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    s.dispose();
    super.dispose();
  }

  void tell(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> open(Work work) async {
    try {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => WorkPage(state: s, work: work),
        ),
      );
    } catch (e) {
      tell('打开失败：$e');
    }
  }

  Future<void> showPlayer() async {
    if (s.currentWork != null) {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => PlayerPage(state: s)),
      );
      await s.saveProgress();
      await s.refresh();
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: s,
    builder: (context, _) => Scaffold(
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Column(
              children: [
                if (s.error != null)
                  MaterialBanner(
                    content: Text(s.error!),
                    actions: [
                      TextButton(
                        onPressed: () {
                          s.clearError();
                        },
                        child: const Text('关闭'),
                      ),
                      TextButton(onPressed: s.refresh, child: const Text('重试')),
                    ],
                  ),
                Expanded(
                  child: IndexedStack(
                    index: tab,
                    children: [home(), library(), settings()],
                  ),
                ),
                if (s.currentWork != null) mini(),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (v) => setState(() => tab = v),
        backgroundColor: Colors.white,
        indicatorColor: soft,
        destinations: const [
          NavigationDestination(icon: Icon(Icons.home_outlined), label: '主页'),
          NavigationDestination(
            icon: Icon(Icons.library_books_outlined),
            label: '媒体库',
          ),
          NavigationDestination(icon: Icon(Icons.tune), label: '设置'),
        ],
      ),
    ),
  );
  Widget typeSwitch() => Padding(
    padding: const EdgeInsets.symmetric(vertical: 14),
    child: SegmentedButton<String>(
      showSelectedIcon: false,
      segments: const [
        ButtonSegment(value: 'audiobook', label: Text('有声书')),
        ButtonSegment(value: 'music', label: Text('音乐')),
      ],
      selected: {contentType},
      onSelectionChanged: (value) => setState(() {
        contentType = value.first;
        source = null;
        query = '';
        musicView = '歌曲';
      }),
    ),
  );

  Future<void> playSong(Song song) async {
    final matches = s.works.where((work) => work.id == song.workId);
    if (matches.isEmpty) {
      tell('找不到歌曲对应的专辑，请刷新媒体库。');
      return;
    }
    try {
      await s.openWork(matches.first, requestedTrack: song.id);
      if (!mounted) return;
      await showPlayer();
    } catch (e) {
      tell('播放失败：$e');
    }
  }

  Widget home() {
    final recent = recentWorks(
      s,
    ).where((work) => work.contentType == contentType).toList();
    final latest = recent.isEmpty ? null : recent.first;
    final works = s.works
        .where((work) => work.contentType == contentType)
        .toList();
    final music = contentType == 'music';
    return RefreshIndicator(
      onRefresh: s.refresh,
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            '你好，${s.api.member?['display_name'] ?? s.api.member?['handle'] ?? ''}',
            style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          const Text('让喜欢的声音，陪伴今天。', style: TextStyle(color: muted)),
          typeSwitch(),
          Text(
            music ? '继续播放' : '继续收听',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          if (s.loading && latest == null)
            const Center(child: CircularProgressIndicator())
          else if (latest == null)
            panel(Text(music ? '暂无音乐播放记录，去媒体库听一首吧。' : '暂无收听记录，去媒体库选择一部作品吧。'))
          else
            InkWell(
              onTap: () => open(latest),
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: green,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  children: [
                    WorkCover(api: s.api, work: latest, size: 68),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(
                        latest.title,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const Icon(Icons.chevron_right, color: Colors.white),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 28),
          Row(
            children: [
              Expanded(
                child: Text(
                  music ? '音乐概览' : '聆听概览',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(builder: (_) => StatsPage(state: s)),
                ),
                child: const Text('查看详情 ›'),
              ),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: metric(
                  music ? '歌曲' : '作品',
                  '${music ? s.songs.length : works.length}',
                  music ? '首' : '部',
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: metric(
                  music ? '专辑' : '章节',
                  '${music ? works.length : works.fold<int>(0, (sum, item) => sum + item.trackCount)}',
                  music ? '张' : '章',
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Text(
            '数量按当前账号可访问的内容统计；个人累计收听时长暂不可用。',
            style: TextStyle(color: muted, fontSize: 11),
          ),
          const SizedBox(height: 26),
          Row(
            children: [
              const Expanded(
                child: Text(
                  '最近收听',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                ),
              ),
              TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        WorkListPage(state: s, title: '收听历史', works: recent),
                  ),
                ),
                child: const Text('查看全部 ›'),
              ),
            ],
          ),
          if (latest != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: WorkCover(api: s.api, work: latest, size: 48),
              title: Text(latest.title),
              subtitle: Text(latest.author),
              onTap: () => open(latest),
            ),
        ],
      ),
    );
  }

  Widget library() {
    final typed = s.works
        .where((work) => work.contentType == contentType)
        .toList();
    final filteredWorks = typed
        .where(
          (w) =>
              (source == null || w.sourceId == source) &&
              '${w.title} ${w.author} ${w.narrator}'.toLowerCase().contains(
                query.toLowerCase(),
              ),
        )
        .toList();
    final byId = {for (final work in typed) work.id: work};
    final scopedSongs = s.songs
        .where(
          (song) =>
              byId.containsKey(song.workId) &&
              (source == null || byId[song.workId]!.sourceId == source),
        )
        .toList();
    final filteredSongs = scopedSongs
        .where(
          (song) => '${song.title} ${song.artist} ${song.album}'
              .toLowerCase()
              .contains(query.toLowerCase()),
        )
        .toList();
    final music = contentType == 'music';
    final showSongs = music && musicView == '歌曲';
    final showArtists = music && musicView == '歌手';
    final filteredArtists = s.artists
        .where(
          (artist) =>
              '${artist['name'] ?? ''}'.toLowerCase().contains(
                query.toLowerCase(),
              ) &&
              (source == null ||
                  scopedSongs.any(
                    (song) => song.artist == (artist['name'] ?? ''),
                  )),
        )
        .map((artist) {
          if (source == null) return artist;
          final songs = scopedSongs
              .where((song) => song.artist == (artist['name'] ?? ''))
              .toList();
          return {
            ...artist,
            'track_count': songs.length,
            'album_count': songs.map((song) => song.workId).toSet().length,
          };
        })
        .toList();
    return LayoutBuilder(
      builder: (context, c) => RefreshIndicator(
        onRefresh: s.refresh,
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '我的媒体库',
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 5),
                    const Text('收藏的声音，都在这里。', style: TextStyle(color: muted)),
                    typeSwitch(),
                    TextField(
                      key: ValueKey(contentType),
                      onChanged: (v) => setState(() => query = v.trim()),
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search),
                        hintText: music ? '搜索歌曲、歌手、专辑' : '搜索作品、作者、演播者',
                        filled: true,
                        fillColor: soft,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<int?>(
                      key: ValueKey('source-$contentType'),
                      initialValue: source,
                      decoration: const InputDecoration(
                        labelText: '媒体源',
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        const DropdownMenuItem<int?>(
                          value: null,
                          child: Text('全部媒体源'),
                        ),
                        ...s.sources
                            .where(
                              (e) =>
                                  (e['content_type'] ?? 'audiobook') ==
                                  contentType,
                            )
                            .map(
                              (e) => DropdownMenuItem<int?>(
                                value: e['id'] as int,
                                child: Text('${e['title']}'),
                              ),
                            ),
                      ],
                      onChanged: (v) => setState(() => source = v),
                    ),
                    if (music)
                      Wrap(
                        spacing: 8,
                        children: ['歌曲', '专辑', '歌手', '歌单']
                            .map(
                              (name) => ChoiceChip(
                                label: Text(name),
                                selected: musicView == name,
                                onSelected: (_) {
                                  if (name == '歌单') {
                                    Navigator.push(
                                      context,
                                      MaterialPageRoute<void>(
                                        builder: (_) => PlaylistsPage(
                                          state: s,
                                          contentType: 'music',
                                        ),
                                      ),
                                    );
                                  } else {
                                    setState(() => musicView = name);
                                  }
                                },
                              ),
                            )
                            .toList(),
                      ),
                    const SizedBox(height: 16),
                    Text(
                      music
                          ? '我的$musicView'
                          : '我的有声书 · ${filteredWorks.length}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 17,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (s.loading && s.works.isEmpty)
              const SliverFillRemaining(
                child: Center(child: CircularProgressIndicator()),
              )
            else if (showSongs)
              filteredSongs.isEmpty
                  ? const SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Text('暂无歌曲', style: TextStyle(color: muted)),
                      ),
                    )
                  : SliverList.builder(
                      itemCount: filteredSongs.length,
                      itemBuilder: (context, i) {
                        final song = filteredSongs[i],
                            album = byId[song.workId]!;
                        return ListTile(
                          leading: WorkCover(api: s.api, work: album, size: 48),
                          title: Text(song.title),
                          subtitle: Text(
                            '${song.artist.isEmpty ? '未知歌手' : song.artist} · ${song.album}',
                          ),
                          trailing: IconButton(
                            tooltip: '添加到歌单',
                            onPressed: () =>
                                addSongToPlaylist(context, s, song),
                            icon: const Icon(Icons.playlist_add),
                          ),
                          onTap: () => playSong(song),
                        );
                      },
                    )
            else if (showArtists)
              filteredArtists.isEmpty
                  ? const SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Text('暂无歌手', style: TextStyle(color: muted)),
                      ),
                    )
                  : SliverList.builder(
                      itemCount: filteredArtists.length,
                      itemBuilder: (context, i) {
                        final artist = filteredArtists[i];
                        final name = '${artist['name'] ?? ''}';
                        return ListTile(
                          leading: const CircleAvatar(
                            child: Icon(Icons.person_outline),
                          ),
                          title: Text(name.isEmpty ? '未知歌手' : name),
                          subtitle: Text(
                            '${artist['album_count']} 张专辑 · ${artist['track_count']} 首歌',
                          ),
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => SongListPage(
                                state: s,
                                title: name.isEmpty ? '未知歌手' : name,
                                songs: scopedSongs
                                    .where((song) => song.artist == name)
                                    .toList(),
                              ),
                            ),
                          ),
                        );
                      },
                    )
            else if (filteredWorks.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Text('暂无作品', style: TextStyle(color: muted)),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: c.maxWidth >= 540 ? 4 : 3,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    mainAxisExtent: 205,
                  ),
                  itemCount: filteredWorks.length,
                  itemBuilder: (context, i) {
                    final w = filteredWorks[i];
                    return InkWell(
                      onTap: () => open(w),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: WorkCover(api: s.api, work: w),
                          ),
                          const SizedBox(height: 7),
                          Text(
                            w.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          Text(
                            w.author,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: muted, fontSize: 11),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget settings() => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      const Text(
        '设置',
        style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800),
      ),
      const SizedBox(height: 5),
      Text(
        '当前账号：${s.api.member?['handle'] ?? ''}',
        style: const TextStyle(color: muted),
      ),
      const SizedBox(height: 22),
      entry(
        Icons.history,
        '收听历史',
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) =>
                WorkListPage(state: s, title: '收听历史', works: recentWorks(s)),
          ),
        ),
      ),
      entry(
        Icons.favorite_outline,
        '收藏',
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) =>
                WorkListPage(state: s, title: '收藏', works: s.favorites),
          ),
        ),
      ),
      entry(
        Icons.playlist_play,
        '书单',
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => PlaylistsPage(state: s)),
        ),
      ),
      entry(
        Icons.bar_chart,
        '媒体库统计',
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => StatsPage(state: s)),
        ),
      ),
      entry(
        Icons.storage,
        '媒体源',
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => SourcesPage(state: s)),
        ),
      ),
      entry(Icons.download_outlined, '下载管理', () => tell('离线下载尚未接入。')),
      entry(
        Icons.info_outline,
        '关于',
        () => showAboutDialog(
          context: context,
          applicationName: 'Croon',
          applicationVersion: '0.1.0',
        ),
      ),
      entry(Icons.logout, '退出登录', () async {
        await s.saveProgress();
        if (mounted) Navigator.pop(context);
      }),
    ],
  );
  Widget entry(IconData icon, String name, VoidCallback action) => Padding(
    padding: const EdgeInsets.only(bottom: 7),
    child: Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(13),
      child: ListTile(
        leading: Icon(icon, color: green),
        title: Text(name),
        trailing: const Icon(Icons.chevron_right, color: muted),
        onTap: action,
      ),
    ),
  );
  Widget mini() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
    child: Material(
      color: soft,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: showPlayer,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              WorkCover(api: s.api, work: s.currentWork!, size: 44),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.currentWork!.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      s.currentTrack?.title ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: muted, fontSize: 11),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: s.player.playing ? '暂停' : '播放',
                onPressed: () {
                  if (s.player.playing) {
                    unawaited(s.player.pause().then((_) => s.saveProgress()));
                  } else {
                    unawaited(s.player.play());
                  }
                },
                icon: Icon(
                  s.player.playing ? Icons.pause : Icons.play_arrow,
                  color: green,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

List<Work> recentWorks(ClientState s) => s.recent
    .map((e) => Work.fromJson(Map<String, dynamic>.from(e['work'] as Map)))
    .toList();
Widget panel(Widget child) => Container(
  padding: const EdgeInsets.all(18),
  decoration: BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(16),
  ),
  child: child,
);
Widget metric(String label, String value, String unit) => Container(
  height: 96,
  padding: const EdgeInsets.all(16),
  decoration: BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(16),
  ),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: const TextStyle(color: muted)),
      const Spacer(),
      Text(
        '$value $unit',
        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
      ),
    ],
  ),
);

class WorkCover extends StatelessWidget {
  const WorkCover({
    super.key,
    required this.api,
    required this.work,
    this.size,
  });
  final CroonApi api;
  final Work work;
  final double? size;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: const Color(0xffc7d7c4),
      borderRadius: BorderRadius.circular(10),
    ),
    child: work.cover
        ? Image.network(
            api.uri('/works/${work.id}/cover').toString(),
            headers: api.authorization,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => fallback(),
          )
        : fallback(),
  );
  Widget fallback() => Center(
    child: Padding(
      padding: const EdgeInsets.all(8),
      child: Text(
        work.title,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: const TextStyle(color: ink, fontWeight: FontWeight.w700),
      ),
    ),
  );
}

class WorkPage extends StatefulWidget {
  const WorkPage({super.key, required this.state, required this.work});
  final ClientState state;
  final Work work;
  @override
  State<WorkPage> createState() => _WorkPageState();
}

class _WorkPageState extends State<WorkPage> {
  late Future<List<Track>> tracks;
  @override
  void initState() {
    super.initState();
    tracks = widget.state.api
        .list('/works/${widget.work.id}/tracks', 'tracks')
        .then((v) => v.map(Track.fromJson).toList());
  }

  Future<void> play([int? id]) async {
    try {
      await widget.state.openWork(widget.work, requestedTrack: id);
      if (!mounted) return;
      if (widget.state.tracks.isEmpty) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('该作品没有音轨')));
        return;
      }
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => PlayerPage(state: widget.state),
        ),
      );
      await widget.state.saveProgress();
      await widget.state.refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('播放失败：$e')));
      }
    }
  }

  Future<void> addToPlaylist() async {
    final lists = widget.state.playlists
        .where((p) => (p['content_type'] ?? 'audiobook') == 'audiobook')
        .toList();
    if (lists.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请先在设置中创建书单')));
      return;
    }
    final selected = await showModalBottomSheet<int>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('添加到书单')),
            ...lists.map(
              (p) => ListTile(
                title: Text('${p['title']}'),
                onTap: () => Navigator.pop(context, p['id'] as int),
              ),
            ),
          ],
        ),
      ),
    );
    if (selected == null) return;
    try {
      await widget.state.api.request(
        'PUT',
        '/playlists/$selected/items/${widget.work.id}',
      );
      await widget.state.refresh();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已添加到书单')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('添加失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.state,
    builder: (context, _) {
      final s = widget.state, w = widget.work;
      final favorite = s.favorites.any((x) => x.id == w.id);
      return Scaffold(
        appBar: AppBar(
          title: Text(w.title),
          actions: [
            IconButton(
              tooltip: favorite ? '取消收藏' : '收藏',
              onPressed: () async {
                try {
                  await s.toggleFavorite(w);
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(SnackBar(content: Text('操作失败：$e')));
                  }
                }
              },
              icon: Icon(favorite ? Icons.favorite : Icons.favorite_border),
            ),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                Center(
                  child: WorkCover(api: s.api, work: w, size: 180),
                ),
                const SizedBox(height: 18),
                Text(
                  w.title,
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  [w.author, w.narrator].where((x) => x.isNotEmpty).join(' · '),
                  style: const TextStyle(color: muted),
                ),
                const SizedBox(height: 14),
                if (w.summary.isNotEmpty) Text(w.summary),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () => play(),
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('继续播放'),
                ),
                if (w.contentType == 'audiobook')
                  OutlinedButton.icon(
                    onPressed: addToPlaylist,
                    icon: const Icon(Icons.playlist_add),
                    label: const Text('加入书单'),
                  ),
                const SizedBox(height: 24),
                Text(
                  '章节 · ${w.trackCount}',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                FutureBuilder<List<Track>>(
                  future: tracks,
                  builder: (context, snap) {
                    if (snap.hasError) return Text('加载章节失败：${snap.error}');
                    if (!snap.hasData) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (snap.data!.isEmpty) return const Text('暂无章节');
                    return Column(
                      children: snap.data!
                          .map(
                            (t) => ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(t.title),
                              trailing: const Icon(Icons.play_arrow),
                              onTap: () => play(t.id),
                            ),
                          )
                          .toList(),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key, required this.state});
  final ClientState state;
  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  late bool music;
  double speed = 1;
  @override
  void initState() {
    super.initState();
    music = widget.state.currentWork?.contentType == 'music';
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.state,
    builder: (context, _) {
      final s = widget.state, work = s.currentWork;
      if (work == null) {
        return const Scaffold(body: Center(child: Text('没有播放中的作品')));
      }
      final duration =
          s.player.duration ??
          Duration(milliseconds: s.currentTrack?.durationMs ?? 0);
      final total = duration.inMilliseconds;
      final value = total > 0
          ? (s.player.position.inMilliseconds / total).clamp(0.0, 1.0)
          : 0.0;
      return Scaffold(
        appBar: AppBar(
          title: const Text('正在播放'),
          actions: [
            IconButton(
              tooltip: '查看书签',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => BookmarksPage(state: s),
                ),
              ),
              icon: const Icon(Icons.bookmarks_outlined),
            ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  children: [
                    Expanded(
                      child: Center(
                        child: WorkCover(api: s.api, work: work, size: 240),
                      ),
                    ),
                    Text(
                      work.title,
                      style: const TextStyle(
                        fontSize: 25,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      s.currentTrack?.title ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: muted),
                    ),
                    const SizedBox(height: 18),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        tool(
                          music
                              ? (s.playbackMode == 2
                                    ? Icons.shuffle
                                    : s.playbackMode == 1
                                    ? Icons.repeat_one
                                    : Icons.repeat)
                              : Icons.speed,
                          music
                              ? const ['顺序播放', '单曲循环', '随机播放'][s.playbackMode]
                              : '$speed×',
                          () async {
                            if (music) {
                              s.cyclePlaybackMode();
                            } else {
                              setState(
                                () => speed = speed >= 2 ? .75 : speed + .25,
                              );
                              await s.player.setSpeed(speed);
                            }
                          },
                        ),
                        tool(Icons.bookmark_add_outlined, '书签', () async {
                          try {
                            await s.addBookmark();
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('书签已保存')),
                              );
                            }
                          } catch (e) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('保存失败：$e')),
                              );
                            }
                          }
                        }),
                        tool(
                          Icons.history,
                          '收听历史',
                          () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => WorkListPage(
                                state: s,
                                title: '收听历史',
                                works: recentWorks(s),
                              ),
                            ),
                          ),
                        ),
                        tool(
                          Icons.bedtime_outlined,
                          s.sleepUntil == null ? '定时关闭' : '已定时',
                          () => showModalBottomSheet<void>(
                            context: context,
                            builder: (sheetContext) => SafeArea(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const ListTile(title: Text('定时关闭')),
                                  ...[15, 30, 45, 60].map(
                                    (minutes) => ListTile(
                                      title: Text('$minutes 分钟后'),
                                      onTap: () {
                                        s.setSleepTimer(
                                          Duration(minutes: minutes),
                                        );
                                        Navigator.pop(sheetContext);
                                      },
                                    ),
                                  ),
                                  ListTile(
                                    title: const Text('取消定时'),
                                    onTap: () {
                                      s.setSleepTimer(null);
                                      Navigator.pop(sheetContext);
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        tool(
                          Icons.format_list_bulleted,
                          '章节',
                          () => showModalBottomSheet<void>(
                            context: context,
                            builder: (_) => ListView.builder(
                              itemCount: s.tracks.length,
                              itemBuilder: (context, i) => ListTile(
                                title: Text(s.tracks[i].title),
                                selected: i == s.trackIndex,
                                onTap: () {
                                  Navigator.pop(context);
                                  unawaited(s.startTrack(i));
                                },
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Slider(
                      value: value,
                      onChanged: total <= 0
                          ? null
                          : (v) => unawaited(
                              s.player.seek(
                                Duration(milliseconds: (total * v).round()),
                              ),
                            ),
                      onChangeEnd: (_) => unawaited(s.saveProgress()),
                      activeColor: green,
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          formatDuration(s.player.position),
                          style: const TextStyle(color: muted),
                        ),
                        Text(
                          formatDuration(duration),
                          style: const TextStyle(color: muted),
                        ),
                      ],
                    ),
                    if (!music)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          TextButton.icon(
                            onPressed: () => unawaited(
                              s.player.seek(
                                Duration(
                                  milliseconds:
                                      (s.player.position.inMilliseconds - 15000)
                                          .clamp(
                                            0,
                                            total > 0 ? total : 0x7fffffff,
                                          ),
                                ),
                              ),
                            ),
                            icon: const Icon(Icons.replay_10),
                            label: const Text('−15 秒'),
                          ),
                          TextButton.icon(
                            onPressed: () => unawaited(
                              s.player.seek(
                                Duration(
                                  milliseconds:
                                      (s.player.position.inMilliseconds + 30000)
                                          .clamp(
                                            0,
                                            total > 0 ? total : 0x7fffffff,
                                          ),
                                ),
                              ),
                            ),
                            icon: const Icon(Icons.forward_30),
                            label: const Text('+30 秒'),
                          ),
                        ],
                      ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          onPressed: s.trackIndex > 0
                              ? () => unawaited(s.startTrack(s.trackIndex - 1))
                              : null,
                          icon: const Icon(Icons.skip_previous),
                        ),
                        const SizedBox(width: 25),
                        FilledButton(
                          onPressed: () {
                            if (s.player.playing) {
                              unawaited(
                                s.player.pause().then((_) => s.saveProgress()),
                              );
                            } else {
                              unawaited(s.player.play());
                            }
                          },
                          style: FilledButton.styleFrom(
                            shape: const CircleBorder(),
                            padding: const EdgeInsets.all(20),
                          ),
                          child: Icon(
                            s.player.playing ? Icons.pause : Icons.play_arrow,
                          ),
                        ),
                        const SizedBox(width: 25),
                        IconButton(
                          onPressed: s.trackIndex + 1 < s.tracks.length
                              ? () => unawaited(s.startTrack(s.trackIndex + 1))
                              : null,
                          icon: const Icon(Icons.skip_next),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
  Widget tool(IconData icon, String label, VoidCallback tap) => InkWell(
    onTap: tap,
    child: SizedBox(
      width: 50,
      child: Column(
        children: [
          Icon(icon, color: green),
          const SizedBox(height: 5),
          Text(
            label,
            style: const TextStyle(color: muted, fontSize: 11),
            maxLines: 1,
          ),
        ],
      ),
    ),
  );
}

String formatDuration(Duration d) {
  final ms = d.isNegative ? 0 : d.inSeconds;
  return '${(ms ~/ 60).toString().padLeft(2, '0')}:${(ms % 60).toString().padLeft(2, '0')}';
}

class WorkListPage extends StatelessWidget {
  const WorkListPage({
    super.key,
    required this.state,
    required this.title,
    required this.works,
  });
  final ClientState state;
  final String title;
  final List<Work> works;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: works.isEmpty
        ? const Center(
            child: Text('暂无内容', style: TextStyle(color: muted)),
          )
        : ListView.builder(
            itemCount: works.length,
            itemBuilder: (context, i) {
              final work = works[i];
              return ListTile(
                leading: WorkCover(api: state.api, work: work, size: 50),
                title: Text(work.title),
                subtitle: Text(work.author),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => WorkPage(state: state, work: work),
                  ),
                ),
              );
            },
          ),
  );
}

class BookmarksPage extends StatefulWidget {
  const BookmarksPage({super.key, required this.state});
  final ClientState state;
  @override
  State<BookmarksPage> createState() => _BookmarksPageState();
}

class _BookmarksPageState extends State<BookmarksPage> {
  late Future<List<Map<String, dynamic>>> future;
  void load() {
    future = widget.state.api.list(
      '/works/${widget.state.currentWork!.id}/bookmarks',
      'bookmarks',
    );
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('书签')),
    body: FutureBuilder<List<Map<String, dynamic>>>(
      future: future,
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('加载失败：${snap.error}'));
        if (!snap.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snap.data!.isEmpty) return const Center(child: Text('暂无书签'));
        return ListView(
          children: snap.data!
              .map(
                (b) => ListTile(
                  title: Text(
                    '位置 ${formatDuration(Duration(milliseconds: (b['offset_ms'] as num).toInt()))}',
                  ),
                  subtitle: Text('${b['note'] ?? ''}'),
                  trailing: IconButton(
                    tooltip: '删除书签',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () async {
                      try {
                        await widget.state.api.request(
                          'DELETE',
                          '/bookmarks/${b['id']}',
                        );
                        setState(load);
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(
                            context,
                          ).showSnackBar(SnackBar(content: Text('删除失败：$e')));
                        }
                      }
                    },
                  ),
                  onTap: () async {
                    final index = widget.state.tracks.indexWhere(
                      (t) => t.id == b['track_id'],
                    );
                    if (index < 0) return;
                    try {
                      await widget.state.startTrack(
                        index,
                        resume: Duration(
                          milliseconds: (b['offset_ms'] as num).toInt(),
                        ),
                      );
                      if (context.mounted) Navigator.pop(context);
                    } catch (e) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(
                          context,
                        ).showSnackBar(SnackBar(content: Text('播放失败：$e')));
                      }
                    }
                  },
                ),
              )
              .toList(),
        );
      },
    ),
  );
}

Future<void> addSongToPlaylist(
  BuildContext context,
  ClientState state,
  Song song,
) async {
  final lists = state.playlists
      .where((p) => p['content_type'] == 'music')
      .toList();
  if (lists.isEmpty) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('请先创建音乐歌单')));
    return;
  }
  final id = await showModalBottomSheet<int>(
    context: context,
    builder: (sheet) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          const ListTile(title: Text('添加到歌单')),
          ...lists.map(
            (p) => ListTile(
              title: Text('${p['title']}'),
              onTap: () => Navigator.pop(sheet, p['id'] as int),
            ),
          ),
        ],
      ),
    ),
  );
  if (id == null) return;
  try {
    await state.api.request('PUT', '/playlists/$id/tracks/${song.id}');
    await state.refresh();
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已添加到歌单')));
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('添加失败：$e')));
    }
  }
}

class SongListPage extends StatelessWidget {
  const SongListPage({
    super.key,
    required this.state,
    required this.title,
    required this.songs,
  });
  final ClientState state;
  final String title;
  final List<Song> songs;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: songs.isEmpty
        ? const Center(child: Text('暂无歌曲'))
        : ListView.builder(
            itemCount: songs.length,
            itemBuilder: (context, i) {
              final song = songs[i];
              return ListTile(
                leading: const Icon(Icons.music_note, color: green),
                title: Text(song.title),
                subtitle: Text(
                  '${song.artist.isEmpty ? '未知歌手' : song.artist} · ${song.album}',
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.playlist_add),
                  tooltip: '添加到歌单',
                  onPressed: () => addSongToPlaylist(context, state, song),
                ),
                onTap: () async {
                  final matches = state.works.where(
                    (work) => work.id == song.workId,
                  );
                  if (matches.isEmpty) return;
                  try {
                    await state.openWork(
                      matches.first,
                      requestedTrack: song.id,
                    );
                    if (context.mounted) {
                      await Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => PlayerPage(state: state),
                        ),
                      );
                    }
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(
                        context,
                      ).showSnackBar(SnackBar(content: Text('播放失败：$e')));
                    }
                  }
                },
              );
            },
          ),
  );
}

class PlaylistsPage extends StatefulWidget {
  const PlaylistsPage({
    super.key,
    required this.state,
    this.contentType = 'audiobook',
  });
  final ClientState state;
  final String contentType;
  @override
  State<PlaylistsPage> createState() => _PlaylistsPageState();
}

class _PlaylistsPageState extends State<PlaylistsPage> {
  bool get music => widget.contentType == 'music';
  Future<void> create() async {
    final controller = TextEditingController();
    final title = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(music ? '新建歌单' : '新建书单'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (title == null || title.isEmpty) return;
    try {
      await widget.state.api.request(
        'POST',
        '/playlists',
        body: {'title': title, 'content_type': widget.contentType},
      );
      await widget.state.refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('创建失败：$e')));
      }
    }
  }

  Future<void> open(Map<String, dynamic> playlist) async {
    try {
      if (music) {
        final rows = await widget.state.api.list(
          '/playlists/${playlist['id']}',
          'songs',
        );
        if (mounted) {
          await Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => SongListPage(
                state: widget.state,
                title: '${playlist['title']}',
                songs: rows.map(Song.fromJson).toList(),
              ),
            ),
          );
        }
      } else {
        final rows = await widget.state.api.list(
          '/playlists/${playlist['id']}',
          'works',
        );
        if (mounted) {
          await Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => WorkListPage(
                state: widget.state,
                title: '${playlist['title']}',
                works: rows.map(Work.fromJson).toList(),
              ),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('加载失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.state,
    builder: (context, _) {
      final lists = widget.state.playlists
          .where(
            (p) => (p['content_type'] ?? 'audiobook') == widget.contentType,
          )
          .toList();
      return Scaffold(
        appBar: AppBar(
          title: Text(music ? '歌单' : '书单'),
          actions: [
            IconButton(
              tooltip: music ? '新建歌单' : '新建书单',
              onPressed: create,
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        body: lists.isEmpty
            ? Center(child: Text(music ? '暂无歌单' : '暂无书单'))
            : ListView(
                children: lists
                    .map(
                      (p) => ListTile(
                        leading: const Icon(Icons.queue_music, color: green),
                        title: Text('${p['title']}'),
                        subtitle: Text(
                          '${p['item_count']} ${music ? '首歌曲' : '部作品'}',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => open(p),
                      ),
                    )
                    .toList(),
              ),
      );
    },
  );
}

class StatsPage extends StatelessWidget {
  const StatsPage({super.key, required this.state});
  final ClientState state;
  @override
  Widget build(BuildContext context) {
    final stats = state.stats;
    final values = [
      ('作品', '${stats?['works'] ?? '—'}'),
      ('音轨', '${stats?['tracks'] ?? '—'}'),
      ('媒体源', '${stats?['sources'] ?? '—'}'),
      ('进度记录', '${stats?['listening'] ?? '—'}'),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('媒体库统计')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              const Text(
                '服务端汇总',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              const Text(
                '此数据来自服务端全站统计，并非个人累计收听时长。',
                style: TextStyle(color: muted, fontSize: 12),
              ),
              const SizedBox(height: 16),
              LayoutBuilder(
                builder: (context, constraints) => Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: values
                      .map(
                        (v) => SizedBox(
                          width: (constraints.maxWidth - 12) / 2,
                          child: metric(v.$1, v.$2, ''),
                        ),
                      )
                      .toList(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SourcesPage extends StatefulWidget {
  const SourcesPage({super.key, required this.state});
  final ClientState state;
  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  final Set<int> scanning = {};
  Future<void> scan(int id) async {
    setState(() => scanning.add(id));
    try {
      await widget.state.api.request(
        'POST',
        '/library/sources/$id/scan',
        timeout: const Duration(minutes: 10),
      );
      await widget.state.refresh();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('扫描完成，媒体库已刷新。')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('扫描失败：$e')));
      }
    } finally {
      if (mounted) setState(() => scanning.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.state,
    builder: (context, _) => Scaffold(
      appBar: AppBar(
        title: const Text('媒体源'),
        actions: [
          IconButton(
            onPressed: widget.state.refresh,
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
          ),
        ],
      ),
      body: widget.state.sources.isEmpty
          ? const Center(child: Text('暂无媒体源'))
          : ListView(
              children: widget.state.sources.map((source) {
                final id = source['id'] as int;
                return ListTile(
                  leading: const Icon(Icons.storage, color: green),
                  title: Text('${source['title']}'),
                  subtitle: Text('${source['kind']}'),
                  trailing: widget.state.api.member?['admin'] == true
                      ? TextButton(
                          onPressed: scanning.contains(id)
                              ? null
                              : () => scan(id),
                          child: Text(scanning.contains(id) ? '扫描中' : '扫描'),
                        )
                      : null,
                );
              }).toList(),
            ),
    ),
  );
}
