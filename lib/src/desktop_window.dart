import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

/// The three shapes of the desktop window: the full app, a small player
/// strip, and a tiny always-on-top control.
enum DesktopWindowMode { normal, mini, micro }

enum DesktopCloseBehavior { ask, exit, minimize }

class DesktopWindow extends ChangeNotifier with WindowListener {
  DesktopWindow._();
  static final instance = DesktopWindow._();

  static const normalMinimum = Size(360, 520);
  static const miniSize = Size(560, 150);
  static const microSize = Size(300, 88);
  static const _closePreference = 'croon.desktopCloseBehavior';

  bool get supported =>
      !kIsWeb &&
      const {
        TargetPlatform.windows,
        TargetPlatform.macOS,
        TargetPlatform.linux,
      }.contains(defaultTargetPlatform);

  DesktopWindowMode _mode = DesktopWindowMode.normal;
  DesktopWindowMode get mode => _mode;
  bool get isMini => _mode == DesktopWindowMode.mini;
  bool get isMicro => _mode == DesktopWindowMode.micro;

  /// The size the main UI is laid out at while a smaller window is showing.
  Size normalSize = const Size(1100, 720);
  Rect? _normalBounds;
  bool _busy = false;
  bool _closing = false;
  DesktopCloseBehavior _closeBehavior = DesktopCloseBehavior.ask;
  DesktopCloseBehavior get closeBehavior => _closeBehavior;
  Future<({DesktopCloseBehavior behavior, bool remember})?> Function()?
  confirmClose;
  Future<void> Function()? beforeExit;
  Color? _surface;
  static const _macWindow = MethodChannel('croon/desktop_window');
  static const _taskbar = MethodChannel('croon/desktop_taskbar');

  void updateSurface(Color surface) {
    if (surface == _surface) return;
    _surface = surface;
    if (_mode != DesktopWindowMode.normal) unawaited(_setCompactSurface());
  }

  Future<void> _setCompactSurface() async {
    final surface = _surface;
    if (surface != null && defaultTargetPlatform == TargetPlatform.macOS) {
      await _macWindow.invokeMethod<void>('compactSurface', surface.toARGB32());
    }
  }

