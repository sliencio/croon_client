import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'src/api.dart';
import 'src/audio_cache.dart';
import 'src/client_state.dart';
import 'src/cache_page.dart';
import 'src/media_controls.dart';
import 'src/saved_session.dart';
import 'src/localization.dart';

part 'src/appearance.dart';
part 'src/player_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeMediaControls();
  runApp(const CroonApp());
}

class CroonApp extends StatefulWidget {
  const CroonApp({super.key, this.apiFactory});
  final CroonApi Function(Uri)? apiFactory;

  @override
  State<CroonApp> createState() => _CroonAppState();
}

class _CroonAppState extends State<CroonApp> {
  late final Future<SharedPreferences> _preferences;
  ThemeMode? _mode;

  @override
  void initState() {
    super.initState();
    _preferences = SharedPreferences.getInstance();
    unawaited(_restoreAppearance());
  }

  Future<void> _restoreAppearance() async {
    try {
      final saved = (await _preferences).get(_appearanceKey);
      if (!mounted || _mode != null || saved == null) return;
      setState(
        () => _mode = switch (saved) {
          'dark' => ThemeMode.dark,
          'light' => ThemeMode.light,
          _ => ThemeMode.system,
        },
      );
    } on Exception {
      // The current session can still use Auto if storage is unavailable.
    }
  }

  Future<void> _changeAppearance(ThemeMode mode) async {
    setState(() => _mode = mode);
    try {
      await (await _preferences).setString(_appearanceKey, mode.name);
    } on Exception {
      // Keep the user's selection for the current session.
    }
  }

