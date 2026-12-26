import 'dart:async';
import 'dart:math' show Random, max, min;
import 'dart:ui' show FontFeature, ImageFilter;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderSliver;
import 'package:flutter/services.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'src/api.dart';
import 'src/audio_cache.dart';
import 'src/client_state.dart';
import 'src/book_credits.dart';
import 'src/book_metadata.dart';
import 'src/cache_page.dart';
import 'src/chapter_label.dart';
import 'src/chapter_playback.dart';
import 'src/cover_image.dart';
import 'src/desktop_window.dart';
import 'src/feedback_page.dart';
import 'src/media_controls.dart';
import 'src/playback_device.dart';
import 'src/podcast_playback.dart';
import 'src/scrape_pages.dart';
import 'src/scroll_top_title.dart';
import 'src/saved_session.dart';
import 'src/scrape.dart';
import 'src/updater.dart';
import 'src/localization.dart';
import 'src/media_search.dart';

part 'src/appearance.dart';
part 'src/book_detail.dart';
part 'src/player_page.dart';
part 'src/reader_page.dart';
part 'src/podcast_page.dart';
part 'src/podcast_transport.dart';
part 'src/session_pages.dart';
part 'src/library_pages.dart';
part 'src/mini_windows.dart';
part 'src/desktop_tray.dart';

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.linux) {
    JustAudioMediaKit.title = '沐声';
    JustAudioMediaKit.ensureInitialized(windows: false);
  }
  await initializeMediaControls();
  await DesktopWindow.instance.initialize();
  runApp(const CroonApp());
}

bool? _phonePortrait;

/// Phones stay in portrait; tablets and desktops rotate freely.
void _lockPhonePortrait(Size size) {
  if (kIsWeb) return;
  final phone = size.shortestSide < 600;
  if (_phonePortrait == phone) return;
  _phonePortrait = phone;
  unawaited(
    SystemChrome.setPreferredOrientations(
      phone ? [DeviceOrientation.portraitUp] : DeviceOrientation.values,
    ),
  );
}

class CroonApp extends StatefulWidget {
  const CroonApp({super.key, this.apiFactory});
  final CroonApi Function(Uri)? apiFactory;

  @override
  State<CroonApp> createState() => _CroonAppState();
}

class _CroonAppState extends State<CroonApp> {
  late final Future<SharedPreferences> _preferences;
  final _navigatorKey = GlobalKey<NavigatorState>();
  ThemeMode? _mode;
  Locale? _locale;
  bool _languageChanged = false;

  @override
  void initState() {
    super.initState();
    _preferences = SharedPreferences.getInstance();
    unawaited(_restoreAppearance());
    unawaited(_restoreLocale());
    final window = DesktopWindow.instance;
    if (window.supported) {
      window.confirmClose = _confirmWindowClose;
      window.beforeExit = _saveBeforeExit;
    }
  }

  Future<void> _saveBeforeExit() async {
    await _activeClient.value?.stopPlayback();
  }

  Future<({DesktopCloseBehavior behavior, bool remember})?>
  _confirmWindowClose() async {
    final context = _navigatorKey.currentContext;
    if (context == null || !context.mounted) return null;
    var remember = false;
    final choice = await showDialog<DesktopCloseBehavior>(
      context: context,
      barrierColor: Colors.black38,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final theme = Theme.of(context);
          final colors = theme.colorScheme;
          final radius = BorderRadius.circular(24);
          return Dialog(
            backgroundColor: Colors.transparent,
            elevation: 0,
            insetPadding: const EdgeInsets.all(16),
            constraints: const BoxConstraints(maxWidth: 380),
            child: ClipRRect(
              borderRadius: radius,
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                child: Material(
                  color: colors.surfaceContainerHigh.withValues(alpha: 0.82),
                  shape: RoundedRectangleBorder(
                    borderRadius: radius,
                    side: BorderSide(
                      color: colors.outlineVariant.withValues(alpha: 0.6),
                    ),
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          context.croonText("关闭 沐声"),
                          style: theme.textTheme.titleLarge,
                        ),
                        const SizedBox(height: 8),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(context.croonText("记住我的选择")),
                          value: remember,
                          onChanged: (value) =>
                              update(() => remember = value ?? false),
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            TextButton(
                              onPressed: () => Navigator.pop(context),
                              child: Text(context.croonText("取消")),
                            ),
                            OutlinedButton(
                              onPressed: () => Navigator.pop(
                                context,
                                DesktopCloseBehavior.minimize,
                              ),
                              child: Text(context.croonText("最小化")),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.pop(
                                context,
                                DesktopCloseBehavior.exit,
                              ),
                              child: Text(context.croonText("退出")),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
    return choice == null ? null : (behavior: choice, remember: remember);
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

  Future<void> _restoreLocale() async {
    try {
      final preferences = await _preferences;
      if (!mounted || _languageChanged) return;
      _setLocale(croonLocaleForTag(preferences.getString(_languageKey)));
    } on Exception {
      // Use the system language when preferences cannot be read.
    }
  }

  void _setLocale(Locale? locale) {
    if (_locale == locale) return;
    setCroonUiLocale(
      locale ??
          resolveCroonLocale(
            WidgetsBinding.instance.platformDispatcher.locales,
          ),
    );
    setState(() => _locale = locale);
  }

  Future<void> _changeLocale(Locale? locale) async {
    _languageChanged = true;
    _setLocale(locale);
    try {
      await (await _preferences).setString(
        _languageKey,
        locale?.toLanguageTag() ?? 'system',
      );
    } on Exception {
      // Keep the selected language for the current session.
    }
  }

  @override
  void dispose() {
    final window = DesktopWindow.instance;
    if (window.confirmClose == _confirmWindowClose) {
      window.confirmClose = null;
      window.beforeExit = null;
    }
    setCroonUiLocale(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mode = _mode ?? ThemeMode.system;
    return _AppearanceScope(
      mode: mode,
      onChanged: _changeAppearance,
      locale: _locale,
      onLocaleChanged: _changeLocale,
      child: MaterialApp(
        navigatorKey: _navigatorKey,
        locale: _locale,
        title: '沐声',
        supportedLocales: croonLocales,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        localeListResolutionCallback: (locales, _) {
          final resolved = _locale ?? resolveCroonLocale(locales);
          setCroonUiLocale(resolved);
          return resolved;
        },
        debugShowCheckedModeBanner: false,
        theme: _lightTheme,
        darkTheme: _darkTheme,
        themeMode: mode,
        builder: (context, child) {
          _lockPhonePortrait(MediaQuery.sizeOf(context));
          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: Theme.of(context).brightness == Brightness.dark
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark,
            child: _DesktopWindowHost(child: child!),
          );
        },
        home: LoginPage(apiFactory: widget.apiFactory),
      ),
    );
  }
}

class ClientShell extends StatefulWidget {
  const ClientShell({
    super.key,
    required this.state,
    required this.onSwitchAccount,
  });
  final ClientState state;
  final VoidCallback onSwitchAccount;
  @override
  State<ClientShell> createState() => _ClientShellState();
}

const _mediaLabels = {'audiobook': '有声书', 'music': '音乐', 'podcast': '播客'};

class _ClientShellState extends State<ClientShell> with WidgetsBindingObserver {
  static const _mediaKey = 'croon.enabled_media';
  final _enabled = ValueNotifier(_mediaLabels.keys.toSet());

  /// 首页随机文案，整个会话内保持不变，避免每次重建都跳变。
  static const _homeTaglines = [
    "沐声，听见喜欢。",
    "沐声，把世界调小一点。",
    "沐声，让喜欢有声。",
    "沐声，戴上耳机，放松一下。",
    "沐声，把时间留给自己。",
    "沐声，给心情放个假。",
  ];
  final _homeTagline = _homeTaglines[Random().nextInt(_homeTaglines.length)];

  /// 与服务端 `homeGreeting()` 相同的分段，保证两端一致。
  String _homeGreeting() {
    final hour = DateTime.now().hour;
    if (hour < 5 || hour >= 23) return context.croonText("晚上好");
    if (hour < 11) return context.croonText("早上好");
    if (hour < 13) return context.croonText("中午好");
    if (hour < 18) return context.croonText("下午好");
    return context.croonText("晚上好");
  }

  bool get _podcastOnly =>
      _enabled.value.length == 1 && _enabled.value.contains('podcast');

  void _applyMedia(Set<String> types) {
    if (types.isEmpty || !mounted) return;
    final type = types.contains(contentType)
        ? contentType
        : types.firstWhere((t) => t != 'podcast', orElse: () => 'podcast');
    final podcast =
        type == 'podcast' || (_showPodcasts && types.contains('podcast'));
    if (type != contentType || podcast != _showPodcasts) {
      _searchDebounce?.cancel();
      _searchFocus.unfocus();
      _search.clear();
      query = '';
      source = null;
      musicView = 'songs';
      _musicDetailRequest++;
      _musicDetail = null;
      _songSelection.clear();
    }
    setState(() {
      _enabled.value = types;
      if (type != 'podcast') contentType = type;
      _showPodcasts = podcast;
      if (_podcastOnly && tab == 0) tab = 1;
    });
    if (tab == 1 &&
        !podcast &&
        !s.showOfflineLibrary &&
        !s.libraryMatches(contentType, musicView, query, _activeSource)) {
      unawaited(loadLibrary(reset: true, showCached: true));
    }
  }

  Future<void> _changeMedia(String type, bool enable) async {
    final previous = _enabled.value;
    final next = {...previous};
    if (enable) {
      next.add(type);
    } else {
      next.remove(type);
    }
    if (next.isEmpty) return;
    _applyMedia(next);
    try {
      final prefs = await SharedPreferences.getInstance();
      if (await prefs.setStringList(_mediaKey, next.toList())) return;
    } catch (_) {
      // 保存失败时恢复开关，避免显示与重启后的状态不一致。
    }
    if (mounted && identical(_enabled.value, next)) {
      _applyMedia(previous);
      tell(context.croonText("保存失败：{0}", [context.croonText("内容类型")]));
    }
  }

  int tab = 0;
  String query = '';
  String contentType = 'audiobook';
  String musicView = 'songs';
  static const _bookListPreference = 'croon.book_library_list_mode';
  bool? _bookListPreferenceValue;
  bool get _bookListMode => _bookListPreferenceValue == true;
  final _songSelection = _SongSelection();
  Widget? _musicDetail;
  int _musicDetailRequest = 0;
  int? source;

  /// 当前内容类型下可选的媒体源。
  List<Map<String, dynamic>> get _typeSources => s.sources
      .where((item) => (item['content_type'] ?? 'audiobook') == contentType)
      .toList();

  /// 只有一个媒体源时，筛选没有意义，不显示下拉。
  bool get _showSourceFilter => _typeSources.length > 1;

  /// 下拉隐藏时不带来源筛选，避免留下看不见的过滤条件。
  int? get _activeSource => _showSourceFilter ? source : null;

  Timer? _searchDebounce;
  Timer? _musicArtworkPoll;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _libraryScroll = ScrollController();
  ClientState get s => widget.state;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _search.addListener(_searchEdited);
    _musicArtworkPoll = Timer.periodic(const Duration(seconds: 5), (_) {
      if (tab == 1 &&
          contentType == 'music' &&
          !_showPodcasts &&
          ModalRoute.of(context)?.isCurrent == true) {
        unawaited(s.checkMusicLibraryRevision());
      }
    });
    if (!s.offline && Updater.target?.opensReleasePage == true) {
      unawaited(UpdateNotice.instance.refresh());
    }
    unawaited(_loadLibraryPreferences());
    unawaited(DesktopTray.instance.attach(s));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _activeClient.value = s;
    });
  }

  Future<void> _loadLibraryPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getStringList(_mediaKey);
    if (saved != null) {
      _applyMedia(_mediaLabels.keys.where(saved.contains).toSet());
    }
    if (mounted && _bookListPreferenceValue == null) {
      setState(
        () => _bookListPreferenceValue = prefs.getBool(_bookListPreference),
      );
    }
  }

  Future<void> _toggleBookListMode() async {
    final next = !_bookListMode;
    setState(() => _bookListPreferenceValue = next);
    if (_libraryScroll.hasClients) _libraryScroll.jumpTo(0);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_bookListPreference, next);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 托盘菜单是 runner 里的自绘窗口，文案和配色由这里同步过去。
    final colors = Theme.of(context).colorScheme;
    DesktopTray.instance.updateAppearance(
      show: context.croonText("显示主界面"),
      quit: context.croonText("退出 Croon"),
      dark: Theme.of(context).brightness == Brightness.dark,
      surface: colors.surfaceContainerHigh,
      text: colors.onSurface,
      dim: colors.onSurfaceVariant,
      accent: colors.primary,
      onAccent: colors.onPrimary,
      divider: colors.outlineVariant,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      unawaited(s.saveProgress());
      s.currentPodcastPlayback?.checkpoint();
    } else if (state == AppLifecycleState.resumed) {
      unawaited(s.cache.refreshNetwork());
      unawaited(s.reconnect());
      unawaited(s.syncPendingProgress());
    }
  }

  @override
  void dispose() {
    if (_activeClient.value == s) _activeClient.value = null;
    _searchDebounce?.cancel();
    _musicArtworkPoll?.cancel();
    _enabled.dispose();
    _search.dispose();
    _searchFocus.dispose();
    _libraryScroll.dispose();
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
      if (mounted &&
          tab == 1 &&
          !_showPodcasts &&
          contentType == 'audiobook' &&
          !s.offline) {
        unawaited(loadLibrary(reset: true, keepVisible: true));
      }
    } catch (e) {
      if (mounted) tell(context.croonText("打开失败：{0}", [e]));
    }
  }