  Future<void> initialize() async {
    if (!supported) return;
    await windowManager.ensureInitialized();
    if (defaultTargetPlatform == TargetPlatform.windows) {
      _taskbar.setMethodCallHandler((call) async {
        if (call.method == 'exit') await requestExit();
      });
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_closePreference);
      _closeBehavior = DesktopCloseBehavior.values.firstWhere(
        (behavior) => behavior.name == saved,
        orElse: () => DesktopCloseBehavior.ask,
      );
    } on Exception {
      _closeBehavior = DesktopCloseBehavior.ask;
    }
    windowManager.addListener(this);
    await windowManager.setPreventClose(true);
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        size: Size(1100, 720),
        minimumSize: normalMinimum,
        center: true,
        title: '沐声',
      ),
    );
    await windowManager.show();
    await windowManager.focus();
  }

  Future<void> setMode(DesktopWindowMode next) async {
    if (!supported || next == _mode || _busy) return;
    _busy = true;
    final previous = _mode;
    try {
      if (next == DesktopWindowMode.normal) {
        await windowManager.setAlwaysOnTop(false);
        await windowManager.setResizable(true);
        await windowManager.setMaximumSize(const Size(10000, 10000));
        await windowManager.setTitleBarStyle(TitleBarStyle.normal);
        await windowManager.setMinimumSize(normalMinimum);
        final bounds = _normalBounds;
        if (bounds != null) await windowManager.setBounds(bounds);
        _normalBounds = null;
      } else {
        if (previous == DesktopWindowMode.normal) {
          _normalBounds = await windowManager.getBounds();
          normalSize = _normalBounds!.size;
        }
        final size = next == DesktopWindowMode.micro ? microSize : miniSize;
        // The small windows have one fixed size: pin min and max to it and
        // turn resizing off, so they can never be stretched into blank space.
        await windowManager.setResizable(true);
        await windowManager.setMaximumSize(const Size(10000, 10000));
        await windowManager.setMinimumSize(size);
        if (defaultTargetPlatform == TargetPlatform.windows) {
          // hidden reserves an eight-pixel resize frame, even though these
          // windows cannot be resized. Frameless gives Flutter the full area.
          await windowManager.setAsFrameless();
        } else {
          await windowManager.setTitleBarStyle(
            TitleBarStyle.hidden,
            windowButtonVisibility: false,
          );
          await _setCompactSurface();
        }
        await windowManager.setSize(size);
        await windowManager.setMaximumSize(size);
        await windowManager.setResizable(false);
        await windowManager.setAlwaysOnTop(true);
        // Some platforms ignore a resize while the title bar style changes;
        // check the result and apply it again if it did not stick.
        await Future<void>.delayed(const Duration(milliseconds: 80));
        final actual = await windowManager.getSize();
        if ((actual.width - size.width).abs() > 2 ||
            (actual.height - size.height).abs() > 2) {
          await windowManager.setResizable(true);
          await windowManager.setSize(size);
          await windowManager.setResizable(false);
        }
      }
      _mode = next;
      notifyListeners();
    } finally {
      _busy = false;
    }
  }

  /// 托盘图标就绪后，最小化改为收进托盘，而不是留在任务栏。
  bool trayEnabled = false;

  Future<void> showMain() async {
    if (!supported) return;
    await windowManager.show();
    await windowManager.focus();
  }

  @override
  void onWindowMinimize() {
    if (trayEnabled) unawaited(windowManager.hide());
  }

  Future<void> startDragging() => windowManager.startDragging();

  Future<void> setCloseBehavior(DesktopCloseBehavior behavior) async {
    if (_closeBehavior == behavior) return;
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(_closePreference, behavior.name)) {
      throw Exception('无法保存关闭窗口设置');
    }
    _closeBehavior = behavior;
    notifyListeners();
  }

  @override
  void onWindowClose() => unawaited(close());

  Future<void> close() => _handleClose();

  Future<void> requestExit() => _handleClose(forceExit: true);

  Future<void> _handleClose({bool forceExit = false}) async {
    if (!supported || _closing) return;
    _closing = true;
    try {
      var behavior = forceExit ? DesktopCloseBehavior.exit : _closeBehavior;
      if (behavior == DesktopCloseBehavior.ask) {
        final confirm = confirmClose;
        if (confirm == null) return;
        // 小窗放不下确认对话框，先恢复主窗口。
        final previous = mode;
        if (previous != DesktopWindowMode.normal) {
          await setMode(DesktopWindowMode.normal);
          if (mode != DesktopWindowMode.normal) return;
        }
        final choice = await confirm();
        if (choice?.behavior != DesktopCloseBehavior.exit &&
            previous != DesktopWindowMode.normal) {
          await setMode(previous);
        }
        if (choice == null) return;
        behavior = choice.behavior;
        if (choice.remember) {
          try {
            await setCloseBehavior(behavior);
          } on Exception {
            // 存储不可用时仍执行本次选择。
          }
        }
      }
      if (behavior == DesktopCloseBehavior.minimize) {
        if (trayEnabled) {
          await windowManager.hide();
        } else {
          await windowManager.minimize();
        }
      } else if (behavior == DesktopCloseBehavior.exit) {
        try {
          await beforeExit?.call().timeout(const Duration(seconds: 2));
        } on Exception {
          // 进度同步超时或网络失败时允许退出。
        }
        if (defaultTargetPlatform == TargetPlatform.windows) {
          // 确认退出后让系统按正常的窗口关闭顺序清理 Flutter 和音频插件；
          // 托盘图标在窗口销毁时由 runner 自己移除。
          await windowManager.setPreventClose(false);
          windowManager.removeListener(this);
          try {
            await windowManager.close();
          } on Exception {
            windowManager.addListener(this);
            await windowManager.setPreventClose(true);
            rethrow;
          }
        } else {
          await windowManager.destroy();
        }
      }
    } on Exception catch (error) {
      debugPrint('处理窗口关闭失败：$error');
    } finally {
      _closing = false;
    }
  }

  @override
  void dispose() {
    if (defaultTargetPlatform == TargetPlatform.windows) {
      _taskbar.setMethodCallHandler(null);
    }
    windowManager.removeListener(this);
    super.dispose();
  }
}
