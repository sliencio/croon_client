part of '../main.dart';

/// Windows 托盘图标：左键回到主窗口，右键弹出播放控制面板。
///
/// 图标本身由 runner 用 Shell_NotifyIcon 创建，这里只负责收发状态：
/// 面板的播放操作用 run 方法名通过 "croon/tray" 通道回到 [_onAction]。
class DesktopTray {
  DesktopTray._();

  static final instance = DesktopTray._();
  static const _channel = MethodChannel('croon/tray');

  ClientState? _state;
  bool _installed = false;
  bool _attached = false;
  bool _dark = true;
  String _showLabel = '显示主界面';
  String _quitLabel = '退出 Croon';
  Color? _surface;
  Color? _text;
  Color? _dim;
  Color? _accent;
  Color? _onAccent;
  Color? _divider;

  bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  /// 进入主界面后调用；账号切换时会把状态来源换成新的会话。
  Future<void> attach(ClientState state) async {
    if (!supported) return;
    if (!identical(_state, state)) {
      _state?.removeListener(_pushState);
      _state = state;
      state.addListener(_pushState);
    }
    if (_attached) return;
    _attached = true;
    _channel.setMethodCallHandler(_onAction);
    try {
      final installed = await _channel.invokeMethod<bool>('enable', {
        'tooltip': '沐声',
      });
      _installed = installed ?? false;
    } catch (error) {
      // 托盘不可用时保持任务栏最小化，不影响其他功能。
      _installed = false;
      debugPrint('托盘图标不可用：$error');
    }
    DesktopWindow.instance.trayEnabled = _installed;
    if (_installed) _pushState();
  }

  /// [ClientState] 变化时把播放状态同步给托盘面板。
  void _pushState() {
    final state = _state;
    if (!supported || !_installed || state == null) return;
    unawaited(
      _channel.invokeMethod<void>('state', _snapshot(state)).catchError((
        Object _,
      ) {}),
    );
  }

  /// 语言或配色变化后重新同步一次，面板上的文案和主题随之更新。
  void updateAppearance({
    required String show,
    required String quit,
    required bool dark,
    Color? surface,
    Color? text,
    Color? dim,
    Color? accent,
    Color? onAccent,
    Color? divider,
  }) {
    final changed =
        show != _showLabel ||
        quit != _quitLabel ||
        dark != _dark ||
        surface != _surface ||
        text != _text ||
        dim != _dim ||
        accent != _accent ||
        onAccent != _onAccent ||
        divider != _divider;
    _dark = dark;
    _showLabel = show;
    _quitLabel = quit;
    _surface = surface;
    _text = text;
    _dim = dim;
    _accent = accent;
    _onAccent = onAccent;
    _divider = divider;
    if (changed) _pushState();
  }

  /// 在鼠标附近弹出面板；当前状态随调用一起送过去。
  Future<void> showPanel() async {
    final state = _state;
    if (!supported || state == null) return;
    try {
      await _channel.invokeMethod<void>('show', {'state': _snapshot(state)});
    } catch (error) {
      debugPrint('弹出托盘面板失败：$error');
    }
  }

  /// 退出前移除通知区图标，避免残留一个点不动的图标。
  Future<void> detach() async {
    if (!supported || !_installed) return;
    _installed = false;
    try {
      await _channel.invokeMethod<void>('disable');
    } catch (_) {}
  }

  Map<String, Object?> _snapshot(ClientState state) {
    final work = state.currentWork;
    final track = state.currentTrack;
    final favorite =
        work != null && state.favorites.any((item) => item.id == work.id);
    final author = work == null
        ? ''
        : work.author.isNotEmpty
        ? work.author
        : work.narrator;
    // 有声书关心书名和第几集，轨道名往往是 005 这种文件名；音乐才看单曲名。
    var title = track?.title ?? work?.displayTitle ?? '';
    var subtitle = author;
    if (work != null && work.contentType != 'music') {
      title = bookName(work);
      if (track != null) {
        final chapter = formatChapterLabel(
          trackNumber(track, state.trackIndex),
          total: work.trackCount > 0 ? work.trackCount : state.tracks.length,
        );
        if (chapter.isNotEmpty) subtitle = chapter;
      }
    }
    return {
      'playing': state.player.playing || state.waitingForPlayback,
      'volume': state.volume,
      'title': title,
      'subtitle': subtitle,
      'favorite': favorite,
      'canFavorite': work != null,
      'dark': _dark,
      'showLabel': _showLabel,
      'quitLabel': _quitLabel,
      // 自绘菜单按这些颜色画，跟应用当前主题保持一致。
      if (_surface != null) 'surface': _surface!.toARGB32(),
      if (_text != null) 'text': _text!.toARGB32(),
      if (_dim != null) 'dim': _dim!.toARGB32(),
      if (_accent != null) 'accent': _accent!.toARGB32(),
      if (_onAccent != null) 'onAccent': _onAccent!.toARGB32(),
      if (_divider != null) 'divider': _divider!.toARGB32(),
    };
  }

  Future<Object?> _onAction(MethodCall call) async {
    final state = _state;
    switch (call.method) {
      case 'showPanel':
        await showPanel();
      case 'prev':
        await state?.skipTrack(-1);
      case 'next':
        await state?.skipTrack(1);
      case 'toggle':
        await state?.togglePlayback();
      case 'volume':
        if (call.arguments case final num value) {
          state?.applyVolume(value.toDouble());
        }
      case 'favorite':
        final work = state?.currentWork;
        if (work != null) {
          await state?.toggleFavorite(work);
          _pushState();
        }
      case 'showMain':
        await DesktopWindow.instance.showMain();
      case 'quit':
        await DesktopWindow.instance.requestExit();
    }
    return null;
  }
}