  Future<void> showPlayer() async {
    if (s.opening || s.currentWork != null) {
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
    builder: (context, _) => s.showOfflineLibrary
        ? offlineShell()
        : _adaptiveScaffold(
            index: _podcastOnly ? tab - 1 : tab,
            onSelect: (index) {
              final v = _podcastOnly ? index + 1 : index;
              if (v != 1) _searchFocus.unfocus();
              // 反复点当前页签不该重新拉数据，否则列表会闪。
              if (v == tab) return;
              setState(() => tab = v);
              if (v == 2) unawaited(UpdateNotice.instance.refresh());
              if (v == 1 &&
                  !_showPodcasts &&
                  !s.libraryLoading &&
                  !s.libraryMatches(contentType, musicView, query, _activeSource)) {
                loadLibrary(reset: true);
              }
            },
            items: [
              if (!_podcastOnly) (Icons.home_outlined, context.croonText("主页")),
              (Icons.library_books_outlined, context.croonText("媒体库")),
              (Icons.tune, context.croonText("设置")),
            ],
            body: Column(
              children: [
                if (s.offline)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        Expanded(child: Text(context.croonText("正在重新连接…"))),
                        TextButton(
                          onPressed: s.reconnect,
                          child: Text(context.croonText("重试")),
                        ),
                      ],
                    ),
                  ),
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
                    children: [
                      if (_podcastOnly) const SizedBox.shrink() else home(),
                      library(),
                      settings(),
                    ],
                  ),
                ),
                _playbackBar(),
              ],
            ),
          ),
  );

  Widget _navigationIcon(IconData icon) {
    if (icon != Icons.tune) return Icon(icon);
    return ListenableBuilder(
      listenable: UpdateNotice.instance,
      builder: (context, _) => Badge(
        isLabelVisible: UpdateNotice.instance.available,
        child: Icon(icon),
      ),
    );
  }

  /// Phones get a bottom bar; wide windows (desktop, tablets) get a side rail
  /// and a roomier content column.
  Widget _adaptiveScaffold({
    required int index,
    required ValueChanged<int> onSelect,
    required List<(IconData, String)> items,
    required Widget body,
  }) {
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final content = SafeArea(
      bottom: false,
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: wide ? double.infinity : 620),
          child: body,
        ),
      ),
    );
    if (!wide) {
      return Scaffold(
        body: content,
        bottomNavigationBar: NavigationBar(
          selectedIndex: index,
          onDestinationSelected: onSelect,
          // 底部页签贴近屏幕下沿，高度收窄，避免底部空出一大块。
          height: 58,
          labelPadding: const EdgeInsets.only(top: 2),
          backgroundColor: context.colors.surfaceContainerLow,
          indicatorColor: context.colors.secondaryContainer,
          destinations: [
            for (final (icon, label) in items)
              NavigationDestination(icon: _navigationIcon(icon), label: label),
          ],
        ),
      );
    }
    // iPad-settings style: a sidebar of full-width rows on the left, the
    // selected page on the right. Both stretch with the window.
    final sidebar = (MediaQuery.sizeOf(context).width * .26).clamp(
      240.0,
      380.0,
    );
    return Scaffold(
      body: Row(
        children: [
          SizedBox(
            width: sidebar,
            child: Material(
              color: context.colors.surfaceContainerLow,
              child: SafeArea(
                right: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 28, 24, 16),
                      child: Row(
                        children: [
                          Icon(Icons.graphic_eq, color: context.colors.primary),
                          const SizedBox(width: 10),
                          const Text(
                            '沐声',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                    for (final (i, (icon, label)) in items.indexed)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 2, 12, 2),
                        child: ListTile(
                          selected: i == index,
                          selectedColor: context.colors.onSecondaryContainer,
                          selectedTileColor: context.colors.secondaryContainer,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          leading: _navigationIcon(icon),
                          title: Text(
                            label,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          onTap: () => onSelect(i),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const VerticalDivider(width: 1),
          Expanded(child: content),
        ],
      ),
    );
  }

  bool _showPodcasts = false;

  void _openPodcasts() {
    if (!_enabled.value.contains('podcast')) return;
    _searchFocus.unfocus();
    _searchDebounce?.cancel();
    setState(() {
      _showPodcasts = true;
      _musicDetailRequest++;
      _musicDetail = null;
      _songSelection.clear();
      if (s.showOfflineLibrary) {
        offlineTab = 0;
      } else {
        tab = 1;
      }
    });
  }

  Widget _playbackBar() {
    if (s.opening) return _AudioPlaybackBar(state: s, onOpen: showPlayer);
    final podcast = s.currentPodcastPlayback;
    if (podcast != null && podcast.episode != null) {
      if (_showPodcasts &&
          (s.showOfflineLibrary ? offlineTab == 0 : tab == 1)) {
        return const SizedBox.shrink();
      }
      return _PodcastTransport(
        playback: podcast,
        compact: true,
        onOpen: _openPodcasts,
      );
    }
    return _AudioPlaybackBar(state: s, onOpen: showPlayer);
  }

  Widget typeSwitch({bool showPodcasts = false}) {
    final types = _enabled.value.where((t) => showPodcasts || t != 'podcast');
    if (types.length < 2) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: SegmentedButton<String>(
        showSelectedIcon: false,
        segments: [
          for (final type in _mediaLabels.keys.where(types.contains))
            ButtonSegment(
              value: type,
              label: Text(context.croonText(_mediaLabels[type]!)),
            ),
        ],
        selected: {showPodcasts && _showPodcasts ? 'podcast' : contentType},
        onSelectionChanged: (value) => _setMediaType(value.single),
      ),
    );
  }

  void _setMediaType(String type) {
    if (!_enabled.value.contains(type)) return;
    if (type == 'podcast') {
      _openPodcasts();
      return;
    }
    if (type == contentType && !_showPodcasts) return;
    _searchFocus.unfocus();
    setState(() {
      _showPodcasts = false;
      contentType = type;
      source = null;
      query = '';
      _search.clear();
      musicView = 'songs';
    });
    if (tab == 1 && !s.showOfflineLibrary) {
      unawaited(loadLibrary(reset: true, showCached: true));
    }
  }

  Widget _mediaTypeMenu() => _enabled.value.length == 1
      ? const SizedBox.shrink()
      : ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 176),
          child: _LibraryDropdown<String>(
            tooltip: context.croonText("内容类型"),
            value: _showPodcasts ? 'podcast' : contentType,
            options: {
              if (_enabled.value.contains('audiobook'))
                'audiobook': (
                  context.croonText("有声书"),
                  Icons.menu_book_outlined,
                ),
              if (_enabled.value.contains('music'))
                'music': (context.croonText("音乐"), Icons.music_note_outlined),
              if (_enabled.value.contains('podcast'))
                'podcast': (context.croonText("播客"), Icons.podcasts_outlined),
            },
            onSelected: _setMediaType,
          ),
        );

  Widget home() {
    final recent = s.homeRecent(contentType);
    final latest = recent?.work;
    final song = recent?.song;
    final music = contentType == 'music';
    final selectedSong = song != null &&
        (s.opening ? s.openingTrack?.id == song.id : s.currentSongId == song.id);
    final homeSongPlaying = song != null &&
        s.currentSongId == song.id &&
        (s.player.playing || s.waitingForPlayback);
    final main = <Widget>[
      Text(
        context.croonText("{0}，欢迎回来", [_homeGreeting()]),
        style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800),
      ),
      const SizedBox(height: 4),
      Text(
        context.croonText(_homeTagline),
        style: TextStyle(color: context.colors.onSurfaceVariant),
      ),
      const SizedBox(height: 16),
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
          onTap: () => _openRecent(context, s, recent!),
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: context.colors.primary,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Row(
              children: [
                WorkCover(
                  api: s.api,
                  work: latest,
                  size: 68,
                  trackCoverId: selectedSong
                      ? s.displayedCoverId
                      : song?.trackCover == true ? song!.id : null,
                  coverHash: selectedSong ? s.displayedCoverHash : song?.coverHash,
                  offline: s.offline,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        music ? song?.title ?? latest.title : bookName(latest),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.colors.onPrimary,
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        music
                            ? (song?.artist ?? latest.author)
                            : _bookSubtitle(context, recent!),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: context.colors.onPrimary),
                      ),
                    ],
                  ),
                ),
                if (music && song != null)
                  IconButton(
                    tooltip: context.croonText(homeSongPlaying ? "暂停" : "播放"),
                    color: context.colors.onPrimary,
                    icon: selectedSong && s.loadingPlayback
                        ? const _PlaybackSpinner()
                        : Icon(homeSongPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded),
                    onPressed: selectedSong && s.loadingPlayback ? null : () async {
                      try {
                        if (s.currentSongId == song.id) {
                          await s.togglePlayback();
                        } else {
                          await s.resumeSongs(song);
                        }
                      } catch (e) {
                        if (mounted) tell(context.croonText("播放失败：{0}", [e]));
                      }
                    },
                  )
                else
                  Icon(Icons.chevron_right, color: context.colors.onPrimary),
              ],
            ),
          ),
        ),
    ];
    final stats = <Widget>[
      _sectionHeader(
        context.croonText("收听统计"),
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => StatsPage(state: s, initialType: contentType),
          ),
        ),
      ),
      const SizedBox(height: 8),
      _homeTrend(),
    ];
    final recents = <Widget>[
      _sectionHeader(
        context.croonText("最近收听"),
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => _HistoryPage(state: s, initialType: contentType),
          ),
        ),
      ),
      if ((s.recentLists[contentType] ?? const []).isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            music
                ? context.croonText("暂无音乐播放记录，去媒体库听一首吧。")
                : context.croonText("暂无收听记录，去媒体库选择一部作品吧。"),
            style: TextStyle(color: context.colors.onSurfaceVariant),
          ),
        )
      else
        for (final item in s.recentLists[contentType]!) _recentTile(item),
    ];
    return RefreshIndicator(
      onRefresh: s.refresh,
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          ...main,
          const SizedBox(height: 22),
          ...recents,
          if (!music && s.seriesSuggestions.isNotEmpty) ...[
            const SizedBox(height: 22),
            Text(
              context.croonText("系列下一部"),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            for (final book in s.seriesSuggestions)
              ListTile(
                leading: WorkCover(api: s.api, work: book, size: 44),
                title: Text(
                  book.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  book.narrator.isEmpty ? book.author : book.narrator,
                ),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => WorkPage(state: s, work: book),
                  ),
                ),
              ),
          ],
          const SizedBox(height: 22),
          ...stats,
        ],
      ),
    );
  }

  Widget _sectionHeader(String title, VoidCallback onMore) => Row(
    children: [
      Expanded(
        child: Text(
          title,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
        ),
      ),
      TextButton(onPressed: onMore, child: Text(context.croonText("查看全部 ›"))),
    ],
  );

  Widget _homeTrend() {
    final data = s.trends[contentType];
    final series = data == null ? null : _trendSeries(data);
    if (series == null || !series.durations.any((value) => value != null)) {
      return Text(
        s.loading && data == null ? '' : context.croonText("暂无收听统计"),
        style: TextStyle(color: context.colors.onSurfaceVariant),
      );
    }
    return _ListeningTrend(
      key: ValueKey(contentType),
      dates: series.dates,
      durations: series.durations,
      durationLabel: (value) => _durationText(context, value),
    );
  }

  /// "演播 · 第 3/120 集" for audiobooks, never a file name.
  String _bookSubtitle(BuildContext context, RecentItem item) {
    final work = item.work;
    final chapter = chapterLabel(context, item.chapterOrdinal, work.trackCount);
    return [
      if (work.narrator.isNotEmpty) work.narrator,
      if (chapter.isNotEmpty)
        chapter
      else if (work.trackCount > 0)
        context.croonText("{0} 集", [work.trackCount]),
    ].join(' · ');
  }

  Widget _recentTile(RecentItem item) {
    final music = item.work.contentType == 'music';
    final song = item.song;
    final artist = (song?.artist ?? item.work.author).trim();
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: WorkCover(
        api: s.api,
        work: item.work,
        size: 48,
        trackCoverId: song?.trackCover == true ? song!.id : null,
        coverHash: song?.trackCover == true ? song!.coverHash : null,
      ),
      title: Text(
        music ? song?.title ?? item.work.title : bookName(item.work),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: _historyDetails(
        context,
        music
            ? (artist.isEmpty ? context.croonText("未知歌手") : artist)
            : _bookSubtitle(context, item),
        item.position.device,
      ),
      onTap: () => _openRecent(context, s, item),
    );
  }

  String get _searchHint => contentType == 'music'
      ? context.croonText("搜索歌曲、歌手、专辑")
      : context.croonText("搜索作品、作者、演播者");

  void _searchEdited() {
    if (!_searchFocus.hasFocus ||
        (s.showOfflineLibrary ? offlineTab != 0 : tab != 1)) {
      return;
    }
    final value = _search.value;
    if (value.isComposingRangeValid && !value.composing.isCollapsed) {
      _searchDebounce?.cancel();
      return;
    }
    final next = value.text.trim();
    if (next == query) {
      _searchDebounce?.cancel();
      return;
    }
    if (s.showOfflineLibrary) {
      setState(() => query = next);
      return;
    }
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (_searchFocus.hasFocus) _submitSearch();
    });
  }

  void _submitSearch() {
    final value = _search.value;
    if (value.isComposingRangeValid && !value.composing.isCollapsed) return;
    setState(() => query = value.text.trim());
    if (!s.showOfflineLibrary) unawaited(loadLibrary(reset: true));
  }

  Future<void> loadLibrary({
    bool reset = false,
    bool reuseMusicSongs = false,
    bool keepVisible = false,
    bool showCached = false,
  }) {
    _searchDebounce?.cancel();
    if (reset) {
      _musicDetailRequest++;
      if (mounted && (_songSelection.active || _musicDetail != null)) {
        setState(() {
          _songSelection.clear();
          _musicDetail = null;
        });
      }
    }
    return s.browseLibrary(
      contentType,
      musicView,
      query,
      source,
      reset: reset,
      reuseMusicSongs: reuseMusicSongs,
      keepVisible: keepVisible,
      showCached: showCached,
    );
  }

  Future<void> _openMusicDetail(
    String title,
    Future<List<Song>> Function() load, {
    MusicAlbum? album,
    int? playlistId,
    Future<List<Song>> Function(Song)? loadArtistAlbum,
  }) async {
    final request = ++_musicDetailRequest;
    _searchFocus.unfocus();
    try {
      final songs = await load();
      if (!mounted ||
          request != _musicDetailRequest ||
          tab != 1 ||
          contentType != 'music') {
        return;
      }
      setState(() {
        _songSelection.clear();
        _musicDetail = SongListPage(
          key: ValueKey(request),
          state: s,
          title: title,
          songs: songs,
          playlistId: playlistId,
          album: album == null || songs.isEmpty ? album : MusicAlbum(songs),
          loadArtistAlbum: loadArtistAlbum,
          reloadSongs: load,
          onBack: () => setState(() => _musicDetail = null),
          onPlay: _playLibrarySongs,
          onBrowseSongs: playlistId == null
              ? null
              : () {
                  _search.clear();
                  setState(() {
                    query = '';
                    musicView = 'songs';
                  });
                  loadLibrary(reset: true);
                },
        );
      });
    } catch (e) {
      if (mounted && request == _musicDetailRequest) {
        tell(context.croonText("加载失败：{0}", [e]));
      }
    }
  }

  Future<void> _playLibrarySongs(List<Song> songs, int index) async {
    try {
      await s.openSongs(songs, index);
    } catch (e) {
      if (mounted) tell(context.croonText("播放失败：{0}", [e]));
    }
  }

  Widget _librarySource({bool compact = false}) {
    final options = {
      0: (context.croonText("全部"), Icons.layers_outlined),
      for (final item in s.sources)
        if ((item['content_type'] ?? 'audiobook') == contentType)
          item['id'] as int: ('${item['title']}', Icons.folder_outlined),
    };
    final selected = options.containsKey(source) ? source! : 0;
    return _LibraryDropdown<int>(
      tooltip: context.croonText("媒体源"),
      value: selected,
      options: options,
      emphasized: selected != 0,
      expandLabel: true,
      compact: compact,
      onSelected: (value) {
        setState(() => source = value == 0 ? null : value);
        loadLibrary(reset: true);
      },
    );
  }

  Widget _librarySearchField({VoidCallback? onSubmitted}) => TextField(
    controller: _search,
    focusNode: _searchFocus,
    autofocus: onSubmitted != null,
    textInputAction: TextInputAction.search,
    onSubmitted: (_) {
      _submitSearch();
      onSubmitted?.call();
    },
    decoration: InputDecoration(
      isDense: true,
      prefixIcon: const Icon(Icons.search),
      prefixIconConstraints: const BoxConstraints(minWidth: 40, minHeight: 40),
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      hintText: _searchHint,
      hintMaxLines: 1,
      suffixIconConstraints: const BoxConstraints(),
      suffixIcon: ValueListenableBuilder<TextEditingValue>(
        valueListenable: _search,
        builder: (context, value, _) => value.text.isEmpty
            ? const SizedBox.shrink()
            : IconButton(
                tooltip: context.croonText("清除搜索"),
                icon: const Icon(Icons.clear),
                onPressed: () {
                  _search.clear();
                  _submitSearch();
                },
              ),
      ),
      filled: onSubmitted == null,
      fillColor: context.colors.surfaceContainerLow,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
    ),
  );

  Future<void> _showLibrarySearch() async {
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black26,
      builder: (dialogContext) => Dialog(
        alignment: const Alignment(0, -.62),
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
              child: ColoredBox(
                color: dialogContext.colors.surfaceContainerHigh.withValues(
                  alpha: .78,
                ),
                child: _librarySearchField(
                  onSubmitted: () => Navigator.of(dialogContext).pop(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (mounted && query != _search.text.trim()) _submitSearch();
  }

  Widget _musicLibraryToolbar({required bool compact}) => Row(
    children: [
      for (final tab in [
        ('songs', "歌曲"),
        ('artists', "歌手"),
        ('playlists', "歌单"),
      ])
        Flexible(
          child: Center(
            widthFactor: 1,
            child: Tooltip(
              message: context.croonText(tab.$2),
              child: SizedBox(
                width: compact ? 50 : 56,
                height: 30,
                child: Semantics(
                  selected: musicView == tab.$1,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: const StadiumBorder(),
                      backgroundColor: musicView == tab.$1
                          ? context.colors.primaryContainer
                          : Colors.transparent,
                      foregroundColor: musicView == tab.$1
                          ? context.colors.onPrimaryContainer
                          : context.colors.onSurfaceVariant,
                      textStyle: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    onPressed: () {
                      setState(() => musicView = tab.$1);
                      loadLibrary(reset: true, reuseMusicSongs: true);
                    },
                    child: Text(
                      context.croonText(tab.$2),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      const SizedBox(width: 4),
      _librarySearchButton(),
    ],
  );

  Widget _librarySearchButton() => SizedBox.square(
    dimension: 36,
    child: IconButton(
      tooltip: context.croonText("搜索"),
      padding: EdgeInsets.zero,
      isSelected: query.isNotEmpty,
      icon: const Icon(Icons.search, size: 19),
      selectedIcon: Icon(Icons.search, size: 19, color: context.colors.primary),
      onPressed: _showLibrarySearch,
    ),
  );

  Widget _bookLibraryToolbar() => Row(
    mainAxisAlignment: MainAxisAlignment.end,
    children: [_librarySearchButton(), _bookLayoutButton()],
  );

  Widget _bookLayoutButton() => SizedBox.square(
    dimension: 36,
    child: IconButton(
      tooltip: context.croonText(_bookListMode ? "封面视图" : "列表视图"),
      padding: EdgeInsets.zero,
      icon: Icon(
        _bookListMode ? Icons.grid_view_outlined : Icons.view_list_outlined,
        size: 20,
      ),
      onPressed: _toggleBookListMode,
    ),
  );

  VoidCallback _openShelfEntry(Work work, String? seriesTitle) {
    final seriesId = work.collectionId;
    return seriesId == null || seriesTitle == null
        ? () => open(work)
        : () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => _SeriesPage(
                state: s,
                id: seriesId,
                title: seriesTitle,
                sourceId: _activeSource,
              ),
            ),
          );
  }

  SliverGridDelegate _bookGrid(double width, double inset) {
    const gap = 12.0;
    final available = width - 2 * inset;
    final columns = width < 300 ? 2 : max(3, ((available + gap) / 165).floor());
    final coverWidth = (available - (columns - 1) * gap) / columns;
    final titleHeight = MediaQuery.textScalerOf(context).scale(13) * 1.25;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      crossAxisSpacing: gap,
      mainAxisSpacing: gap,
      mainAxisExtent: coverWidth * 4 / 3 + 7 + titleHeight.ceil() + 2,
    );
  }

  Widget library() {
    if (_showPodcasts) {
      return _PodcastsPage(state: s, navigation: _mediaTypeMenu());
    }
    final music = contentType == 'music';
    if (music && _musicDetail != null) return _musicDetail!;
    final showSongs = music && musicView == 'songs';
    final showArtists = music && musicView == 'artists';
    final showPlaylists = music && musicView == 'playlists';
    final matches = s.libraryMatches(contentType, musicView, query, _activeSource);
    final rows = matches ? s.libraryRows : <Map<String, dynamic>>[];
    final filteredSongs = showSongs && matches ? s.librarySongs : <Song>[];
    final filteredArtists = showArtists ? rows : <Map<String, dynamic>>[];
    final filteredWorks = !music
        ? rows
              .where((row) => row['source_id'] != null)
              .map(Work.fromJson)
              .toList()
        : <Work>[];
    final seenSeries = <int>{};
    final shelf = [
      for (final work in filteredWorks)
        if (music ||
            !s.collections.containsKey(work.collectionId) ||
            seenSeries.add(work.collectionId!))
          work,
    ];
    return LayoutBuilder(
      builder: (context, c) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 仅让列表滚动，页头和工具栏固定。
          Padding(
            padding: c.maxWidth < 420
                ? const EdgeInsets.fromLTRB(16, 20, 16, 8)
                : const EdgeInsets.fromLTRB(24, 20, 24, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: ScrollTopTitle(
                        context.croonText("媒体库"),
                        controller: _libraryScroll,
                        style: TextStyle(
                          fontSize: c.maxWidth < 420 ? 25 : 28,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (_showSourceFilter) ...[
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: c.maxWidth < 420 ? 104 : 150,
                        ),
                        child: _librarySource(compact: c.maxWidth < 420),
                      ),
                      const SizedBox(width: 8),
                    ],
                    _mediaTypeMenu(),
                  ],
                ),
                const SizedBox(height: 8),
                if (music)
                  _musicLibraryToolbar(compact: c.maxWidth < 420)
                else
                  _bookLibraryToolbar(),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => loadLibrary(reset: true),
              child: CustomScrollView(
                key: PageStorageKey((contentType, musicView, query, _activeSource)),
                controller: _libraryScroll,
                slivers: [
                  if (music &&
                      (!showSongs || (filteredSongs.isNotEmpty && !s.offline)))
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: showSongs
                            ? const EdgeInsets.fromLTRB(14, 8, 16, 6)
                            : const EdgeInsets.fromLTRB(24, 16, 24, 12),
                        child: showSongs
                            ? _songSelection.actions(
                                context,
                                s,
                                filteredSongs.map((song) => song.id),
                                setState,
                                onPlayAll: () =>
                                    _playLibrarySongs(filteredSongs, 0),
                              )
                            : Text(
                                switch (musicView) {
                                  'artists' => context.croonText("全部歌手"),
                                  'playlists' => context.croonText("全部歌单"),
                                  _ => context.croonText("歌曲"),
                                },
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 17,
                                ),
                              ),
                      ),
                    ),
                  if (s.libraryLoading && s.libraryRows.isEmpty)
                    const SliverFillRemaining(
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (s.libraryError != null && s.libraryRows.isEmpty)
                    const SliverToBoxAdapter()
                  else if (showPlaylists)
                    SliverToBoxAdapter(
                      child: PlaylistsPage(
                        state: s,
                        contentType: 'music',
                        query: query,
                        onOpen: (playlist) => _openMusicDetail(
                          '${playlist['title']}',
                          () async => (await s.api.list(
                            '/playlists/${playlist['id']}',
                            'songs',
                          )).map(Song.fromJson).toList(),
                          playlistId: playlist['id'] as int,
                        ),
                      ),
                    )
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
                        : SliverList.separated(
                            itemCount: filteredSongs.length,
                            separatorBuilder: (_, _) => Divider(
                              height: 1,
                              indent: 66,
                              endIndent: 16,
                              color: context.colors.outlineVariant.withValues(
                                alpha: .4,
                              ),
                            ),
                            itemBuilder: (context, i) {
                              final song = filteredSongs[i],
                                  album = song.albumWork;
                              final current = s.displayedSongId == song.id;
                              final artwork = s.musicArtworkFor(song);
                              return ListTile(
                                minTileHeight: 54,
                                minVerticalPadding: 6,
                                horizontalTitleGap: 12,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                selectedTileColor: context
                                    .colors
                                    .primaryContainer
                                    .withValues(alpha: .38),
                                selected: _songSelection.ids.contains(song.id),
                                tileColor: current
                                    ? context.colors.secondaryContainer
                                    : null,
                                leading: _songSelection.active
                                    ? _songSelection.checkbox(
                                        context,
                                        song.id,
                                        song.displayTitle,
                                        setState,
                                      )
                                    : WorkCover(
                                        api: s.api,
                                        work: album,
                                        size: 38,
                                        trackCoverId: artwork.trackId,
                                        coverHash: artwork.hash,
                                      ),
                                title: Text(
                                  song.displayTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  semanticsLabel: current
                                      ? '${context.croonText("正在播放")} · ${song.displayTitle}'
                                      : null,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w500,
                                    color: current
                                        ? context.colors.onSecondaryContainer
                                        : null,
                                  ),
                                ),
                                trailing: _songSelection.active
                                    ? null
                                    : _SongRowActions(
                                        state: s,
                                        song: song,
                                        compact: c.maxWidth < 580,
                                      ),
                                onTap: _songSelection.active
                                    ? () => setState(
                                        () => _songSelection.toggle(song.id),
                                      )
                                    : () => _playLibrarySongs(filteredSongs, i),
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
                              final displayName =
                                  artist['display_name'] as String? ?? name;
                              final avatarHash = artist['avatar_hash'];
                              final hasAvatar =
                                  avatarHash is String && avatarHash.isNotEmpty;
                              const placeholder = CircleAvatar(
                                child: Icon(Icons.person_outline),
                              );
                              return ListTile(
                                leading: name.isNotEmpty && hasAvatar
                                    ? ClipOval(
                                        child: SizedBox.square(
                                          dimension: 40,
                                          child: coverImage(
                                            url: s.api.uri(
                                              '/music/artists/avatar',
                                              {
                                                'name': name,
                                                if (hasAvatar) 'v': avatarHash,
                                              },
                                            ).toString(),
                                            scope: s.api.cacheIdentity,
                                            headers: s.api.authorization,
                                            cacheOnly: s.offline,
                                            cacheWidth: 120,
                                            fallback: () => placeholder,
                                          ),
                                        ),
                                      )
                                    : placeholder,
                                title: Text(
                                  displayName.isEmpty
                                      ? context.croonText("未知歌手")
                                      : displayName,
                                ),
                                subtitle: Text(
                                  context.croonText("{0} 张专辑 · {1} 首歌", [
                                    artist['album_count'],
                                    artist['track_count'],
                                  ]),
                                ),
                                onTap: () => _openMusicDetail(
                                  name.isEmpty
                                      ? context.croonText("未知歌手")
                                      : name,
                                  () => s.artistSongs(name, _activeSource),
                                  loadArtistAlbum: (song) =>
                                      s.albumSongs(song, source),
                                ),
                              );
                            },
                          )
                  else if (filteredWorks.isEmpty)
                    SliverToBoxAdapter(
                      child: Center(
                        child: Text(
                          context.croonText("暂无作品"),
                          style: TextStyle(
                            color: context.colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    )
                  else if (_bookListMode)
                    SliverList.builder(
                      itemCount: shelf.length,
                      itemBuilder: (context, index) {
                        final work = shelf[index];
                        final series =
                            s.collections[work.collectionId]?['title']
                                as String?;
                        return _BookShelfTile(
                          state: s,
                          work: work,
                          series: series,
                          onTap: _openShelfEntry(work, series),
                        );
                      },
                    )
                  else
                    SliverPadding(
                      padding: c.maxWidth < 420
                          ? const EdgeInsets.fromLTRB(16, 12, 16, 24)
                          : const EdgeInsets.fromLTRB(24, 12, 24, 24),
                      sliver: SliverGrid.builder(
                        gridDelegate: _bookGrid(
                          c.maxWidth,
                          c.maxWidth < 420 ? 16 : 24,
                        ),
                        itemCount: shelf.length,
                        itemBuilder: (context, i) {
                          final w = shelf[i];
                          final series = s.collections[w.collectionId];
                          final seriesTitle = series?['title'] as String?;
                          final fraction = s
                              .shelfProgressFor(w)
                              ?.fraction(w.trackCount);
                          return InkWell(
                            onTap: _openShelfEntry(w, seriesTitle),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      WorkCover(
                                        api: s.api,
                                        work: w,
                                        progress: fraction,
                                        read:
                                            seriesTitle == null &&
                                            s.isBookRead(w),
                                      ),
                                      if (seriesTitle != null)
                                        PositionedDirectional(
                                          top: 6,
                                          end: 6,
                                          child: DecoratedBox(
                                            decoration: BoxDecoration(
                                              color: context
                                                  .colors
                                                  .surfaceContainerHigh
                                                  .withValues(alpha: .9),
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 5,
                                                    vertical: 2,
                                                  ),
                                              child: Text(
                                                context.croonText("系列"),
                                                style: TextStyle(
                                                  fontSize: 10,
                                                  color:
                                                      context.colors.onSurface,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 7),
                                Tooltip(
                                  message: seriesTitle ?? bookName(w),
                                  child: Text(
                                    seriesTitle ?? bookName(w),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      height: 1.25,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  if (s.libraryError != null ||
                      (s.libraryLoading &&
                          s.libraryRows.isNotEmpty &&
                          s.libraryHasMore))
                    SliverToBoxAdapter(
                      child: Center(
                        child: s.libraryError != null
                            ? TextButton(
                                onPressed: () => loadLibrary(reset: true),
                                child: Text(s.libraryError!),
                              )
                            : Padding(
                                padding: const EdgeInsets.all(12),
                                child: Text(context.croonText("正在加载…")),
                              ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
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

  int offlineTab = 0;

  /// Offline mode: only the cached library and account switching remain.
  Widget offlineShell() => _adaptiveScaffold(
    index: offlineTab,
    onSelect: (v) {
      if (v != 0) _searchFocus.unfocus();
      setState(() => offlineTab = v);
    },
    items: [
      (Icons.library_books_outlined, context.croonText("媒体库")),
      (Icons.tune, context.croonText("设置")),
    ],
    body: Column(
      children: [
        Expanded(
          child: IndexedStack(
            index: offlineTab,
            children: [offlineLibrary(), settings(offlineOnly: true)],
          ),
        ),
        _playbackBar(),
      ],
    ),
  );

  Widget offlineLibrary() {
    if (_showPodcasts) {
      return _PodcastsPage(state: s, navigation: _mediaTypeMenu());
    }
    final cache = s.cache;
    final music = contentType == 'music';
    final search = MediaSearch(query);
    bool matches(Iterable<String> fields) => fields.any(search.matches);
    final entries = [
      for (final entry in cache.entries)
        if ((entry.work.contentType == 'music') == music &&
            matches([
              entry.work.title,
              entry.work.author,
              entry.work.narrator,
              if (music) entry.track.title,
            ]))
          entry,
    ];
    final books = <int, ({Work work, int count})>{};
    if (!music) {
      for (final entry in entries) {
        final known = books[entry.work.id];
        books[entry.work.id] = (
          work: entry.work,
          count: (known?.count ?? 0) + 1,
        );
      }
    }
    final Widget body;
    if (!cache.initialized) {
      body = const SliverFillRemaining(
        child: Center(child: CircularProgressIndicator()),
      );
    } else if (!cache.available) {
      body = SliverToBoxAdapter(
        child: Center(
          child: Text(cache.error ?? context.croonText("此平台不支持音频离线缓存。")),
        ),
      );
    } else if (entries.isEmpty) {
      body = SliverToBoxAdapter(
        child: Center(
          child: Text(
            context.croonText("暂无缓存"),
            style: TextStyle(color: context.colors.onSurfaceVariant),
          ),
        ),
      );
    } else if (music) {
      body = SliverList.builder(
        itemCount: entries.length,
        itemBuilder: (context, i) {
          final entry = entries[i];
          return ListTile(
            leading: WorkCover(
              api: s.api,
              work: entry.work,
              size: 48,
              offline: true,
            ),
            title: Text(
              entry.track.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              [
                entry.work.author.isEmpty
                    ? context.croonText("未知歌手")
                    : entry.work.author,
                entry.work.title,
              ].where((v) => v.isNotEmpty).join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () async {
              try {
                await openCached(entry);
              } catch (e) {
                if (mounted) tell(croonText("播放失败：{0}", [e]));
              }
            },
          );
        },
      );
    } else {
      final shelf = books.values.toList();
      body = _bookListMode
          ? SliverList.builder(
              itemCount: shelf.length,
              itemBuilder: (context, index) {
                final book = shelf[index];
                return _BookShelfTile(
                  state: s,
                  work: book.work,
                  cachedCount: book.count,
                  onTap: () => open(book.work),
                );
              },
            )
          : SliverPadding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: MediaQuery.sizeOf(context).width >= 840
                      ? 190
                      : 150,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                  mainAxisExtent: MediaQuery.sizeOf(context).width >= 840
                      ? 235
                      : 205,
                ),
                itemCount: shelf.length,
                itemBuilder: (context, i) {
                  final book = shelf[i];
                  return InkWell(
                    onTap: () => open(book.work),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: WorkCover(
                            api: s.api,
                            work: book.work,
                            offline: true,
                            read: s.isBookRead(book.work),
                          ),
                        ),
                        const SizedBox(height: 7),
                        Text(
                          bookName(book.work),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          book.work.narrator.isEmpty
                              ? context.croonText("{0} 集", [book.count])
                              : '${book.work.narrator} · ${context.croonText("{0} 集", [book.count])}',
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
            );
    }
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            context.croonText("离线缓存"),
                            style: const TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.cloud_off_outlined,
                          color: context.colors.onSurfaceVariant,
                        ),
                      ],
                    ),
                    typeSwitch(showPodcasts: true),
                    Row(
                      children: [
                        Expanded(child: _librarySearchField()),
                        if (!music) _bookLayoutButton(),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        body,
      ],
    );
  }

  Widget settings({bool offlineOnly = false}) {
    return _SettingsList(
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 4, bottom: 20),
          child: Text(
            context.croonText("设置"),
            style: Theme.of(
              context,
            ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
        if (DesktopWindow.instance.supported)
          settingsGroup(null, [
            entry(
              Icons.picture_in_picture_alt_outlined,
              context.croonText("桌面窗口"),
              () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const _DesktopWindowSettingsPage(),
                ),
              ),
            ),
          ]),
        settingsGroup("偏好设置", [
          entry(
            Icons.play_circle_outline_rounded,
            context.croonText("播放偏好"),
            () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => _PlaybackPreferencesPage(
                  state: s,
                  enabled: _enabled,
                  onChanged: _changeMedia,
                ),
              ),
            ),
          ),
          entry(
            Icons.tune_rounded,
            context.croonText("外观与语言"),
            () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => const _PreferencesPage()),
            ),
          ),
        ]),
        if (!offlineOnly) ...[
          settingsGroup("我的收听", [
            entry(
              Icons.history,
              context.croonText("收听历史"),
              () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) =>
                      _HistoryPage(state: s, initialType: contentType),
                ),
              ),
            ),
            entry(
              Icons.bar_chart,
              context.croonText("收听统计"),
              () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => StatsPage(state: s, initialType: contentType),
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
                MaterialPageRoute<void>(
                  builder: (_) => PlaylistsPage(state: s),
                ),
              ),
            ),
            entry(
              Icons.bookmarks_outlined,
              context.croonText("书签"),
              () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => BookmarksPage(state: s),
                ),
              ),
            ),
          ]),
          settingsGroup("媒体与离线", [
            entry(
              Icons.storage_rounded,
              context.croonText("媒体源"),
              () => Navigator.push(
                context,
                MaterialPageRoute<void>(builder: (_) => SourcesPage(state: s)),
              ),
            ),
            if (s.api.member?['admin'] == true)
              entry(
                Icons.auto_fix_high_outlined,
                context.croonText("刮削与插件"),
                () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(builder: (_) => ScrapePage(state: s)),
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
          ]),
        ],
        settingsGroup("更多设置", [
          entry(
            Icons.person_outline_rounded,
            context.croonText("切换账号"),
            widget.onSwitchAccount,
            subtitle: context.croonText("当前账号：{0}", [
              s.api.member?['handle'] ?? '',
            ]),
          ),
          ListenableBuilder(
            listenable: UpdateNotice.instance,
            builder: (context, _) => entry(
              Icons.info_outline,
              context.croonText("关于"),
              () => Navigator.push(
                context,
                MaterialPageRoute<void>(builder: (_) => _AboutPage(api: s.api)),
              ),
              badge: UpdateNotice.instance.available,
            ),
          ),
          if (croonFeedbackForm case final form?)
            entry(
              Icons.feedback_outlined,
              context.croonText("问题反馈"),
              () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => FeedbackPage(form: form),
                ),
              ),
            ),
        ]),
      ],
    );
  }

  Widget settingsGroup(String? title, List<Widget> entries) =>
      _SettingsGroup(title: title, children: entries);

  Widget entry(
    IconData icon,
    String name,
    VoidCallback action, {
    String? subtitle,
    bool badge = false,
  }) => _SettingsRow(
    icon: icon,
    title: name,
    subtitle: subtitle,
    badge: badge,
    onTap: action,
  );
}

class _PlaybackSpinner extends StatelessWidget {
  const _PlaybackSpinner();

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 20,
    child: CircularProgressIndicator(
      strokeWidth: 2,
      semanticsLabel: context.croonText("正在加载…"),
    ),
  );
}

class _AudioPlaybackBar extends StatelessWidget {
  const _AudioPlaybackBar({
    required this.state,
    this.onOpen,
    this.loadingOnly = false,
  });
  final ClientState state;
  final VoidCallback? onOpen;
  final bool loadingOnly;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) => LayoutBuilder(builder: _buildBar),
  );

  Widget _buildBar(BuildContext context, BoxConstraints constraints) {
    final work = state.openingWork ?? state.currentWork;
    final loading = state.loadingPlayback;
    if (work == null || (loadingOnly && !loading)) {
      return const SizedBox.shrink();
    }
    final trackTitle = state.opening
        ? state.openingTrackTitle
        : state.currentTrack?.title;
    final music = work.contentType == 'music';
    final canSkip = !state.opening && !loading && state.tracks.length > 1;
    final canPrevious = canSkip && state.canSkipTrack(-1);
    final canNext = canSkip && state.canSkipTrack(1);
    Future<void> skip(int delta) async {
      try {
        await state.skipTrack(delta);
      } catch (e) {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.croonText("播放失败：{0}", [e]))),
        );
      }
    }

    final wide = constraints.maxWidth >= 540;
    final tight = constraints.maxWidth < 360;
    final timeline =
        wide &&
        !loading &&
        constraints.maxWidth >=
            600 + MediaQuery.textScalerOf(context).scale(80);
    return Padding(
      padding: wide
          ? EdgeInsets.zero
          : EdgeInsets.symmetric(horizontal: tight ? 6 : 16, vertical: 5),
      child: Material(
        color: wide
            ? context.colors.surfaceContainerLow
            : context.colors.surfaceContainer,
        borderRadius: BorderRadius.circular(wide ? 0 : 12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: loadingOnly ? null : onOpen,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (wide)
                Divider(height: 1, color: context.colors.outlineVariant),
              Padding(
                padding: wide
                    ? const EdgeInsets.symmetric(horizontal: 24, vertical: 12)
                    : const EdgeInsets.all(8),
                child: Row(
                  children: [
                    WorkCover(
                      api: state.api,
                      work: work,
                      size: 44,
                      trackCoverId: music ? state.displayedCoverId : null,
                      coverHash: music ? state.displayedCoverHash : null,
                      offline: state.offline,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            music ? trackTitle ?? work.title : bookName(work),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          if (!state.opening) ...[
                            const SizedBox(height: 3),
                            Text(
                              music
                                  ? state.musicCaption
                                  : state.currentChapterLabel(context),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: context.colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (timeline) ...[
                      const SizedBox(width: 24),
                      Expanded(
                        flex: 2,
                        child: _MiniProgress(state: state, showTime: true),
                      ),
                      const SizedBox(width: 24),
                    ],
                    if (loading)
                      const SizedBox.square(
                        dimension: 48,
                        child: Center(child: _PlaybackSpinner()),
                      )
                    else ...[
                      IconButton(
                        tooltip: context.croonText(music ? "上一首" : "上一章"),
                        visualDensity: VisualDensity.compact,
                        onPressed: canPrevious ? () => skip(-1) : null,
                        icon: const Icon(Icons.skip_previous_rounded),
                        iconSize: 24,
                      ),
                      IconButton(
                        style: IconButton.styleFrom(
                          backgroundColor: context.colors.primary,
                          minimumSize: Size.square(_touchLayout ? 48 : 36),
                          padding: const EdgeInsets.all(5),
                        ),
                        tooltip: context.croonText(
                          state.player.playing || state.waitingForPlayback
                              ? "暂停"
                              : "播放",
                        ),
                        onPressed: () async {
                          try {
                            await state.togglePlayback();
                          } catch (e) {
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  context.croonText("播放失败：{0}", [e]),
                                ),
                              ),
                            );
                          }
                        },
                        icon: Icon(
                          state.player.playing || state.waitingForPlayback
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 24,
                          color: context.colors.onPrimary,
                        ),
                      ),
                      IconButton(
                        tooltip: context.croonText(music ? "下一首" : "下一章"),
                        visualDensity: VisualDensity.compact,
                        onPressed: canNext ? () => skip(1) : null,
                        icon: const Icon(Icons.skip_next_rounded),
                        iconSize: 24,
                      ),
                    ],
                    _VolumeControl(state: state),
                  ],
                ),
              ),
              if (loading)
                const SizedBox(height: 3)
              else if (!timeline)
                _MiniProgress(state: state),
            ],
          ),
        ),
      ),
    );
  }
}