  @override
  Widget build(BuildContext context) {
    final mode = _mode ?? ThemeMode.system;
    return _AppearanceScope(
      mode: mode,
      onChanged: _changeAppearance,
      child: MaterialApp(
        title: 'Croon',
        supportedLocales: croonLocales,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        localeListResolutionCallback: (locales, _) =>
            resolveCroonLocale(locales),
        debugShowCheckedModeBanner: false,
        theme: _lightTheme,
        darkTheme: _darkTheme,
        themeMode: mode,
        builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
          value: Theme.of(context).brightness == Brightness.dark
              ? SystemUiOverlayStyle.light
              : SystemUiOverlayStyle.dark,
          child: child!,
        ),
        home: LoginPage(apiFactory: widget.apiFactory),
      ),
    );
  }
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
  CroonApi? saved;

  @override
  void initState() {
    super.initState();
    unawaited(loadSavedSession());
  }

  Future<void> loadSavedSession() async {
    final restored = await SavedSession.restore();
    if (!mounted) {
      restored?.close();
      return;
    }
    setState(() {
      saved?.close();
      saved = restored;
      if (restored != null && address.text.isEmpty) {
        address.text = restored.baseUri.toString();
        handle.text = '${restored.member?['handle'] ?? ''}';
      }
    });
  }

  Future<void> openSavedSession() async {
    if (saved == null || busy) return;
    final api = saved!;
    setState(() {
      saved = null;
      busy = true;
      error = null;
    });
    final state = ClientState(api, offline: true);
    unawaited(state.reconnect());
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => ClientShell(state: state)));
    if (!mounted) return;
    setState(() => busy = false);
    await loadSavedSession();
  }

  @override
  void dispose() {
    saved?.close();
    address.dispose();
    handle.dispose();
    secret.dispose();
    super.dispose();
  }

  Future<void> login() async {
    CroonApi? api;
    try {
      final uri = CroonApi.parseAddress(
        address.text,
        translate: context.croonText,
      );
      if (handle.text.trim().isEmpty || secret.text.isEmpty) {
        throw FormatException(context.croonText("请输入账号和密码"));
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
      await SavedSession.save(api).catchError((Object _) {});
      if (!mounted) {
        api.close();
        return;
      }
      final state = ClientState(api);
      unawaited(state.refresh());
      unawaited(state.syncPendingProgress());
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => ClientShell(state: state)),
      );
    } catch (e) {
      api?.close();
      if (mounted) setState(() => error = context.croonText("连接失败：{0}", [e]));
    } finally {
      if (mounted) {
        setState(() => busy = false);
        await loadSavedSession();
      }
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
              Text(
                context.croonText("听"),
                style: TextStyle(
                  color: context.colors.primary,
                  fontSize: 42,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                context.croonText("连接你的声音"),
                style: TextStyle(fontSize: 27, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              Text(
                context.croonText("输入 Croon 服务端地址与账号"),
                style: TextStyle(color: context.colors.onSurfaceVariant),
              ),
              const SizedBox(height: 28),
              TextField(
                controller: address,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: context.croonText("服务器地址"),
                  hintText: 'https://example.com',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: handle,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: context.croonText("账号"),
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
                decoration: InputDecoration(
                  labelText: context.croonText("密码"),
                  border: OutlineInputBorder(),
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Text(
                    error!,
                    style: TextStyle(color: context.colors.error),
                  ),
                ),
              const SizedBox(height: 22),
              FilledButton(
                onPressed: busy ? null : login,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    busy ? context.croonText("正在连接…") : context.croonText("登录"),
                  ),
                ),
              ),
              if (saved != null)
                TextButton.icon(
                  onPressed: busy ? null : openSavedSession,
                  icon: const Icon(Icons.download_done),
                  label: Text(context.croonText("继续上次会话")),
                ),
              const SizedBox(height: 14),
              Text(
                context.croonText("此设备会保留登录会话，以便离线打开已缓存音频。"),
                style: TextStyle(
                  color: context.colors.onSurfaceVariant,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 24),
              const _AppearanceSelector(),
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
  String musicView = 'songs';
  int? source;
  Timer? _searchDebounce;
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
    } else if (state == AppLifecycleState.resumed) {
      unawaited(s.cache.refreshNetwork());
      unawaited(s.reconnect());
      unawaited(s.syncPendingProgress());
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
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
      if (mounted) tell(context.croonText("打开失败：{0}", [e]));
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
    builder: (context, _) => s.offline
        ? CachePage(
            state: s,
            open: openCached,
            offlineAction: () => Navigator.pop(context),
            logout: logout,
          )
        : Scaffold(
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
                              child: Text(context.croonText("关闭")),
                            ),
                            TextButton(
                              onPressed: s.refresh,
                              child: Text(context.croonText("重试")),
                            ),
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
              onDestinationSelected: (v) {
                setState(() => tab = v);
                if (v == 1 &&
                    !s.libraryMatches(contentType, musicView, query, source)) {
                  loadLibrary();
                }
              },
              backgroundColor: context.colors.surfaceContainerLow,
              indicatorColor: context.colors.secondaryContainer,
              destinations: [
                NavigationDestination(
                  icon: Icon(Icons.home_outlined),
                  label: context.croonText("主页"),
                ),
                NavigationDestination(
                  icon: Icon(Icons.library_books_outlined),
                  label: context.croonText("媒体库"),
                ),
                NavigationDestination(
                  icon: Icon(Icons.tune),
                  label: context.croonText("设置"),
                ),
              ],
            ),
          ),
  );
  Widget typeSwitch() => Padding(
    padding: const EdgeInsets.symmetric(vertical: 14),
    child: SegmentedButton<String>(
      showSelectedIcon: false,
      segments: [
        ButtonSegment(
          value: 'audiobook',
          label: Text(context.croonText("有声书")),
        ),
        ButtonSegment(value: 'music', label: Text(context.croonText("音乐"))),
      ],
      selected: {contentType},
      onSelectionChanged: (value) {
        setState(() {
          contentType = value.first;
          source = null;
          query = '';
          musicView = 'songs';
        });
        if (tab == 1) loadLibrary(reset: true);
      },
    ),
  );

  Widget home() {
    final recent = recentWorks(
      s,
    ).where((work) => work.contentType == contentType).toList();
    final latest = recent.isEmpty ? null : recent.first;
    final music = contentType == 'music';
    return RefreshIndicator(
      onRefresh: s.refresh,
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            context.croonText("你好，{0}", [
              s.api.member?['display_name'] ?? s.api.member?['handle'] ?? '',
            ]),
            style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            context.croonText("让喜欢的声音，陪伴今天。"),
            style: TextStyle(color: context.colors.onSurfaceVariant),
          ),
          typeSwitch(),
          Text(
            music ? context.croonText("继续播放") : context.croonText("继续收听"),
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          if (s.loading && latest == null)
            const Center(child: CircularProgressIndicator())
          else if (latest == null)
            panel(
              context,
              Text(
                music
                    ? context.croonText("暂无音乐播放记录，去媒体库听一首吧。")
                    : context.croonText("暂无收听记录，去媒体库选择一部作品吧。"),
              ),
            )
          else
            InkWell(
              onTap: () => open(latest),
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: context.colors.primary,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  children: [
                    WorkCover(api: s.api, work: latest, size: 68),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(
                        latest.title,
                        style: TextStyle(
                          color: context.colors.onPrimary,
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Icon(Icons.chevron_right, color: context.colors.onPrimary),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 28),
          Row(
            children: [
              Expanded(
                child: Text(
                  music ? context.croonText("音乐概览") : context.croonText("聆听概览"),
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
                child: Text(context.croonText("查看详情 ›")),
              ),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: metric(
                  context,
                  music ? context.croonText("歌曲") : context.croonText("作品"),
                  '${s.stats?[music ? 'music_tracks' : 'audiobook_works'] ?? '—'}',
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: metric(
                  context,
                  music ? context.croonText("专辑") : context.croonText("章节"),
                  '${s.stats?[music ? 'music_albums' : 'audiobook_tracks'] ?? '—'}',
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            context.croonText("这里显示媒体库统计。"),
            style: TextStyle(
              color: context.colors.onSurfaceVariant,
              fontSize: 11,
            ),
          ),
          const SizedBox(height: 26),
          Row(
            children: [
              Expanded(
                child: Text(
                  context.croonText("最近收听"),
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                ),
              ),
              TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => WorkListPage(
                      state: s,
                      title: context.croonText("收听历史"),
                      works: recent,
                    ),
                  ),
                ),
                child: Text(context.croonText("查看全部 ›")),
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

  Future<void> loadLibrary({bool reset = false}) {
    _searchDebounce?.cancel();
    return s.browseLibrary(contentType, musicView, query, source, reset: reset);
  }

  Future<void> openArtist(String name) async {
    try {
      final songs = await s.artistSongs(name, source);
      if (mounted) {
        await Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => SongListPage(
              state: s,
              title: name.isEmpty ? context.croonText("未知歌手") : name,
              songs: songs,
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) tell(context.croonText("歌手作品加载失败：{0}", [e]));
    }
  }

  Widget library() {
    final music = contentType == 'music';
    final showSongs = music && musicView == 'songs';
    final showArtists = music && musicView == 'artists';
    final rows = s.libraryMatches(contentType, musicView, query, source)
        ? s.libraryRows
        : <Map<String, dynamic>>[];
    final filteredSongs = showSongs
        ? rows.map(Song.fromJson).toList()
        : <Song>[];
    final filteredArtists = showArtists ? rows : <Map<String, dynamic>>[];
    final filteredWorks = !showSongs && !showArtists
        ? rows
              .where((row) => row['source_id'] != null)
              .map(Work.fromJson)
              .toList()
        : <Work>[];
    return LayoutBuilder(
      builder: (context, c) => RefreshIndicator(
        onRefresh: () => loadLibrary(reset: true),
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.croonText("我的媒体库"),
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      context.croonText("收藏的声音，都在这里。"),
                      style: TextStyle(color: context.colors.onSurfaceVariant),
                    ),
                    typeSwitch(),
                    TextField(
                      key: ValueKey(contentType),
                      onChanged: (v) {
                        query = v.trim();
                        _searchDebounce?.cancel();
                        _searchDebounce = Timer(
                          const Duration(milliseconds: 300),
                          () => loadLibrary(reset: true),
                        );
                      },
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search),
                        hintText: music
                            ? context.croonText("搜索歌曲、歌手、专辑")
                            : context.croonText("搜索作品、作者、演播者"),
                        filled: true,
                        fillColor: context.colors.secondaryContainer,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<int?>(
                      key: ValueKey('source-$contentType'),
                      initialValue:
                          s.sources.any((item) => item['id'] == source)
                          ? source
                          : null,
                      decoration: InputDecoration(
                        labelText: context.croonText("媒体源"),
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        DropdownMenuItem<int?>(
                          value: null,
                          child: Text(context.croonText("全部媒体源")),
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
                      onChanged: (v) {
                        setState(() => source = v);
                        loadLibrary(reset: true);
                      },
                    ),
                    if (music)
                      Wrap(
                        spacing: 8,
                        children:
                            [
                                  ('songs', context.croonText("歌曲")),
                                  ('albums', context.croonText("专辑")),
                                  ('artists', context.croonText("歌手")),
                                  ('playlists', context.croonText("歌单")),
                                ]
                                .map(
                                  (tab) => ChoiceChip(
                                    label: Text(tab.$2),
                                    selected: musicView == tab.$1,
                                    onSelected: (_) {
                                      if (tab.$1 == 'playlists') {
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
                                        setState(() => musicView = tab.$1);
                                        loadLibrary(reset: true);
                                      }
                                    },
                                  ),
                                )
                                .toList(),
                      ),
                    const SizedBox(height: 16),
                    Text(
                      music
                          ? switch (musicView) {
                              'artists' => context.croonText("我的歌手"),
                              'albums' => context.croonText("我的专辑"),
                              _ => context.croonText("我的歌曲"),
                            }
                          : context.croonText("我的有声书"),
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 17,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (s.libraryLoading && s.libraryRows.isEmpty)
              const SliverFillRemaining(
                child: Center(child: CircularProgressIndicator()),
              )
            else if (s.libraryError != null && s.libraryRows.isEmpty)
              const SliverToBoxAdapter()
            else if (showSongs)
              filteredSongs.isEmpty
                  ? SliverToBoxAdapter(
                      child: Center(
                        child: Text(
                          context.croonText("暂无歌曲"),
                          style: TextStyle(
                            color: context.colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    )
                  : SliverList.builder(
                      itemCount: filteredSongs.length,
                      itemBuilder: (context, i) {
                        final song = filteredSongs[i], album = song.albumWork;
                        return ListTile(
                          leading: WorkCover(
                            api: s.api,
                            work: album,
                            size: 48,
                            trackCoverId: song.trackCover ? song.id : null,
                          ),
                          title: Text(song.title),
                          subtitle: Text(
                            '${song.artist.isEmpty ? context.croonText("未知歌手") : song.artist} · ${song.album}',
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              TrackCacheButton(
                                state: s,
                                work: album,
                                track: song.track,
                              ),
                              SongActions(state: s, song: song),
                            ],
                          ),
                          onTap: () async {
                            try {
                              await s.openSongs(filteredSongs, i);
                              if (mounted) await showPlayer();
                            } catch (e) {
                              if (context.mounted) {
                                tell(context.croonText("播放失败：{0}", [e]));
                              }
                            }
                          },
                        );
                      },
                    )
            else if (showArtists)
              filteredArtists.isEmpty
                  ? SliverToBoxAdapter(
                      child: Center(
                        child: Text(
                          context.croonText("暂无歌手"),
                          style: TextStyle(
                            color: context.colors.onSurfaceVariant,
                          ),
                        ),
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
                          title: Text(
                            name.isEmpty ? context.croonText("未知歌手") : name,
                          ),
                          subtitle: Text(
                            context.croonText("{0} 张专辑 · {1} 首歌", [
                              artist['album_count'],
                              artist['track_count'],
                            ]),
                          ),
                          onTap: () => openArtist(name),
                        );
                      },
                    )
            else if (filteredWorks.isEmpty)
              SliverToBoxAdapter(
                child: Center(
                  child: Text(
                    context.croonText("暂无作品"),
                    style: TextStyle(color: context.colors.onSurfaceVariant),
                  ),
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
                            style: TextStyle(
                              color: context.colors.onSurfaceVariant,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            if (s.libraryError != null || s.libraryHasMore)
              SliverToBoxAdapter(
                child: Center(
                  child: TextButton(
                    onPressed: s.libraryLoading ? null : () => loadLibrary(),
                    child: Text(
                      s.libraryError ??
                          (s.libraryLoading
                              ? context.croonText("正在加载…")
                              : context.croonText("加载更多")),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> openCached(CachedTrack track) async {
    await s.openCached(track);
    if (mounted) {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => PlayerPage(state: s)),
      );
    }
  }

  Future<void> logout() async {
    try {
      await SavedSession.forget();
      await s.saveProgress();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) tell(context.croonText("退出登录失败：{0}", [e]));
    }
  }

  Widget settings() => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      Text(
        context.croonText("设置"),
        style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800),
      ),
      const SizedBox(height: 5),
      Text(
        context.croonText("当前账号：{0}", [s.api.member?['handle'] ?? '']),
        style: TextStyle(color: context.colors.onSurfaceVariant),
      ),
      const SizedBox(height: 22),
      const _AppearanceSelector(),
      const SizedBox(height: 16),
      entry(
        Icons.history,
        context.croonText("收听历史"),
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => WorkListPage(
              state: s,
              title: context.croonText("收听历史"),
              works: recentWorks(s),
            ),
          ),
        ),
      ),
      entry(
        Icons.favorite_outline,
        context.croonText("收藏"),
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => WorkListPage(
              state: s,
              title: context.croonText("收藏"),
              works: s.favorites,
            ),
          ),
        ),
      ),
      entry(
        Icons.playlist_play,
        context.croonText("书单"),
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => PlaylistsPage(state: s)),
        ),
      ),
      entry(
        Icons.bar_chart,
        context.croonText("媒体库统计"),
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => StatsPage(state: s)),
        ),
      ),
      entry(
        Icons.storage,
        context.croonText("媒体源"),
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => SourcesPage(state: s)),
        ),
      ),
      entry(
        Icons.download_outlined,
        context.croonText("缓存管理"),
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (routeContext) => CachePage(
              state: s,
              open: (track) async {
                await s.openCached(track);
                if (routeContext.mounted) {
                  await Navigator.push(
                    routeContext,
                    MaterialPageRoute<void>(
                      builder: (_) => PlayerPage(state: s),
                    ),
                  );
                }
              },
            ),
          ),
        ),
      ),
      entry(
        Icons.bookmarks_outlined,
        context.croonText("书签"),
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => BookmarksPage(state: s)),
        ),
      ),
      entry(
        Icons.info_outline,
        context.croonText("关于"),
        () => showAboutDialog(
          context: context,
          applicationName: 'Croon',
          applicationVersion: '0.2.2',
        ),
      ),
      entry(Icons.logout, context.croonText("退出登录"), logout),
    ],
  );
  Widget entry(IconData icon, String name, VoidCallback action) => Padding(
    padding: const EdgeInsets.only(bottom: 7),
    child: Material(
      color: context.colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(13),
      child: ListTile(
        leading: Icon(icon, color: context.colors.primary),
        title: Text(name),
        trailing: Icon(
          Icons.chevron_right,
          color: context.colors.onSurfaceVariant,
        ),
        onTap: action,
      ),
    ),
  );
  Widget mini() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
    child: Material(
      color: context.colors.secondaryContainer,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: showPlayer,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              WorkCover(
                api: s.api,
                work: s.currentWork!,
                size: 44,
                trackCoverId: s.musicCoverId,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.currentWork!.contentType == 'music'
                          ? s.currentTrack?.title ?? s.currentWork!.title
                          : s.currentWork!.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      s.currentWork!.contentType == 'music'
                          ? s.currentWork!.author
                          : s.currentTrack?.title ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.colors.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: s.player.playing
                    ? context.croonText("暂停")
                    : context.croonText("播放"),
                onPressed: () async {
                  try {
                    await s.togglePlayback();
                  } catch (e) {
                    if (!mounted) return;
                    tell(context.croonText("播放失败：{0}", [e]));
                  }
                },
                icon: Icon(
                  s.player.playing ? Icons.pause : Icons.play_arrow,
                  color: context.colors.primary,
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
Widget panel(BuildContext context, Widget child) => Container(
  padding: const EdgeInsets.all(18),
  decoration: BoxDecoration(
    color: context.colors.surfaceContainerLow,
    borderRadius: BorderRadius.circular(16),
  ),
  child: child,
);
Widget metric(BuildContext context, String label, String value) => Container(
  height: 96,
  padding: const EdgeInsets.all(16),
  decoration: BoxDecoration(
    color: context.colors.surfaceContainerLow,
    borderRadius: BorderRadius.circular(16),
  ),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: TextStyle(color: context.colors.onSurfaceVariant)),
      const Spacer(),
      Text(
        value,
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
    this.trackCoverId,
  });
  final CroonApi api;
  final Work work;
  final double? size;
  final int? trackCoverId;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: context.colors.primaryContainer,
      borderRadius: BorderRadius.circular(10),
    ),
    child: trackCoverId == null
        ? _workArtwork()
        : _image('/tracks/$trackCoverId/cover', _workArtwork),
  );
  Widget _image(String path, Widget Function() fallback) => Image.network(
    api.uri(path).toString(),
    headers: api.authorization,
    fit: BoxFit.cover,
    errorBuilder: (_, _, _) => fallback(),
  );

  Widget _workArtwork() => work.cover
      ? _image('/works/${work.id}/cover', _placeholder)
      : _placeholder();

  Widget _placeholder() => Builder(
    builder: (context) => Center(
      child: Icon(
        work.contentType == 'music'
            ? Icons.music_note
            : Icons.menu_book_outlined,
        size: size == null ? 40 : size! * .48,
        color: context.colors.onPrimaryContainer,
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
    tracks = widget.state.loadTracks(widget.work);
  }

  Future<void> play([int? id]) async {
    try {
      await widget.state.openWork(widget.work, requestedTrack: id);
      if (!mounted) return;
      if (widget.state.tracks.isEmpty) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.croonText("该作品没有音轨"))));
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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.croonText("播放失败：{0}", [e]))),
        );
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
      ).showSnackBar(SnackBar(content: Text(context.croonText("请先在设置中创建书单"))));
      return;
    }
    final selected = await showModalBottomSheet<int>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(title: Text(context.croonText("添加到书单"))),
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
        ).showSnackBar(SnackBar(content: Text(context.croonText("已添加到书单"))));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.croonText("添加失败：{0}", [e]))),
        );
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
              tooltip: favorite
                  ? context.croonText("取消收藏")
                  : context.croonText("收藏"),
              onPressed: () async {
                try {
                  await s.toggleFavorite(w);
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(context.croonText("操作失败：{0}", [e])),
                      ),
                    );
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
                  style: TextStyle(color: context.colors.onSurfaceVariant),
                ),
                const SizedBox(height: 14),
                if (w.summary.isNotEmpty) Text(w.summary),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () => play(),
                  icon: const Icon(Icons.play_arrow),
                  label: Text(context.croonText("继续播放")),
                ),
                if (w.contentType == 'audiobook')
                  OutlinedButton.icon(
                    onPressed: addToPlaylist,
                    icon: const Icon(Icons.playlist_add),
                    label: Text(context.croonText("加入书单")),
                  ),
                const SizedBox(height: 24),
                Text(
                  '${w.contentType == 'music' ? context.croonText("歌曲") : context.croonText("章节")} · ${w.trackCount}',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                FutureBuilder<List<Track>>(
                  future: tracks,
                  builder: (context, snap) {
                    if (snap.hasError) {
                      return Text(
                        context.croonText("加载章节失败：{0}", [snap.error]),
                      );
                    }
                    if (!snap.hasData) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (snap.data!.isEmpty) {
                      return Text(context.croonText("暂无章节"));
                    }
                    return Column(
                      children: snap.data!
                          .map(
                            (t) => ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(t.title),
                              trailing: TrackCacheButton(
                                state: s,
                                work: w,
                                track: t,
                              ),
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

String formatDuration(Duration d) {
  final ms = d.isNegative ? 0 : d.inSeconds;
  return '${(ms ~/ 60).toString().padLeft(2, '0')}:${(ms % 60).toString().padLeft(2, '0')}';
}

class WorkListPage extends StatefulWidget {
  const WorkListPage({
    super.key,
    required this.state,
    required this.title,
    required this.works,
    this.onRemove,
  });
  final ClientState state;
  final String title;
  final List<Work> works;
  final Future<void> Function(Work)? onRemove;

  @override
  State<WorkListPage> createState() => _WorkListPageState();
}

class _WorkListPageState extends State<WorkListPage> {
  late final works = [...widget.works];
  ClientState get state => widget.state;
  final removing = <int>{};

  Future<void> remove(Work work) async {
    setState(() => removing.add(work.id));
    try {
      await widget.onRemove!(work);
      if (mounted) setState(() => works.remove(work));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.croonText("移除失败：{0}", [e]))),
        );
      }
    } finally {
      if (mounted) setState(() => removing.remove(work.id));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title)),
    body: works.isEmpty
        ? Center(
            child: Text(
              context.croonText("暂无内容"),
              style: TextStyle(color: context.colors.onSurfaceVariant),
            ),
          )
        : ListView.builder(
            itemCount: works.length,
            itemBuilder: (context, i) {
              final work = works[i];
              return ListTile(
                leading: WorkCover(api: state.api, work: work, size: 50),
                title: Text(work.title),
                subtitle: Text(work.author),
                trailing: widget.onRemove == null
                    ? const Icon(Icons.chevron_right)
                    : IconButton(
                        onPressed: removing.contains(work.id)
                            ? null
                            : () => remove(work),
                        tooltip: context.croonText("移出书单"),
                        icon: const Icon(Icons.remove_circle_outline),
                      ),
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
  const BookmarksPage({super.key, required this.state, this.work});
  final ClientState state;
  final Work? work;
  @override
  State<BookmarksPage> createState() => _BookmarksPageState();
}

class _BookmarksPageState extends State<BookmarksPage> {
  late Future<List<Map<String, dynamic>>> future;
  void load() {
    final work = widget.work;
    future = work == null
        ? widget.state.api.listAll(
            '/works',
            'works',
            query: {'content_type': 'audiobook'},
          )
        : widget.state.api.list('/works/${work.id}/bookmarks', 'bookmarks');
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.croonText("书签"))),
    body: FutureBuilder<List<Map<String, dynamic>>>(
      future: future,
      builder: (context, snap) {
        if (snap.hasError) {
          return Center(
            child: Text(context.croonText("加载失败：{0}", [snap.error])),
          );
        }
        if (!snap.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        if (widget.work == null) {
          final works = snap.data!
              .map(Work.fromJson)
              .where((work) => work.contentType == 'audiobook')
              .toList();
          if (works.isEmpty) {
            return Center(child: Text(context.croonText("暂无有声书")));
          }
          return ListView.builder(
            itemCount: works.length,
            itemBuilder: (context, i) {
              final work = works[i];
              return ListTile(
                leading: const Icon(Icons.menu_book_outlined),
                title: Text(work.title),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        BookmarksPage(state: widget.state, work: work),
                  ),
                ),
              );
            },
          );
        }
        if (snap.data!.isEmpty) {
          return Center(child: Text(context.croonText("暂无书签")));
        }
        return ListView(
          children: snap.data!
              .map(
                (b) => ListTile(
                  title: Text(
                    context.croonText("位置 {0}", [
                      formatDuration(
                        Duration(milliseconds: (b['offset_ms'] as num).toInt()),
                      ),
                    ]),
                  ),
                  subtitle: Text('${b['note'] ?? ''}'),
                  trailing: IconButton(
                    tooltip: context.croonText("删除书签"),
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
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(context.croonText("删除失败：{0}", [e])),
                            ),
                          );
                        }
                      }
                    },
                  ),
                  onTap: () async {
                    try {
                      await widget.state.openWork(
                        widget.work!,
                        requestedTrack: (b['track_id'] as num?)?.toInt(),
                        requestedOffset: Duration(
                          milliseconds: (b['offset_ms'] as num).toInt(),
                        ),
                      );
                      if (context.mounted) {
                        await Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => PlayerPage(state: widget.state),
                          ),
                        );
                      }
                    } catch (e) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(context.croonText("播放失败：{0}", [e])),
                          ),
                        );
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
    ).showSnackBar(SnackBar(content: Text(context.croonText("请先创建音乐歌单"))));
    return;
  }
  final id = await showModalBottomSheet<int>(
    context: context,
    builder: (sheet) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          ListTile(title: Text(context.croonText("添加到歌单"))),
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
      ).showSnackBar(SnackBar(content: Text(context.croonText("已添加到歌单"))));
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.croonText("添加失败：{0}", [e]))),
      );
    }
  }
}

