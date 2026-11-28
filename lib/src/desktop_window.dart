import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

/// The three shapes of the desktop window: the full app, a small player
/// strip, and a tiny always-on-top control.
enum DesktopWindowMode { normal, mini, micro }

class DesktopWindow extends ChangeNotifier {
  DesktopWindow._();
  static final instance = DesktopWindow._();

  static const normalMinimum = Size(760, 520);
  static const miniSize = Size(560, 150);
  static const microSize = Size(300, 88);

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
  Color? _surface;
  static const _macWindow = MethodChannel('croon/desktop_window');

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
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        size: Size(1100, 720),
        minimumSize: normalMinimum,
        center: true,
        title: 'Croon',
      ),
      () async {
        await windowManager.show();
        await windowManager.focus();
      },
    );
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

  Future<void> startDragging() => windowManager.startDragging();
  Future<void> close() => windowManager.close();
}