/// 播放条和播放详情共用的竖向音量滑杆。
class _VolumeControl extends StatelessWidget {
  const _VolumeControl({required this.state, this.buttonBuilder});
  final ClientState state;
  final Widget Function(IconData icon, VoidCallback toggle)? buttonBuilder;

  static IconData _iconFor(double volume) => volume <= 0
      ? Icons.volume_off_rounded
      : volume < .5
      ? Icons.volume_down_rounded
      : Icons.volume_up_rounded;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    menuChildren: [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 2, 4, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: context.croonText(state.volume > 0 ? "静音" : "取消静音"),
              onPressed: () => unawaited(state.toggleMute()),
              icon: Icon(_iconFor(state.volume)),
            ),
            // 竖向滑杆，窄屏弹出时也不占横向空间。
            RotatedBox(
              quarterTurns: 3,
              child: SizedBox(
                width: 132,
                child: Slider(
                  value: state.volume,
                  onChanged: state.applyVolume,
                  onChangeEnd: (value) => unawaited(state.setVolume(value)),
                ),
              ),
            ),
          ],
        ),
      ),
    ],
    builder: (context, controller, _) {
      final icon = _iconFor(state.volume);
      void toggle() =>
          controller.isOpen ? controller.close() : controller.open();
      return buttonBuilder?.call(icon, toggle) ??
          IconButton(
            tooltip: context.croonText("音量"),
            visualDensity: VisualDensity.compact,
            onPressed: toggle,
            icon: Icon(icon, size: 22),
          );
    },
  );
}