class SongListPage extends StatefulWidget {
  const SongListPage({
    super.key,
    required this.state,
    required this.title,
    required this.songs,
    this.playlistId,
  });
  final ClientState state;
  final String title;
  final List<Song> songs;
  final int? playlistId;

  @override
  State<SongListPage> createState() => _SongListPageState();
}

class _SongListPageState extends State<SongListPage> {
  late final songs = [...widget.songs];
  bool editing = false, saving = false;
  ClientState get state => widget.state;

  Future<void> change(Future<void> Function() action) async {
    if (saving) return;
    setState(() => saving = true);
    try {
      await action();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> reorder(int from, int to) => change(() async {
    final ordered = [...songs];
    ordered.insert(to, ordered.removeAt(from));
    await state.api.request(
      'PUT',
      '/playlists/${widget.playlistId}/tracks/order',
      body: {'track_ids': ordered.map((song) => song.id).toList()},
    );
    if (mounted) {
      setState(
        () => songs
          ..clear()
          ..addAll(ordered),
      );
    }
  });

  Future<void> remove(Song song) => change(() async {
    await state.api.request(
      'DELETE',
      '/playlists/${widget.playlistId}/tracks/${song.id}',
    );
    if (mounted) setState(() => songs.remove(song));
    unawaited(state.refresh());
  });

  Widget row(int i) {
    final song = songs[i];
    final work = song.albumWork;
    return ListTile(
      key: ValueKey(song.id),
      leading: Icon(Icons.music_note, color: context.colors.primary),
      title: Text(song.title),
      subtitle: Text(
        '${song.artist.isEmpty ? context.croonText("未知歌手") : song.artist} · ${song.album}',
      ),
      trailing: editing
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  onPressed: saving ? null : () => remove(song),
                  tooltip: context.croonText("移出歌单"),
                  icon: const Icon(Icons.remove_circle_outline),
                ),
                if (!saving)
                  ReorderableDragStartListener(
                    index: i,
                    child: const Icon(Icons.drag_handle),
                  ),
              ],
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TrackCacheButton(state: state, work: work, track: song.track),
                SongActions(state: state, song: song),
              ],
            ),
      onTap: editing
          ? null
          : () => change(() async {
              await state.openSongs(songs, i);
              if (mounted) {
                await Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => PlayerPage(state: state),
                  ),
                );
              }
            }),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.title),
      actions: [
        if (widget.playlistId != null)
          TextButton(
            onPressed: saving ? null : () => setState(() => editing = !editing),
            child: Text(
              editing ? context.croonText("完成") : context.croonText("编辑"),
            ),
          ),
      ],
    ),
    body: songs.isEmpty
        ? Center(child: Text(context.croonText("暂无歌曲")))
        : editing
        ? ReorderableListView.builder(
            itemCount: songs.length,
            buildDefaultDragHandles: false,
            onReorderItem: reorder,
            itemBuilder: (_, i) => row(i),
          )
        : ListView.builder(
            itemCount: songs.length,
            itemBuilder: (_, i) => row(i),
          ),
  );
}