/// Thin playback progress along the bottom edge of the mini player.
class _MiniProgress extends StatelessWidget {
  const _MiniProgress({required this.state, this.showTime = false});
  final bool showTime;
  final ClientState state;

  @override
  Widget build(BuildContext context) => StreamBuilder<Duration>(
    stream: state.player.positionStream,
    initialData: state.player.position,
    builder: (context, snapshot) {
      final total =
          (state.player.duration ??
                  Duration(milliseconds: state.currentTrack?.durationMs ?? 0))
              .inMilliseconds;
      final value = total > 0
          ? ((snapshot.data?.inMilliseconds ?? 0) / total).clamp(0.0, 1.0)
          : 0.0;
      final bar = LinearProgressIndicator(
        value: value,
        minHeight: 3,
        backgroundColor: context.colors.primary.withValues(alpha: .15),
      );
      if (!showTime) return bar;
      final style = TextStyle(
        fontSize: 12,
        color: context.colors.onSurfaceVariant,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
      return Row(
        children: [
          Text(formatDuration(snapshot.data ?? Duration.zero), style: style),
          const SizedBox(width: 12),
          Expanded(child: bar),
          const SizedBox(width: 12),
          Text(formatDuration(Duration(milliseconds: total)), style: style),
        ],
      );
    },
  );
}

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
    this.coverHash,
    this.offline = false,
    this.progress,
    this.edgeToEdge = false,
    this.scrapedCoverUrl = '',
    this.read = false,
  });
  final CroonApi api;
  final Work work;
  final double? size;
  final int? trackCoverId;

  /// 单曲封面的内容指纹；为空时退回作品封面自己的指纹。
  final String? coverHash;
  final bool offline;
  final double? progress;
  final bool edgeToEdge;
  final String scrapedCoverUrl;
  final bool read;
  @override
  Widget build(BuildContext context) {
    final fraction = progress;
    final image = trackCoverId == null
        ? _workArtwork(context)
        : _image(
            context,
            '/tracks/$trackCoverId/cover',
            coverHash ?? '',
            () => _workArtwork(context),
            showFallbackWhileLoading: true,
          );
    final artwork = read
        ? Stack(
            fit: StackFit.expand,
            children: [
              image,
              const PositionedDirectional(top: 5, end: 5, child: _ReadCheck()),
            ],
          )
        : image;
    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: context.colors.primaryContainer,
        borderRadius: edgeToEdge
            ? BorderRadius.zero
            : BorderRadius.circular(10),
      ),
      child: fraction == null
          ? artwork
          : Stack(
              fit: StackFit.expand,
              children: [
                artwork,
                PositionedDirectional(
                  start: 0,
                  end: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Color(0xbf000000)],
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Padding(
                            padding: EdgeInsetsDirectional.fromSTEB(
                              size != null && size! <= 52 ? 4 : 8,
                              10,
                              4,
                              4,
                            ),
                            child: Text(
                              fraction > 0 && fraction < .01
                                  ? '<1%'
                                  : '${(fraction * 100).floor()}%',
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: size != null && size! <= 52 ? 10 : 12,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          ExcludeSemantics(
                            child: LinearProgressIndicator(
                              value: fraction,
                              minHeight: 4,
                              borderRadius: BorderRadius.zero,
                              trackGap: 0,
                              stopIndicatorRadius: 0,
                              backgroundColor: Colors.white24,
                              color: context.colors.primaryFixedDim,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _image(
    BuildContext context,
    String path,
    String hash,
    Widget Function() fallback, {
    bool showFallbackWhileLoading = false,
  }) => coverImage(
    url: api.uri(path, hash.isEmpty ? null : {'v': hash}).toString(),
    headers: api.authorization,
    scope: api.cacheIdentity,
    cacheOnly: offline,
    showFallbackWhileLoading: showFallbackWhileLoading,
    fit: BoxFit.cover,
    fallback: fallback,
    workId: work.id,
    cacheWidth: size == null || kIsWeb
        ? null
        : (size! * MediaQuery.devicePixelRatioOf(context)).ceil(),
  );

  Widget _workArtwork(BuildContext context) => work.cover
      ? _image(
          context,
          '/works/${work.id}/cover',
          work.coverHash,
          () => scrapeCoverPreview(scrapedCoverUrl, fallback: _placeholder),
          showFallbackWhileLoading: scrapedCoverUrl.isNotEmpty,
        )
      : _placeholder();

  Widget _placeholder() => Builder(
    builder: (context) => Center(
      child: Icon(
        work.contentType == 'music'
            ? Icons.music_note
            : Icons.menu_book_outlined,
        size: edgeToEdge
            ? 74
            : size == null
            ? 40
            : size! * .48,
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
  final _tracks = <Track>[];
  final _loadedTrackIds = <int>{};
  int _trackOffset = 0;
  final _selection = _SongSelection();
  Set<int> get _readMarks => widget.state.readMarksFor(_work.id);
  late Work _work = widget.work;
  String _scrapedCoverUrl = '';
  bool _tracksLoading = false, _hasMoreTracks = true, _remoteTracks = false;
  bool _starting = false, _editingMetadata = false;
  Object? _trackError;
  List<Map<String, dynamic>> _ebooks = [];
  final _scroll = ScrollController();
  final _detailHeader = GlobalKey();
  int? _progressTrackId, _progressOrdinal;
  bool _jumpToProgress = false;
  bool _descending = false;

  final _chapterSearch = TextEditingController();
  Timer? _chapterSearchDebounce;
  String _chapterQuery = '';
  Track? _chapterResult;
  int _chapterSearchRequest = 0;
  int? _chapterNumber;
  bool _chapterSearching = false;
  Object? _chapterSearchError;

  @override
  void dispose() {
    _chapterSearchDebounce?.cancel();
    _chapterSearch.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadEbooks() async {
    final state = widget.state;
    if (state.offline || widget.work.contentType != 'audiobook') return;
    try {
      final books = await state.api.list(
        '/works/${widget.work.id}/ebooks',
        'ebooks',
      );
      if (mounted) setState(() => _ebooks = books);
    } catch (_) {
      // Existing servers may not expose companion ebooks.
    }
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadMoreTracks());
    unawaited(_loadEbooks());
    unawaited(_loadReadMarks());
    if (_work.contentType == 'audiobook') unawaited(_loadChapterProgress());
  }

  int _progressRequest = 0;
  Future<void> _loadChapterProgress() async {
    final request = ++_progressRequest;
    final state = widget.state;
    Position? saved;
    if (!state.offline) {
      try {
        saved = Position.fromJson(
          await state.api.get('/works/${_work.id}/position'),
        );
      } catch (_) {
        // The cached position and the shelf entry remain available offline.
      }
    }
    await state.cache.ready;
    if (!mounted || request != _progressRequest) return;
    final pending = state.cache.pendingPositions[_work.id];
    final trackId =
        state.currentWork?.id == _work.id &&
            (state.player.playing ||
                state.position.revision >= (saved?.revision ?? 0))
        ? state.currentTrack?.id
        : null;
    final ordinal = saved == null ? _work.shelfProgress?.ordinal ?? 0 : 0;
    setState(() {
      _progressTrackId =
          trackId ??
          (pending != null && pending.revision >= (saved?.revision ?? 0)
              ? pending.trackId
              : saved != null
              ? saved.trackId
              : state.cache.localPosition(_work.id)?.trackId);
      _progressOrdinal = ordinal > 0 ? ordinal : null;
      _jumpToProgress = _progressTrackId != null || _progressOrdinal != null;
    });
    _revealProgress();
  }

  // 只转换显示行号，播放队列、搜索和批量操作始终使用原始顺序。
  int _chapterIndex(int index) =>
      _descending && _chapterQuery.isEmpty ? _tracks.length - 1 - index : index;

  void _toggleChapterOrder() {
    setState(() {
      _descending = !_descending;
      _jumpToProgress = false;
    });
    final header = _detailHeader.currentContext?.findRenderObject();
    if (_scroll.hasClients &&
        header is RenderSliver &&
        header.geometry != null &&
        _scroll.offset > header.geometry!.scrollExtent) {
      _scroll.jumpTo(header.geometry!.scrollExtent);
    }
  }

  double _chapterRowExtent() =>
      max(48.0, MediaQuery.textScalerOf(context).scale(18) + 24);

  void _revealProgress() {
    if (!_jumpToProgress || _chapterQuery.isNotEmpty) return;
    final index = _tracks.indexWhere(
      (track) => _progressTrackId != null
          ? track.id == _progressTrackId
          : track.ordinal == _progressOrdinal,
    );
    if (index < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_jumpToProgress ||
          !_scroll.hasClients ||
          _chapterQuery.isNotEmpty) {
        return;
      }
      final header = _detailHeader.currentContext?.findRenderObject();
      if (header is! RenderSliver || header.geometry == null) return;
      _jumpToProgress = false;
      final target =
          header.geometry!.scrollExtent +
          _chapterIndex(index) * _chapterRowExtent();
      _scroll.jumpTo(min(target, _scroll.position.maxScrollExtent));
    });
  }

  Future<void> _loadReadMarks() async {
    final s = widget.state;
    if (s.offline || _work.contentType != 'audiobook') return;
    try {
      await s.loadReadMarks(_work);
      if (!mounted || _selection.busy) return;
      setState(() {});
    } catch (_) {
      // Older servers may not expose read marks.
    }
  }

  void _showWorkMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _editMetadata() async {
    final work = _work;
    final fields = {
      'title': work.title,
      'author': work.author,
      'narrator': work.narrator,
      'summary': work.summary,
    };
    var locked = work.lockedFields != 0;
    final form = GlobalKey<FormState>();
    final submitted = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(dialogContext.croonText("编辑资料")),
          content: Form(
            key: form,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 56,
                          height: 76,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: work.cover
                                ? coverImage(
                                    url: widget.state.api
                                        .uri(
                                          '/works/${work.id}/cover',
                                          work.coverHash.isEmpty
                                              ? null
                                              : {'v': work.coverHash},
                                        )
                                        .toString(),
                                    headers: widget.state.api.authorization,
                                    scope: widget.state.api.cacheIdentity,
                                    cacheOnly: false,
                                    fit: BoxFit.cover,
                                    workId: work.id,
                                    fallback: () => const Icon(
                                      Icons.menu_book_outlined,
                                    ),
                                  )
                                : const Icon(Icons.menu_book_outlined),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final file = await openFile(
                                acceptedTypeGroups: const [
                                  XTypeGroup(
                                    label: '图片',
                                    extensions: [
                                      'jpg',
                                      'jpeg',
                                      'png',
                                      'webp',
                                      'gif',
                                    ],
                                  ),
                                ],
                              );
                              if (file == null || !mounted) return;
                              try {
                                final bytes = await file.readAsBytes();
                                final saved = await widget.state.api
                                    .uploadCover(work.id, file.name, bytes);
                                if (!mounted || !dialogContext.mounted) return;
                                Navigator.pop(dialogContext);
                                setState(
                                  () => _work = Work.fromJson(saved),
                                );
                                _showWorkMessage(
                                  context.croonText("封面已更新"),
                                );
                                unawaited(widget.state.refresh());
                              } catch (e) {
                                if (mounted) {
                                  _showWorkMessage(
                                    context.croonText("上传封面失败：{0}", [e]),
                                  );
                                }
                              }
                            },
                            icon: const Icon(Icons.image_outlined),
                            label: Text(dialogContext.croonText("更换封面")),
                          ),
                        ),
                      ],
                    ),
                  ),
                  for (final (key, label) in [
                    ('title', '标题'),
                    ('author', '作者'),
                    ('narrator', '演播'),
                    ('summary', '简介'),
                  ])
                    TextFormField(
                      initialValue: fields[key],
                      decoration: InputDecoration(
                        labelText: dialogContext.croonText(label),
                      ),
                      maxLines: key == 'summary' ? 4 : 1,
                      validator: key != 'title'
                          ? null
                          : (value) => value == null || value.trim().isEmpty
                                ? dialogContext.croonText("请输入标题")
                                : null,
                      onSaved: (value) => fields[key] = value!.trim(),
                    ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: locked,
                    onChanged: (value) =>
                        setDialogState(() => locked = value ?? false),
                    title: Text(
                      dialogContext.croonText("锁定书籍信息（一键刮削时不覆盖）"),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(dialogContext.croonText("取消")),
            ),
            FilledButton(
              onPressed: () {
                if (!form.currentState!.validate()) return;
                form.currentState!.save();
                Navigator.pop(dialogContext, true);
              },
              child: Text(dialogContext.croonText("保存")),
            ),
          ],
        ),
      ),
    );
    if (!mounted || submitted != true) return;
    setState(() => _editingMetadata = true);
    try {
      final saved = await widget.state.api.request(
        'PATCH',
        '/works/${work.id}',
        body: {...fields, 'locked_fields': locked ? 31 : 0},
      );
      if (!mounted) return;
      setState(() => _work = Work.fromJson(saved as Map<String, dynamic>));
      _showWorkMessage(context.croonText("资料已保存"));
      unawaited(widget.state.refresh());
    } catch (e) {
      if (mounted) _showWorkMessage(context.croonText("保存失败：{0}", [e]));
    } finally {
      if (mounted) setState(() => _editingMetadata = false);
    }
  }

  /// 刮削入口：有声书直接开候选面板，音乐按目录走批量页。
  Future<void> _openScrape() async {
    final state = widget.state;
    try {
      final plugins = await ScrapeTools(state.api).plugins();
      final available = plugins.where(
        (p) => p.enabled && p.contentType == _work.contentType,
      );
      if (available.isEmpty) {
        if (mounted) _showWorkMessage(context.croonText("没有适用于此类型的已启用插件"));
        return;
      }
    } catch (e) {
      if (mounted) _showWorkMessage(context.croonText("操作失败：{0}", [e]));
      return;
    }
    if (!mounted) return;
    if (_work.contentType == 'music') {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => ScrapePage(
            state: state,
            contentType: 'music',
            workId: _work.id,
            workTitle: _work.title,
          ),
        ),
      );
      if (mounted) unawaited(state.refresh());
      return;
    }
    final applied = await showWorkScrapeSheet(
      context,
      state.api,
      workId: _work.id,
      title: _work.displayTitle,
    );
    if (applied == null || !mounted) return;
    setState(() {
      _work = applied.work;
      _scrapedCoverUrl = applied.coverUrl;
    });
    state.applyScrapedWork(applied.work);
    _showWorkMessage(context.croonText("已应用刮削结果"));
  }

  Future<void> _markThrough() async {
    final count = await showDialog<int>(
      context: context,
      builder: (dialog) {
        final form = GlobalKey<FormState>();
        var count = 0;
        return AlertDialog(
          title: Text(dialog.croonText("按集数标记已读")),
          content: Form(
            key: form,
            child: TextFormField(
              autofocus: true,
              initialValue: _chapterNumber?.toString(),
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: dialog.croonText("集数（包含该集）"),
              ),
              validator: (value) {
                count = int.tryParse(value?.trim() ?? '') ?? 0;
                return count > 0 ? null : dialog.croonText("请输入大于 0 的集数");
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(dialog.croonText("取消")),
            ),
            FilledButton(
              onPressed: () {
                if (form.currentState!.validate()) Navigator.pop(dialog, count);
              },
              child: Text(dialog.croonText("标记已读")),
            ),
          ],
        );
      },
    );
    if (!mounted || count == null) return;
    await _runChapterAction(() async {
      final tracks = _remoteTracks && !_hasMoreTracks
          ? _tracks
          : await widget.state.loadTracks(_work);
      final through = [
        for (final (index, track) in tracks.indexed)
          if (trackNumber(track, index) <= count) track.id,
      ];
      await _markRead(through);
    });
  }

  void _searchChapter(String value, {bool immediately = false}) {
    _chapterSearchDebounce?.cancel();
    final query = value.trim();
    final digits = String.fromCharCodes(
      query.runes.map(
        (rune) =>
            rune >= 0xff10 && rune <= 0xff19 ? rune - 0xff10 + 0x30 : rune,
      ),
    );
    final match = RegExp(
      r'^(?:第\s*)?([0-9]+)\s*(?:集|章|话|話)?$',
    ).firstMatch(digits);
    final number = int.tryParse(match?.group(1) ?? '');
    final request = ++_chapterSearchRequest;
    setState(() {
      if (_chapterQuery != query) _selection.ids.clear();
      _chapterQuery = query;
      _chapterNumber = number != null && number > 0 ? number : null;
      _chapterResult = null;
      _chapterSearchError = null;
      _chapterSearching = _chapterNumber != null;
    });
    if (number == null || number <= 0) return;
    if (immediately) {
      unawaited(_findChapter(number, request));
    } else {
      _chapterSearchDebounce = Timer(
        const Duration(milliseconds: 240),
        () => unawaited(_findChapter(number, request)),
      );
    }
  }

  Future<void> _findChapter(int number, int request) async {
    try {
      final chapter = _tracks.indexed
          .where((entry) => trackNumber(entry.$2, entry.$1) == number)
          .firstOrNull;
      final result =
          chapter?.$2 ?? await widget.state.findChapter(_work, number);
      if (mounted && request == _chapterSearchRequest) {
        setState(() {
          _chapterResult = result;
          _chapterSearching = false;
        });
      }
    } catch (error) {
      if (mounted && request == _chapterSearchRequest) {
        setState(() {
          _chapterSearchError = error;
          _chapterSearching = false;
        });
      }
    }
  }

  Future<void> _runChapterAction(Future<void> Function() action) async {
    if (_selection.busy) return;
    setState(() => _selection.busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) _showWorkMessage(context.croonText("操作失败：{0}", [e]));
    } finally {
      if (mounted) setState(() => _selection.busy = false);
    }
  }

  Future<void> _markWholeBook(bool read) async {
    await widget.state.markWholeBook(_work.id, read);
    if (!mounted) return;
    setState(() {
      _selection.ids.clear();
      if (!read) {
        ++_progressRequest;
        _progressTrackId = _progressOrdinal = null;
        _jumpToProgress = false;
      }
    });
    _showWorkMessage(context.croonText(read ? "全部已读" : "全部未读"));
  }

  Future<void> _markRead(Iterable<int> ids, {bool read = true}) async {
    final pending = ids.where((id) => _readMarks.contains(id) != read).toList();
    var count = 0;
    for (var offset = 0; offset < pending.length; offset += 6) {
      final applied = await Future.wait(
        pending.skip(offset).take(6).map((id) async {
          try {
            await widget.state.setChapterRead(_work.id, id, read);
            return id;
          } catch (_) {
            return null;
          }
        }),
      );
      final successes = applied.whereType<int>();
      if (mounted) setState(() {});
      count += successes.length;
    }
    if (!mounted) return;
    final failed = pending.length - count;
    _showWorkMessage(
      failed == 0
          ? context.croonText(read ? "已标记 {0} 章为已读" : "已标记 {0} 章为未读", [count])
          : context.croonText("已标记 {0} 章，{1} 章失败", [count, failed]),
    );
  }

  Widget _chapterToolbar(List<Track> visibleTracks, int total) {
    final offline = widget.state.offline;
    final selecting = _selection.active && !offline;
    final enabled = !_selection.busy;
    final edit = context.croonText(selecting ? "完成" : "编辑");

    void toggleSelection() => setState(() {
      if (selecting) {
        _selection.clear();
      } else {
        _selection.active = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients || !_selection.active) return;
          final header = _detailHeader.currentContext?.findRenderObject();
          if (header is! RenderSliver || header.geometry == null) return;
          final target = min(
            header.geometry!.scrollExtent,
            _scroll.position.maxScrollExtent,
          );
          if (_scroll.offset < target) _scroll.jumpTo(target);
        });
      }
    });
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 600;
        final height = max(
          _touchLayout ? 44.0 : 36.0,
          MediaQuery.textScalerOf(context).scale(15) + 18,
        );
        final heading = Row(
          children: [
            Text(
              context.croonText("章节"),
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 18),
            ),
            const SizedBox(width: 10),
            Flexible(
              fit: compact ? FlexFit.tight : FlexFit.loose,
              child: Text(
                context.croonText("共 {0} 集", [total]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ),
            TextButton.icon(
              onPressed:
                  enabled &&
                      !_tracksLoading &&
                      _chapterQuery.isEmpty &&
                      visibleTracks.length > 1
                  ? _toggleChapterOrder
                  : null,
              icon: Icon(
                _descending ? Icons.south_rounded : Icons.north_rounded,
                size: 16,
              ),
              label: Text(context.croonText(_descending ? "倒序" : "正序")),
              style: TextButton.styleFrom(
                foregroundColor: context.colors.onSurfaceVariant,
                padding: const EdgeInsets.symmetric(horizontal: 6),
              ),
            ),
          ],
        );
        final radius = BorderRadius.circular(9);
        final colors = context.colors;
        final toggle = enabled ? toggleSelection : null;
        return Padding(
          padding: EdgeInsets.only(top: compact ? 0 : 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (compact) heading,
              Row(
                children: [
                  if (!compact) ...[
                    Expanded(child: heading),
                    const SizedBox(width: 16),
                  ],
                  if (!offline) ...[
                    Tooltip(
                      message: edit,
                      child: TextButton.icon(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          minimumSize: Size(0, height),
                          visualDensity: VisualDensity.standard,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          shape: RoundedRectangleBorder(borderRadius: radius),
                          foregroundColor: selecting
                              ? colors.primary
                              : colors.onSurfaceVariant,
                          backgroundColor: selecting
                              ? colors.primary.withValues(alpha: .12)
                              : colors.surfaceContainer,
                        ),
                        icon: Icon(
                          selecting ? Icons.check_rounded : Icons.edit_outlined,
                          size: 16,
                        ),
                        label: Text(edit, style: const TextStyle(fontSize: 13)),
                        onPressed: toggle,
                      ),
                    ),
                    const SizedBox(width: 9),
                  ],
                  Flexible(
                    fit: compact ? FlexFit.tight : FlexFit.loose,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: compact ? double.infinity : 280,
                        minHeight: height,
                        maxHeight: height,
                      ),
                      child: TextField(
                        textAlignVertical: TextAlignVertical.center,
                        style: TextStyle(fontSize: _touchLayout ? 15 : 13),
                        controller: _chapterSearch,
                        enabled: enabled,
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: context.croonText("搜索集数"),
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            size: 20,
                          ),
                          suffixIcon: _chapterQuery.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: context.croonText("清除搜索"),
                                  onPressed: enabled
                                      ? () {
                                          _chapterSearch.clear();
                                          _searchChapter('');
                                        }
                                      : null,
                                  icon: const Icon(Icons.close, size: 18),
                                ),
                          filled: true,
                          fillColor: colors.surfaceContainer,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 0,
                            horizontal: 12,
                          ),
                          prefixIconConstraints: BoxConstraints(
                            minWidth: 40,
                            minHeight: height,
                          ),
                          suffixIconConstraints: _touchLayout
                              ? null
                              : const BoxConstraints(maxHeight: 34),
                          border: OutlineInputBorder(
                            borderRadius: radius,
                            borderSide: BorderSide.none,
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: radius,
                            borderSide: BorderSide(
                              color: colors.primary.withValues(alpha: .65),
                            ),
                          ),
                        ),
                        onChanged: _searchChapter,
                        onSubmitted: (value) =>
                            _searchChapter(value, immediately: true),
                      ),
                    ),
                  ),
                ],
              ),
              if (selecting) ...[
                const SizedBox(height: 8),
                _chapterSelectionActions(visibleTracks),
              ],
              const SizedBox(height: 10),
              Divider(height: 1, color: colors.outlineVariant),
            ],
          ),
        );
      },
    );
  }

  Widget _chapterSelectionActions(List<Track> visibleTracks) {
    final cache = widget.state.cache;
    final enabled = !_selection.busy;
    final selected = visibleTracks
        .where((track) => _selection.ids.contains(track.id))
        .toList(growable: false);
    final allSelected = selected.length == visibleTracks.length;
    void selectAll() => setState(() {
      if (allSelected) {
        _selection.ids.clear();
      } else {
        _selection.ids.addAll(visibleTracks.map((track) => track.id));
      }
    });
    final mark = !enabled || selected.isEmpty
        ? null
        : () => _runChapterAction(
            () => _markRead(selected.map((track) => track.id)),
          );
    final download = !enabled || selected.isEmpty
        ? null
        : () => _runChapterAction(() async {
            for (final track in selected.reversed) {
              await cache.enqueue(_work, track);
            }
          });
    final select = !enabled || visibleTracks.isEmpty ? null : selectAll;
    final selectLabel = context.croonText(
      allSelected && selected.isNotEmpty ? "取消全选" : "全选",
    );
    final bulk = <String, VoidCallback?>{
      if (selected.isNotEmpty)
        context.croonText("标记未读"): !enabled
          ? null
          : () => _runChapterAction(
              () => _markRead(selected.map((track) => track.id), read: false),
            ),
      context.croonText("按集数标记已读"): enabled ? _markThrough : null,
      for (final read in [true, false])
        context.croonText(read ? "全部已读" : "全部未读"): enabled
            ? () => _runChapterAction(() => _markWholeBook(read))
            : null,
    };
    return _ChapterActions(
      selectLabel: selectLabel,
      select: select,
      count: selected.length,
      mark: mark,
      download: cache.available ? download : null,
      bulk: bulk,
    );
  }

  Future<void> _loadMoreTracks() async {
    if (_tracksLoading || !_hasMoreTracks) return;
    setState(() {
      _tracksLoading = true;
      _trackError = null;
    });
    try {
      do {
        final page = await widget.state.loadTrackPage(_work, _trackOffset);
        if (!mounted) return;
        final added = page.items
            .where((track) => _loadedTrackIds.add(track.id))
            .toList();
        _trackOffset += page.items.length;
        setState(() {
          _tracks.addAll(added);
          _hasMoreTracks = added.isNotEmpty && _trackOffset < page.total;
          _remoteTracks = page.remote;
          _tracksLoading = _work.contentType == 'audiobook' && _hasMoreTracks;
        });
        _revealProgress();
      } while (_tracksLoading);
    } catch (e) {
      if (mounted) {
        setState(() {
          _trackError = e;
          _tracksLoading = false;
        });
      }
    }
  }

  Future<void> play([int? id]) async {
    if (_starting) return;
    setState(() => _starting = true);
    final navigator = Navigator.of(context);
    final route = MaterialPageRoute<void>(
      builder: (_) => PlayerPage(state: widget.state),
    );
    final shown = navigator.push(route);
    try {
      await widget.state.openWork(
        _work,
        requestedTrack: id,
        knownTracks: !_hasMoreTracks && _remoteTracks ? List.of(_tracks) : null,
      );
      if (!mounted) return;
      if (widget.state.tracks.isEmpty) {
        if (route.isActive) navigator.removeRoute(route);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.croonText("该作品没有音轨"))));
        return;
      }
      await shown;
      if (mounted && _work.contentType == 'audiobook') {
        unawaited(_loadChapterProgress());
      }
      await widget.state.saveProgress();
      await widget.state.refresh();
    } catch (e) {
      if (route.isActive) navigator.removeRoute(route);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.croonText("播放失败：{0}", [e]))),
        );
      }
    } finally {
      if (mounted) setState(() => _starting = false);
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

  Future<void> openPlayer() async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => PlayerPage(state: widget.state)),
    );
    if (!mounted) return;
    if (_work.contentType == 'audiobook') unawaited(_loadChapterProgress());
    await widget.state.saveProgress();
    await widget.state.refresh();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.state,
    builder: (context, _) {
      final s = widget.state, w = _work;
      final book = w.contentType == 'audiobook';
      final selecting = !s.offline && _selection.active;
      final searching = book && _chapterQuery.isNotEmpty;
      final trackCount = !_remoteTracks && !_tracksLoading && _tracks.isNotEmpty
          ? _tracks.length
          : w.trackCount;
      final visibleTracks = searching
          ? [?_chapterResult]
          : _tracks;
      final favorite = s.favorites.any((x) => x.id == w.id);
      return Scaffold(
        bottomNavigationBar: SafeArea(
          top: false,
          child: _AudioPlaybackBar(
            state: s,
            onOpen: _starting ? null : () => unawaited(openPlayer()),
          ),
        ),
        appBar: AppBar(
          titleSpacing: _touchLayout ? null : 4,
          title: ScrollTopTitle(bookName(w), controller: _scroll),
          actions: [
            if (!book && !s.offline && s.api.member?['admin'] == true)
              IconButton(
                tooltip: context.croonText("刮削"),
                onPressed: _openScrape,
                icon: const Icon(Icons.auto_fix_high_outlined),
              ),
            if (!s.offline)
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
            if (book && !s.offline && s.api.member?['admin'] == true)
              PopupMenuButton<String>(
                tooltip: context.croonText("更多"),
                icon: const Icon(Icons.more_horiz_rounded),
                onSelected: (action) {
                  if (action == 'edit') {
                    _editMetadata();
                  } else {
                    _openScrape();
                  }
                },
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'edit',
                    enabled: !_editingMetadata,
                    child: Text(context.croonText("编辑资料")),
                  ),
                  PopupMenuItem(
                    value: 'scrape',
                    child: Text(context.croonText("刮削")),
                  ),
                ],
              ),
          ],
        ),
        body: LayoutBuilder(
          builder: (context, box) {
            final inset = book ? max(24.0, (box.maxWidth - 960) / 2) : 24.0;
            final horizontal = book && box.maxWidth - inset * 2 >= 520;
            final cover = WorkCover(
              api: s.api,
              work: w,
              size: horizontal ? 128 : 180,
              scrapedCoverUrl: _scrapedCoverUrl,
              read: book && s.isBookRead(w),
            );
            final header = <Widget>[
              SliverPadding(
                key: _detailHeader,
                padding: EdgeInsets.fromLTRB(
                  inset,
                  horizontal ? 20 : 24,
                  inset,
                  book ? 0 : 8,
                ),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (horizontal)
                        _BookHeader(
                          cover: cover,
                          work: w,
                          actions: _workActions(
                            book,
                            box.maxWidth - inset * 2 - 152,
                            horizontal: true,
                          ),
                        )
                      else ...[
                        Center(child: cover),
                        const SizedBox(height: 18),
                        Text(
                          w.displayTitle,
                          textAlign: book ? TextAlign.center : TextAlign.start,
                          style: const TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (book) ...[
                          const SizedBox(height: 10),
                          BookCredits(
                            author: w.author,
                            narrator: w.narrator,
                            compact: false,
                          ),
                        ] else
                          Text(
                            [
                              w.author,
                              w.narrator,
                            ].where((x) => x.isNotEmpty).join(' · '),
                            style: TextStyle(
                              color: context.colors.onSurfaceVariant,
                            ),
                          ),
                        const SizedBox(height: 14),
                        _workActions(book, max(0.0, box.maxWidth - 48)),
                      ],
                      if (!s.offline)
                        for (final book in _ebooks.where(
                          (item) => item['format'] == 'epub',
                        ))
                          OutlinedButton.icon(
                            onPressed: () => Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => _EpubPage(
                                  api: s.api,
                                  workId: w.id,
                                  book: book,
                                ),
                              ),
                            ),
                            icon: const Icon(Icons.menu_book_outlined),
                            label: Text(
                              context.croonText("阅读 {0}", [book['name'] ?? '']),
                            ),
                          ),
                      const SizedBox(height: 24),
                      if (w.summary.trim().isNotEmpty) ...[
                        if (book)
                          _BookSummary(
                            key: ValueKey(w.summary),
                            text: w.summary.trim(),
                          )
                        else
                          Text(w.summary),
                        SizedBox(height: book ? 12 : 24),
                      ],
                      if (!book)
                        Text(
                          '${context.croonText("歌曲")} · $trackCount',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      if (w.contentType == 'music' &&
                          _tracks.isNotEmpty &&
                          !s.offline)
                        _selection.actions(
                          context,
                          s,
                          _tracks.map((track) => track.id),
                          setState,
                          onPlayAll: () => play(_tracks.first.id),
                        ),
                    ],
                  ),
                ),
              ),
            ];
            Widget trackRow(BuildContext context, int i) {
              final index = book ? _chapterIndex(i) : i;
              final track = visibleTracks[index];
              final atProgress =
                  book &&
                  (track.id == _progressTrackId ||
                      (_progressTrackId == null &&
                          track.ordinal == _progressOrdinal));
              if (book) {
                final current =
                    s.currentWork?.id == w.id && s.currentTrack != null
                    ? !s.playbackEnded && s.currentTrack!.id == track.id
                    : atProgress;
                return _ChapterRow(
                  title: chapterLabel(
                    context,
                    searching ? _chapterNumber : trackNumber(track, index),
                  ),
                  current: current,
                  playing:
                      current &&
                      s.currentTrack?.id == track.id &&
                      s.player.playing,
                  read: _readMarks.contains(track.id),
                  selected: selecting && _selection.ids.contains(track.id),
                  checkbox: selecting
                      ? _selection.checkbox(
                          context,
                          track.id,
                          track.title,
                          setState,
                        )
                      : null,
                  durationMs: track.durationMs,
                  cache: selecting
                      ? null
                      : TrackCacheButton(state: s, work: w, track: track),
                  onTap: selecting
                      ? (_selection.busy
                            ? null
                            : () => setState(() => _selection.toggle(track.id)))
                      : _starting
                      ? null
                      : () => play(track.id),
                );
              }
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: selecting
                    ? _selection.checkbox(
                        context,
                        track.id,
                        track.title,
                        setState,
                      )
                    : null,
                selected: selecting && _selection.ids.contains(track.id),
                selectedColor: context.colors.primary,
                title: Text(
                  w.contentType == 'music'
                      ? track.title
                      : chapterLabel(context, trackNumber(track, i)),
                ),
                trailing: selecting
                    ? null
                    : TrackCacheButton(state: s, work: w, track: track),
                onTap: selecting
                    ? () => setState(() => _selection.toggle(track.id))
                    : _starting
                    ? null
                    : () => play(track.id),
              );
            }

            final list = <Widget>[
              SliverPadding(
                padding: EdgeInsets.symmetric(
                  horizontal: book ? inset - 10 : inset,
                ),
                sliver: book
                    ? SliverFixedExtentList.builder(
                        itemExtent: _chapterRowExtent(),
                        itemCount: visibleTracks.length,
                        itemBuilder: trackRow,
                      )
                    : SliverList.builder(
                        itemCount: visibleTracks.length,
                        itemBuilder: trackRow,
                      ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                  child: Center(
                    child: searching
                        ? _chapterSearchStatus()
                        : _tracksLoading
                        ? const CircularProgressIndicator()
                        : _trackError != null
                        ? Column(
                            children: [
                              Text(
                                context.croonText("加载章节失败：{0}", [_trackError]),
                              ),
                              TextButton(
                                onPressed: _loadMoreTracks,
                                child: Text(context.croonText("重试")),
                              ),
                            ],
                          )
                        : _hasMoreTracks && !book
                        ? TextButton(
                            onPressed: _loadMoreTracks,
                            child: Text(context.croonText("加载更多")),
                          )
                        : _tracks.isEmpty
                        ? Text(context.croonText("暂无章节"))
                        : const SizedBox.shrink(),
                  ),
                ),
              ),
            ];
            return CustomScrollView(
              controller: _scroll,
              slivers: [
                ...header,
                if (book)
                  PinnedHeaderSliver(
                    child: ColoredBox(
                      color: Theme.of(context).scaffoldBackgroundColor,
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: inset),
                        child: _chapterToolbar(visibleTracks, trackCount),
                      ),
                    ),
                  ),
                ...list,
              ],
            );
          },
        ),
      );
    },
  );

  Widget _workActions(bool book, double width, {bool horizontal = false}) {
    final playButton = FilledButton.icon(
      onPressed: _starting ? null : () => play(),
      icon: const Icon(Icons.play_arrow),
      label: Text(
        context.croonText(book ? "继续收听" : "继续播放"),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
    if (!book || widget.state.offline) return playButton;

    final addLabel = context.croonText("加入书单");
    return Row(
      children: [
        if (horizontal)
          Flexible(child: playButton)
        else
          Expanded(child: playButton),
        const SizedBox(width: 8),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width * .45),
          child: Tooltip(
            message: addLabel,
            child: OutlinedButton.icon(
              onPressed: addToPlaylist,
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              icon: const Icon(Icons.playlist_add, size: 18),
              label: Text(addLabel, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
        ),
      ],
    );
  }

  Widget _chapterSearchStatus() {
    if (_chapterSearching) return const CircularProgressIndicator();
    if (_chapterNumber == null) {
      return Text(context.croonText("请输入大于 0 的集数"));
    }
    if (_chapterSearchError != null) {
      return Column(
        children: [
          Text(context.croonText("加载章节失败：{0}", [_chapterSearchError])),
          TextButton(
            onPressed: () => _searchChapter(_chapterQuery, immediately: true),
            child: Text(context.croonText("重试")),
          ),
        ],
      );
    }
    if (_chapterResult != null) return const SizedBox.shrink();
    return Text(context.croonText("没有匹配结果"));
  }
}

class _BookSummary extends StatefulWidget {
  const _BookSummary({super.key, required this.text});

  final String text;

  @override
  State<_BookSummary> createState() => _BookSummaryState();
}

class _BookSummaryState extends State<_BookSummary> {
  static const _previewLines = 3;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final base = DefaultTextStyle.of(context).style;
      final ambientStyle = base.copyWith(
        color: context.colors.onSurfaceVariant,
        height: 1.55,
      );
      final style = MediaQuery.boldTextOf(context)
          ? ambientStyle.merge(const TextStyle(fontWeight: FontWeight.bold))
          : ambientStyle;
      final preview = bookSummaryPreview(widget.text);
      final label = context.croonText(_expanded ? "收起" : "展开");
      final actionStyle = style.copyWith(
        color: context.colors.primary,
        fontWeight: FontWeight.w600,
      );
      String body = widget.text;
      if (!_expanded) {
        final painter = TextPainter(
          text: TextSpan(text: preview, style: style),
          maxLines: _previewLines,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          locale: Localizations.maybeLocaleOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        if (!painter.didExceedMaxLines && preview == widget.text) {
          painter.dispose();
          return Text(preview, style: style);
        }
        // 按实际字号给末行操作留位，截断时保留完整字符。
        final chars = preview.characters;
        var low = 0, high = chars.length;
        while (low < high) {
          final mid = (low + high + 1) ~/ 2;
          painter.text = TextSpan(
            style: style,
            children: [
              TextSpan(text: '${chars.take(mid).toString().trimRight()}…  '),
              TextSpan(text: label, style: actionStyle),
            ],
          );
          painter.layout(maxWidth: constraints.maxWidth);
          if (painter.didExceedMaxLines) {
            high = mid - 1;
          } else {
            low = mid;
          }
        }
        painter.dispose();
        body = '${chars.take(low).toString().trimRight()}…';
      }
      return InkWell(
        onTap: () => setState(() => _expanded = !_expanded),
        child: Text.rich(
          TextSpan(
            text: '$body  ',
            children: [
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Text(label, style: actionStyle),
              ),
            ],
          ),
          style: style,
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
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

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
    appBar: AppBar(
      title: ScrollTopTitle(widget.title, controller: _scroll),
    ),
    body: works.isEmpty
        ? Center(
            child: Text(
              context.croonText("暂无内容"),
              style: TextStyle(color: context.colors.onSurfaceVariant),
            ),
          )
        : ListView.builder(
            controller: _scroll,
            itemCount: works.length,
            itemBuilder: (context, i) {
              final work = works[i];
              return ListTile(
                leading: WorkCover(api: state.api, work: work, size: 50),
                title: Text(bookName(work)),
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
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }
  void load() {
    final work = widget.work;
    future = work == null
        ? widget.state.api.listAll(
            '/works',
            'works',
            query: {'content_type': 'audiobook', 'bookmarked': '1'},
          )
        : widget.state.api.list('/works/${work.id}/bookmarks', 'bookmarks');
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  /// 添加书签前先填备注，确认后才写入。
  Future<void> _add() async {
    final note = await _noteDialog(title: "添加书签");
    if (note == null) return;
    try {
      await widget.state.addBookmark(note: note);
      if (mounted) setState(load);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.croonText("保存失败：{0}", ['$error'])),
        ),
      );
    }
  }

  /// 编辑书签备注；位置本身保持不动。
  Future<void> _edit(Map<String, dynamic> bookmark) async {
    final note = await _noteDialog(
      title: "编辑书签",
      initial: '${bookmark['note'] ?? ''}',
    );
    if (note == null) return;
    try {
      await widget.state.api.request(
        'PATCH',
        '/bookmarks/${bookmark['id']}',
        body: {'note': note},
      );
      if (mounted) setState(load);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.croonText("保存失败：{0}", ['$error'])),
        ),
      );
    }
  }

  /// 备注弹窗；取消返回 null，保存返回填写的内容。
  Future<String?> _noteDialog({required String title, String initial = ''}) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.croonText(title)),
        content: TextField(
          controller: controller,
          autofocus: true,
          minLines: 1,
          maxLines: 5,
          decoration: InputDecoration(
            labelText: context.croonText("备注"),
            hintText: context.croonText("写下这一段的印象或提示"),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.croonText("取消")),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: Text(context.croonText("保存")),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: ScrollTopTitle(context.croonText("书签"), controller: _scroll),
      actions: [
        if (widget.work != null &&
            widget.work!.id == widget.state.currentWork?.id)
          IconButton(
            tooltip: context.croonText("添加书签"),
            icon: const Icon(Icons.bookmark_add_outlined),
            onPressed: _add,
          ),
      ],
    ),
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
            controller: _scroll,
            itemCount: works.length,
            itemBuilder: (context, i) {
              final work = works[i];
              return ListTile(
                leading: const Icon(Icons.menu_book_outlined),
                title: Text(bookName(work)),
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
          controller: _scroll,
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
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: context.croonText("编辑"),
                        icon: const Icon(Icons.edit_outlined),
                        onPressed: () => _edit(b),
                      ),
                      IconButton(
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
                                  content: Text(
                                    context.croonText("删除失败：{0}", [e]),
                                  ),
                                ),
                              );
                            }
                          }
                        },
                      ),
                    ],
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

class _SongSelection {
  final ids = <int>{};
  bool active = false;
  bool busy = false;

  void clear() {
    ids.clear();
    active = false;
  }

  void toggle(int id) {
    if (busy) return;
    if (!ids.add(id)) ids.remove(id);
  }

  Widget checkbox(
    BuildContext context,
    int id,
    String title,
    StateSetter update,
  ) => Semantics(
    label: title,
    child: Checkbox(
      value: ids.contains(id),
      onChanged: busy ? null : (_) => update(() => toggle(id)),
    ),
  );

  Widget actions(
    BuildContext context,
    ClientState state,
    Iterable<int> visible,
    StateSetter update, {
    required VoidCallback onPlayAll,
  }) {
    final list = visible.toList();
    final selected = list.where(ids.contains).toList();
    final compactAction = TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      minimumSize: const Size(0, 36),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return Wrap(
      spacing: active ? 8 : 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (!active) ...[
          TextButton.icon(
            style: compactAction.copyWith(
              padding: const WidgetStatePropertyAll(
                EdgeInsetsDirectional.only(start: 2, end: 4),
              ),
            ),
            onPressed: list.isEmpty ? null : onPlayAll,
            icon: const Icon(Icons.play_arrow, size: 16),
            label: Text(context.croonText("播放全部")),
          ),
          Container(
            key: const ValueKey('song-action-divider'),
            width: 1,
            height: 15,
            color: context.colors.outlineVariant,
          ),
        ],
        if (active)
          TextButton(
            onPressed: busy
                ? null
                : () => update(() {
                    if (selected.length == list.length) {
                      ids.removeAll(list);
                    } else {
                      ids.addAll(list);
                    }
                  }),
            child: Text(
              context.croonText(selected.length == list.length ? "取消全选" : "全选"),
            ),
          ),
        TextButton(
          style: active ? null : compactAction,
          onPressed: busy
              ? null
              : () => update(() {
                  if (active) {
                    clear();
                  } else {
                    active = true;
                  }
                }),
          child: Text(context.croonText(active ? "完成" : "选择")),
        ),
        if (active)
          FilledButton(
            onPressed: selected.isEmpty || busy
                ? null
                : () async {
                    update(() => busy = true);
                    final added = await _addTracksToPlaylist(
                      context,
                      state,
                      selected,
                    );
                    if (context.mounted) {
                      update(() {
                        busy = false;
                        if (added) clear();
                      });
                    }
                  },
            child: Text(
              context.croonText("添加到歌单") +
                  (selected.isEmpty ? '' : ' (${selected.length})'),
            ),
          ),
      ],
    );
  }
}