class SongActions extends StatelessWidget {
  const SongActions({super.key, required this.state, required this.song});
  final ClientState state;
  final Song song;

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    tooltip: context.croonText("歌曲操作"),
    itemBuilder: (_) => [
      PopupMenuItem(
        value: 'next',
        enabled:
            state.currentWork?.contentType == 'music' &&
            state.currentTrack?.id != song.id,
        child: Text(context.croonText("下一首播放")),
      ),
      PopupMenuItem(value: 'playlist', child: Text(context.croonText("添加到歌单"))),
    ],
    onSelected: (action) {
      if (action == 'next') {
        state.playNext(song);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.croonText("已加入下一首"))));
      } else {
        unawaited(addSongToPlaylist(context, state, song));
      }
    },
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
  Future<void> create([Map<String, dynamic>? playlist]) async {
    final editing = playlist != null;
    final initial = editing ? '${playlist['title']}' : '';
    String name = initial;
    final title = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          editing
              ? context.croonText("重命名")
              : (music ? context.croonText("新建歌单") : context.croonText("新建书单")),
        ),
        content: TextFormField(
          initialValue: initial,
          onChanged: (value) => name = value,
          autofocus: true,
          decoration: InputDecoration(labelText: context.croonText("名称")),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(context.croonText("取消")),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, name.trim()),
            child: Text(
              editing ? context.croonText("保存") : context.croonText("创建"),
            ),
          ),
        ],
      ),
    );
    if (title == null || title.isEmpty) return;
    try {
      await widget.state.api.request(
        editing ? 'PATCH' : 'POST',
        editing ? '/playlists/${playlist['id']}' : '/playlists',
        body: {
          'title': title,
          if (!editing) 'content_type': widget.contentType,
        },
      );
      await widget.state.refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.croonText("保存失败：{0}", [e]))),
        );
      }
    }
  }

  Future<void> delete(Map<String, dynamic> playlist) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.croonText("删除「{0}」？", [playlist['title']])),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.croonText("取消")),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.croonText("删除")),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.state.api.request('DELETE', '/playlists/${playlist['id']}');
      await widget.state.refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.croonText("删除失败：{0}", [e]))),
        );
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
                playlistId: playlist['id'] as int,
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
                onRemove: (work) async {
                  await widget.state.api.request(
                    'DELETE',
                    '/playlists/${playlist['id']}/items/${work.id}',
                  );
                  unawaited(widget.state.refresh());
                },
              ),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.croonText("加载失败：{0}", [e]))),
        );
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
          title: Text(
            music ? context.croonText("歌单") : context.croonText("书单"),
          ),
          actions: [
            IconButton(
              tooltip: music
                  ? context.croonText("新建歌单")
                  : context.croonText("新建书单"),
              onPressed: create,
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        body: lists.isEmpty
            ? Center(
                child: Text(
                  music ? context.croonText("暂无歌单") : context.croonText("暂无书单"),
                ),
              )
            : ListView(
                children: lists
                    .map(
                      (p) => ListTile(
                        leading: Icon(
                          Icons.queue_music,
                          color: context.colors.primary,
                        ),
                        title: Text('${p['title']}'),
                        subtitle: Text(
                          context.croonText(music ? "{0} 首歌曲" : "{0} 部作品", [
                            p['item_count'],
                          ]),
                        ),
                        trailing: PopupMenuButton<String>(
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              value: 'rename',
                              child: Text(context.croonText("重命名")),
                            ),
                            PopupMenuItem(
                              value: 'delete',
                              child: Text(context.croonText("删除")),
                            ),
                          ],
                          onSelected: (action) =>
                              action == 'rename' ? create(p) : delete(p),
                        ),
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
      (context.croonText("作品"), '${stats?['works'] ?? '—'}'),
      (context.croonText("音轨"), '${stats?['tracks'] ?? '—'}'),
      (context.croonText("媒体源"), '${stats?['sources'] ?? '—'}'),
      (context.croonText("进度记录"), '${stats?['listening'] ?? '—'}'),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(context.croonText("媒体库统计"))),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              Text(
                context.croonText("服务端汇总"),
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(
                context.croonText("此数据来自服务端全站统计，并非个人累计收听时长。"),
                style: TextStyle(
                  color: context.colors.onSurfaceVariant,
                  fontSize: 12,
                ),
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
                          child: metric(context, v.$1, v.$2),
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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.croonText("扫描完成，媒体库已刷新。"))),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.croonText("扫描失败：{0}", [e]))),
        );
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
        title: Text(context.croonText("媒体源")),
        actions: [
          IconButton(
            onPressed: widget.state.refresh,
            icon: const Icon(Icons.refresh),
            tooltip: context.croonText("刷新"),
          ),
        ],
      ),
      body: widget.state.sources.isEmpty
          ? Center(child: Text(context.croonText("暂无媒体源")))
          : ListView(
              children: widget.state.sources.map((source) {
                final id = source['id'] as int;
                return ListTile(
                  leading: Icon(Icons.storage, color: context.colors.primary),
                  title: Text('${source['title']}'),
                  subtitle: Text('${source['kind']}'),
                  trailing: widget.state.api.member?['admin'] == true
                      ? TextButton(
                          onPressed: scanning.contains(id)
                              ? null
                              : () => scan(id),
                          child: Text(
                            scanning.contains(id)
                                ? context.croonText("扫描中")
                                : context.croonText("扫描"),
                          ),
                        )
                      : null,
                );
              }).toList(),
            ),
    ),
  );
}