Future<void> addSongToPlaylist(
  BuildContext context,
  ClientState state,
  Song song,
) async {
  await _addTracksToPlaylist(context, state, [song.id]);
}

Future<bool> _addTracksToPlaylist(
  BuildContext context,
  ClientState state,
  List<int> trackIds,
) async {
  final lists = state.playlists
      .where((p) => p['content_type'] == 'music')
      .toList();
  var id = await showModalBottomSheet<int>(
    context: context,
    builder: (sheet) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          ListTile(title: Text(context.croonText("添加到歌单"))),
          ListTile(
            leading: const Icon(Icons.add),
            title: Text(context.croonText("新建歌单")),
            onTap: () => Navigator.pop(sheet, 0),
          ),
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
  if (id == null || !context.mounted) return false;
  try {
    if (id == 0) {
      final title = await _playlistTitle(context, "新建歌单");
      if (title == null || !context.mounted) return false;
      final result = await state.api.request(
        'POST',
        '/playlists',
        body: {'title': title, 'content_type': 'music'},
      );
      id = (result as Map)['id'] as int;
    }
    for (final trackId in trackIds.toSet()) {
      await state.api.request('PUT', '/playlists/$id/tracks/$trackId');
    }
    await state.refresh();
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.croonText("已添加到歌单"))));
    }
    return true;
  } catch (e) {
    if (id != 0) unawaited(state.refresh());
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.croonText("添加失败：{0}", [e]))),
      );
    }
    return false;
  }
}

Future<void> _batchSongs(
  BuildContext context,
  ClientState state, {
  int? id,
  String? title,
  Set<int> existing = const {},
  Future<void> Function()? reload,
}) async {
  final pick = await showDialog<bool>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: Text(context.croonText("批量添加歌曲")),
      children: [
        ListTile(
          leading: const Icon(Icons.checklist),
          title: Text(context.croonText("选择歌曲")),
          onTap: () => Navigator.pop(ctx, true),
        ),
        ListTile(
          leading: const Icon(Icons.paste),
          title: Text(context.croonText("歌曲列表")),
          subtitle: Text(context.croonText("每行一首，或用逗号分隔")),
          onTap: () => Navigator.pop(ctx, false),
        ),
      ],
    ),
  );
  if (pick == null || !context.mounted) return;
  if (pick) {
    try {
      final ids = await showDialog<Set<int>>(
        context: context,
        builder: (_) => _SongPicker(state: state, existing: existing),
      );
      if (ids == null || !context.mounted) return;
      if (id == null) {
        final name = await _playlistTitle(context, "歌单名称");
        if (name == null || !context.mounted) return;
        final result = await state.api.request(
          'POST',
          '/playlists',
          body: {'title': name, 'content_type': 'music'},
        );
        id = result['id'] as int;
      }
      try {
        for (final track in ids) {
          await state.api.request('PUT', '/playlists/$id/tracks/$track');
        }
      } finally {
        await reload?.call();
        await state.refresh();
      }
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
    return;
  }
  final titleController = TextEditingController(text: title);
  final songsController = TextEditingController();
  final result = await showDialog<({String title, List<String> songs})>(
    context: context,
    builder: (dialogContext) {
      void submit() {
        final name = titleController.text.trim();
        final songs = songsController.text
            .split(RegExp(r'[,，、\n]'))
            .map((value) => value.trim())
            .where((value) => value.isNotEmpty)
            .toSet()
            .toList();
        if (name.isEmpty || songs.isEmpty) return;
        Navigator.pop(dialogContext, (title: name, songs: songs));
      }

      return AlertDialog(
        title: Text(context.croonText("批量添加歌曲")),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (id == null)
              TextField(
                controller: titleController,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: context.croonText("歌单名称"),
                ),
              ),
            const SizedBox(height: 12),
            TextField(
              controller: songsController,
              minLines: 4,
              maxLines: 8,
              decoration: InputDecoration(
                labelText: context.croonText("歌曲列表"),
                hintText: context.croonText("每行一首，或用逗号分隔"),
                alignLabelWithHint: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(context.croonText("取消")),
          ),
          FilledButton(
            onPressed: submit,
            child: Text(context.croonText("批量添加")),
          ),
        ],
      );
    },
  );
  if (result == null || !context.mounted) return;
  try {
    final response = await state.api.request(
      'POST',
      id == null ? '/playlists' : '/playlists/$id/songs',
      body: {
        'title': result.title,
        'content_type': 'music',
        'songs': result.songs,
      },
    );
    await reload?.call();
    await state.refresh();
    if (!context.mounted) return;
    final unmatched =
        (response is Map ? response['unmatched'] as List? : null)
            ?.map((value) => '$value')
            .toList() ??
        const <String>[];
    final added = response is Map
        ? response['added_count'] ?? response['item_count'] ?? 0
        : 0;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          unmatched.isEmpty
              ? context.croonText("已添加 {0} 首歌曲", [added])
              : context.croonText("已添加 {0} 首歌曲，未找到：{1}", [
                  added,
                  unmatched.join('、'),
                ]),
        ),
      ),
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.croonText("保存失败：{0}", [e]))),
      );
    }
  }
}

class _SongPicker extends StatefulWidget {
  const _SongPicker({required this.state, required this.existing});
  final ClientState state;
  final Set<int> existing;
  @override
  State<_SongPicker> createState() => _SongPickerState();
}

class _SongPickerState extends State<_SongPicker> {
  final selected = <int>{};
  String query = '';
  final library = <Song>[];
  bool loading = true;
  Object? error;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      await widget.state.api.listAll(
        '/music/songs',
        'songs',
        isCurrent: () => mounted,
        onPage: (rows) {
          if (!mounted) return;
          setState(
            () => library.addAll(
              rows
                  .map(Song.fromJson)
                  .where((s) => !widget.existing.contains(s.id)),
            ),
          );
        },
      );
    } catch (e) {
      error = e;
    }
    if (mounted) setState(() => loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final rows = query.isEmpty
        ? library
        : library
              .where(
                (s) => '${s.displayTitle} ${s.artist} ${s.albumWork.title}'
                    .toLowerCase()
                    .contains(query),
              )
              .toList();
    return AlertDialog(
      title: Text(context.croonText("选择歌曲")),
      content: SizedBox(
        width: 480,
        height: 460,
        child: Column(
          children: [
            TextField(
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: context.croonText("搜索歌曲、歌手、专辑"),
              ),
              onChanged: (v) => setState(() => query = v.trim().toLowerCase()),
            ),
            if (loading) const LinearProgressIndicator(),
            if (error != null) Text('$error', maxLines: 2),
            Expanded(
              child: rows.isEmpty && !loading
                  ? Center(child: Text(context.croonText("暂无歌曲")))
                  : ListView.builder(
                      itemCount: rows.length,
                      itemBuilder: (_, i) {
                        final song = rows[i];
                        return CheckboxListTile(
                          value: selected.contains(song.id),
                          title: Text(
                            song.displayTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [
                              song.artist,
                              song.albumWork.title,
                            ].where((v) => v.isNotEmpty).join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onChanged: (v) => setState(() {
                            if (v == true) {
                              selected.add(song.id);
                            } else {
                              selected.remove(song.id);
                            }
                          }),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.croonText("取消")),
        ),
        FilledButton(
          onPressed: selected.isEmpty
              ? null
              : () => Navigator.pop(context, selected),
          child: Text("${context.croonText('批量添加')} (${selected.length})"),
        ),
      ],
    );
  }
}

class SongListPage extends StatefulWidget {
  const SongListPage({
    super.key,
    required this.state,
    required this.title,
    required this.songs,
    this.playlistId,
    this.album,
    this.onBack,
    this.onPlay,
    this.onBrowseSongs,
    this.loadArtistAlbum,
    this.reloadSongs,
  });
  final ClientState state;
  final String title;
  final List<Song> songs;
  final int? playlistId;
  final MusicAlbum? album;
  final VoidCallback? onBack;
  final Future<void> Function(List<Song>, int)? onPlay;
  final VoidCallback? onBrowseSongs;
  final Future<List<Song>> Function(Song)? loadArtistAlbum;
  final Future<List<Song>> Function()? reloadSongs;

  @override
  State<SongListPage> createState() => _SongListPageState();
}

class _SongListPageState extends State<SongListPage> {
  late final songs = [...widget.songs];
  bool editing = false, saving = false;
  bool _showArtistAlbums = false;
  late var _artistAlbums = MusicAlbum.group(songs);
  final _artistAlbumTracks = <int, Future<List<Song>>>{};
  final _artistAlbumContent = GlobalKey();
  int? _expandedArtistAlbum;
  final _selection = _SongSelection();
  final _scroll = ScrollController();
  ClientState get state => widget.state;
  late int _musicDetailsRevision;
  bool _reloadingSongs = false;

  @override
  void initState() {
    super.initState();
    _musicDetailsRevision = state.musicDetailsRevision;
    state.addListener(_refreshSongs);
  }

  Future<void> _refreshSongs() async {
    final load = widget.reloadSongs;
    final revision = state.musicDetailsRevision;
    if (load == null ||
        _musicDetailsRevision == revision ||
        _reloadingSongs ||
        editing ||
        saving ||
        _selection.active) {
      return;
    }
    _reloadingSongs = true;
    try {
      final loaded = await load();
      if (!mounted || state.musicDetailsRevision != revision) return;
      if (editing || saving || _selection.active) return;
      final previous = _expandedArtistAlbum;
      final album = previous == null
          ? null
          : _artistAlbums[previous].first.albumGroup;
      _musicDetailsRevision = revision;
      setState(() {
        songs
          ..clear()
          ..addAll(loaded);
        _artistAlbums = MusicAlbum.group(songs);
        _artistAlbumTracks.clear();
        final index = _artistAlbums.indexWhere(
          (item) => item.first.albumGroup == album,
        );
        _expandedArtistAlbum = index == -1 ? null : index;
      });
    } catch (_) {
      // Keep the current list when its data cannot be reloaded.
      _musicDetailsRevision = revision;
    } finally {
      _reloadingSongs = false;
      if (mounted && revision != state.musicDetailsRevision) {
        unawaited(_refreshSongs());
      }
    }
  }

  @override
  void dispose() {
    state.removeListener(_refreshSongs);
    _scroll.dispose();
    super.dispose();
  }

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

  Future<void> play(int index, [List<Song>? entries]) => change(() async {
    final queue = entries ?? songs;
    if (widget.onPlay case final onPlay?) {
      await onPlay(queue, index);
      return;
    }
    final navigator = Navigator.of(context);
    final route = MaterialPageRoute<void>(builder: (_) => PlayerPage(state: state));
    final shown = navigator.push(route);
    try {
      await state.openSongs(queue, index);
      await shown;
    } catch (_) {
      if (route.isActive) navigator.removeRoute(route);
      rethrow;
    }
  });

  Widget _artistViewMenu(BuildContext context) => SizedBox(
    width: 126,
    child: _LibraryDropdown<bool>(
      tooltip: context.croonText("显示内容"),
      value: _showArtistAlbums,
      options: {
        false: (context.croonText("全部歌曲"), Icons.music_note_outlined),
        true: (context.croonText("全部专辑"), Icons.album_outlined),
      },
      onSelected: (showAlbums) {
        if (_showArtistAlbums == showAlbums) return;
        setState(() {
          _selection.clear();
          _showArtistAlbums = showAlbums;
        });
      },
    ),
  );

  void _toggleArtistAlbum(int index) {
    final previous = _expandedArtistAlbum;
    if (previous != null && index > previous && _scroll.hasClients) {
      final content = _artistAlbumContent.currentContext?.findRenderObject();
      final geometry = content is RenderSliver ? content.geometry : null;
      if (geometry != null) {
        // Removing the preceding album should leave the tapped header in view.
        _scroll.jumpTo(max(0.0, _scroll.offset - geometry.scrollExtent));
      }
    }
    setState(() {
      _selection.clear();
      _expandedArtistAlbum = previous == index ? null : index;
    });
  }

  Widget _artistAlbumList(BuildContext context) {
    if (_artistAlbums.isEmpty) {
      return Center(child: Text(context.croonText("暂无专辑")));
    }
    final expanded = _expandedArtistAlbum;
    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverList.builder(
          itemCount: expanded == null ? _artistAlbums.length : expanded + 1,
          itemBuilder: (context, i) => _artistAlbumHeader(i),
        ),
        if (expanded != null) ...[
          _artistAlbumSongs(expanded),
          SliverList.builder(
            itemCount: _artistAlbums.length - expanded - 1,
            itemBuilder: (context, i) => _artistAlbumHeader(expanded + i + 1),
          ),
        ],
      ],
    );
  }

  Widget _artistAlbumHeader(int index) {
    final album = _artistAlbums[index];
    final expanded = _expandedArtistAlbum == index;
    final title = album.first.album.isEmpty
        ? context.croonText("未知专辑")
        : album.first.album;
    final cover = album.cover;
    final artwork = state.musicArtworkFor(cover);
    return Semantics(
      expanded: expanded,
      child: ListTile(
        leading: WorkCover(
          api: state.api,
          work: cover.albumWork,
          size: 48,
          trackCoverId: artwork.trackId,
          coverHash: artwork.hash,
        ),
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: album.artist.isEmpty
            ? null
            : Text(
                album.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
        trailing: Icon(expanded ? Icons.expand_less : Icons.expand_more),
        onTap: saving ? null : () => _toggleArtistAlbum(index),
      ),
    );
  }

  Widget _artistAlbumSongs(int index) => FutureBuilder<List<Song>>(
    key: _artistAlbumContent,
    future: _artistAlbumTracks.putIfAbsent(
      index,
      () => Future.sync(
        () => widget.loadArtistAlbum!(_artistAlbums[index].first),
      ),
    ),
    builder: (context, snapshot) {
      final entries = snapshot.data;
      return SliverMainAxisGroup(
        slivers: [
          if (snapshot.connectionState != ConnectionState.done)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(12),
                child: Center(child: CircularProgressIndicator()),
              ),
            )
          else if (snapshot.hasError)
            SliverToBoxAdapter(
              child: ListTile(
                title: Text(context.croonText("加载失败：{0}", [snapshot.error])),
                trailing: TextButton(
                  onPressed: () =>
                      setState(() => _artistAlbumTracks.remove(index)),
                  child: Text(context.croonText("重试")),
                ),
              ),
            )
          else if (entries == null || entries.isEmpty)
            SliverToBoxAdapter(
              child: ListTile(title: Text(context.croonText("暂无歌曲"))),
            )
          else ...[
            if (!state.offline)
              SliverToBoxAdapter(child: _songActions(entries)),
            SliverList.builder(
              itemCount: entries.length,
              itemBuilder: (context, i) => row(i, entries),
            ),
          ],
        ],
      );
    },
  );

  Widget _songActions(List<Song> entries) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: Padding(
      padding: const EdgeInsetsDirectional.only(start: 14),
      child: _selection.actions(
        context,
        state,
        entries.map((song) => song.id),
        (update) {
          setState(update);
          if (!_selection.active) unawaited(_refreshSongs());
        },
        onPlayAll: () => play(0, entries),
      ),
    ),
  );

  Widget row(int i, [List<Song>? entries]) {
    final song = (entries ?? songs)[i];
    final work = song.albumWork;
    final current = state.displayedSongId == song.id;
    final artwork = state.musicArtworkFor(song);
    return ListTile(
      key: ValueKey(song.id),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      tileColor: current ? context.colors.secondaryContainer : null,
      leading: _selection.active
          ? _selection.checkbox(context, song.id, song.displayTitle, setState)
          : WorkCover(
              api: state.api,
              work: work,
              size: 44,
              trackCoverId: artwork.trackId,
              coverHash: artwork.hash,
            ),
      selected: _selection.ids.contains(song.id),
      title: Text(
        song.displayTitle,
        semanticsLabel: current
            ? '${context.croonText("正在播放")} · ${song.displayTitle}'
            : null,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: current
            ? TextStyle(color: context.colors.onSecondaryContainer)
            : null,
      ),
      trailing: _selection.active
          ? null
          : editing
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
          : _SongRowActions(
              state: state,
              song: song,
              compact: MediaQuery.sizeOf(context).width < 640,
            ),
      onTap: _selection.active
          ? () => setState(() => _selection.toggle(song.id))
          : editing
          ? null
          : () => play(i, entries),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) => _buildList(context),
  );

  Widget _buildList(BuildContext context) {
    final actions = [
      if (widget.loadArtistAlbum != null) _artistViewMenu(context),
      if (widget.playlistId != null &&
          !editing &&
          !_selection.active &&
          !state.offline)
        IconButton(
          icon: const Icon(Icons.playlist_add),
          tooltip: context.croonText("批量添加歌曲"),
          onPressed: saving
              ? null
              : () async {
                  setState(() => saving = true);
                  try {
                    await _batchSongs(
                      context,
                      state,
                      id: widget.playlistId,
                      title: widget.title,
                      existing: songs.map((e) => e.id).toSet(),
                      reload: () async {
                        final rows = await state.api.list(
                          '/playlists/${widget.playlistId}',
                          'songs',
                        );
                        if (!mounted) return;
                        setState(() {
                          songs
                            ..clear()
                            ..addAll(rows.map(Song.fromJson));
                        });
                      },
                    );
                  } finally {
                    if (mounted) setState(() => saving = false);
                  }
                },
        ),
      if (widget.playlistId != null && !_selection.active && songs.isNotEmpty)
        TextButton(
          onPressed: saving
              ? null
              : () {
                  setState(() => editing = !editing);
                  if (!editing) unawaited(_refreshSongs());
                },
          child: Text(context.croonText(editing ? "完成" : "编辑")),
        ),
    ];
    final body = _showArtistAlbums
        ? _artistAlbumList(context)
        : songs.isEmpty
        ? Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(context.croonText("暂无歌曲")),
                if (widget.onBrowseSongs case final browse?)
                  TextButton(
                    onPressed: browse,
                    child: Text(context.croonText("浏览歌曲")),
                  ),
              ],
            ),
          )
        : editing
        ? ReorderableListView.builder(
            itemCount: songs.length,
            buildDefaultDragHandles: false,
            onReorderItem: reorder,
            itemBuilder: (_, i) => row(i),
          )
        : Column(
            children: [
              if (!state.offline) _songActions(songs),
              Expanded(
                child: ListView.builder(
                  controller: _scroll,
                  itemCount: songs.length,
                  itemBuilder: (_, i) => row(i),
                ),
              ),
            ],
          );
    final onBack = widget.onBack;
    if (onBack == null) {
      return Scaffold(
        appBar: AppBar(
          title: ScrollTopTitle(widget.title, controller: _scroll),
          actions: actions,
        ),
        body: body,
        bottomNavigationBar: SafeArea(
          top: false,
          child: _AudioPlaybackBar(state: state, loadingOnly: true),
        ),
      );
    }
    final album = widget.album == null || songs.isEmpty
        ? widget.album
        : MusicAlbum(songs);
    final albumArtwork = album == null
        ? null
        : state.musicArtworkFor(album.cover);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) onBack();
      },
      child: Column(
        children: [
          ListTile(
            leading: BackButton(onPressed: onBack),
            title: Text(
              widget.title,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            trailing: actions.isEmpty
                ? null
                : Row(mainAxisSize: MainAxisSize.min, children: actions),
          ),
          if (album != null)
            ListTile(
              leading: WorkCover(
                api: state.api,
                work: album.cover.albumWork,
                size: 52,
                trackCoverId: albumArtwork!.trackId,
                coverHash: albumArtwork.hash,
              ),
              title: Text(
                album.artist.isEmpty ? context.croonText("未知歌手") : album.artist,
              ),
              subtitle: Text(context.croonText("{0} 首歌曲", [songs.length])),
            ),
          Expanded(child: body),
        ],
      ),
    );
  }
}

class _SongRowActions extends StatelessWidget {
  const _SongRowActions({
    required this.state,
    required this.song,
    required this.compact,
  });
  final ClientState state;
  final Song song;
  final bool compact;

  @override
  Widget build(BuildContext context) => compact
      ? SongActions(state: state, song: song, includeCache: true)
      : Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TrackCacheButton(
              state: state,
              work: song.albumWork,
              track: song.track,
            ),
            SongActions(state: state, song: song),
          ],
        );
}

class SongActions extends StatelessWidget {
  const SongActions({
    super.key,
    required this.state,
    required this.song,
    this.includeCache = false,
  });
  final ClientState state;
  final Song song;
  final bool includeCache;

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    tooltip: context.croonText("歌曲操作"),
    itemBuilder: (_) => [
      if (includeCache && state.cache.available)
        PopupMenuItem(
          value: 'cache',
          enabled:
              !state.cache.contains(song.id) &&
              !state.cache.downloading(song.id),
          child: Text(
            context.croonText(
              state.cache.contains(song.id)
                  ? "已缓存"
                  : state.cache.downloading(song.id)
                  ? "正在缓存"
                  : "缓存音轨",
            ),
          ),
        ),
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
      if (action == 'cache') {
        unawaited(cacheTrack(context, state, song.albumWork, song.track));
      } else if (action == 'next') {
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
    this.query = '',
    this.onOpen,
  });
  final ClientState state;
  final String contentType;
  final String query;
  final Future<void> Function(Map<String, dynamic>)? onOpen;
  @override
  State<PlaylistsPage> createState() => _PlaylistsPageState();
}

Future<String?> _playlistTitle(
  BuildContext context,
  String heading, {
  String initial = '',
  bool editing = false,
}) {
  var name = initial;
  return showDialog<String>(
    context: context,
    builder: (dialogContext) {
      void submit() {
        if (name.trim().isNotEmpty) Navigator.pop(dialogContext, name.trim());
      }

      return AlertDialog(
        title: Text(context.croonText(heading)),
        content: TextFormField(
          initialValue: initial,
          onChanged: (value) => name = value,
          onFieldSubmitted: (_) => submit(),
          autofocus: true,
          decoration: InputDecoration(labelText: context.croonText("名称")),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(context.croonText("取消")),
          ),
          FilledButton(
            onPressed: submit,
            child: Text(context.croonText(editing ? "保存" : "创建")),
          ),
        ],
      );
    },
  );
}

class _PlaylistsPageState extends State<PlaylistsPage> {
  bool get music => widget.contentType == 'music';
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }
  Future<void> create([Map<String, dynamic>? playlist]) async {
    final editing = playlist != null;
    final title = await _playlistTitle(
      context,
      editing ? "重命名" : (music ? "新建歌单" : "新建书单"),
      initial: editing ? '${playlist['title']}' : '',
      editing: editing,
    );
    if (title == null || !mounted) return;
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

  Future<void> createFromSongs() => _batchSongs(context, widget.state);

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
      if (widget.onOpen case final onOpen?) {
        await onOpen(playlist);
        return;
      }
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
      final search = MediaSearch(widget.query);
      final lists = widget.state.playlists
          .where(
            (p) =>
                (p['content_type'] ?? 'audiobook') == widget.contentType &&
                search.matches('${p['title']}'),
          )
          .toList();
      final empty = Center(
        child: Text(
          music ? context.croonText("暂无歌单") : context.croonText("暂无书单"),
        ),
      );
      final tiles = lists
          .map(
            (p) => ListTile(
              leading: Icon(Icons.queue_music, color: context.colors.primary),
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
          .toList();
      if (widget.onOpen != null) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 16),
              child: Row(
                children: [
                  TextButton.icon(
                    onPressed: create,
                    icon: const Icon(Icons.add),
                    label: Text(context.croonText("新建歌单")),
                  ),
                  if (music)
                    TextButton.icon(
                      onPressed: createFromSongs,
                      icon: const Icon(Icons.playlist_add),
                      label: Text(context.croonText("批量添加")),
                    ),
                ],
              ),
            ),
            if (tiles.isEmpty) empty else ...tiles,
          ],
        );
      }
      return Scaffold(
        appBar: AppBar(
          title: ScrollTopTitle(
            context.croonText(music ? "歌单" : "书单"),
            controller: _scroll,
          ),
          actions: [
            if (music)
              IconButton(
                tooltip: context.croonText("批量添加歌曲"),
                onPressed: createFromSongs,
                icon: const Icon(Icons.playlist_add),
              ),
            IconButton(
              tooltip: context.croonText(music ? "新建歌单" : "新建书单"),
              onPressed: create,
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        body: tiles.isEmpty
            ? empty
            : ListView(controller: _scroll, children: tiles),
      );
    },
  );
}
