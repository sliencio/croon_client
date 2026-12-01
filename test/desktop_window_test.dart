import 'package:croon_client/src/desktop_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('关闭窗口支持取消、记住最小化和退出前保存', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    const preference = 'croon.desktopCloseBehavior';
    SharedPreferences.setMockInitialValues({preference: 'ask'});
    final prefs = await SharedPreferences.getInstance();
    const channel = MethodChannel('window_manager');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const screen = MethodChannel('dev.leanflutter.plugins/screen_retriever');
    const display = {
      'id': '1',
      'size': {'width': 1920.0, 'height': 1080.0},
      'visiblePosition': {'dx': 0.0, 'dy': 0.0},
    };
    messenger.setMockMethodCallHandler(
      screen,
      (call) async => switch (call.method) {
        'getPrimaryDisplay' => display,
        'getAllDisplays' => {
          'displays': [display],
        },
        'getCursorScreenPoint' => {'dx': 0.0, 'dy': 0.0},
        _ => null,
      },
    );
    final actions = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      actions.add(
        call.method == 'setPreventClose'
            ? 'setPreventClose:${call.arguments['isPreventClose']}'
            : call.method,
      );
      if (call.method == 'getBounds') {
        return {'x': 0.0, 'y': 0.0, 'width': 1100.0, 'height': 720.0};
      }
      return call.method.startsWith('is') ? false : null;
    });
    final window = DesktopWindow.instance;
    addTearDown(() async {
      window.confirmClose = null;
      window.beforeExit = null;
      await window.setCloseBehavior(DesktopCloseBehavior.ask);
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(screen, null);
      debugDefaultTargetPlatformOverride = null;
    });

    await window.initialize();
    expect(actions, contains('setPreventClose:true'));
    actions.clear();
    window.confirmClose = () async {
      actions.add('ask');
      return null;
    };
    await window.close();
    expect(actions, ['ask']);
    actions.clear();

    window.confirmClose = () async =>
        (behavior: DesktopCloseBehavior.minimize, remember: true);
    await window.close();
    expect(actions, ['minimize']);
    expect(prefs.getString(preference), 'minimize');
    actions.clear();
    window.confirmClose = () async => throw StateError('不应重复询问');
    await window.close();
    expect(actions, ['minimize']);
    actions.clear();

    await window.setCloseBehavior(DesktopCloseBehavior.ask);
    window.confirmClose = () async =>
        (behavior: DesktopCloseBehavior.exit, remember: false);
    window.beforeExit = () async => actions.add('save');
    await window.close();
    expect(actions, ['save', 'setPreventClose:false', 'close']);
    expect(prefs.getString(preference), 'ask');
  });

  test('Windows fixed player uses the full native client area', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('window_manager');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    var width = 1100.0, height = 720.0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'setBounds') {
        width = call.arguments['width'] as double? ?? width;
        height = call.arguments['height'] as double? ?? height;
      }
      if (call.method == 'getBounds') {
        return {'x': 0.0, 'y': 0.0, 'width': width, 'height': height};
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final window = DesktopWindow.instance;
    await window.setMode(DesktopWindowMode.mini);
    expect(window.mode, DesktopWindowMode.mini);
    expect(calls.map((call) => call.method), contains('setAsFrameless'));
    expect(
      calls.map((call) => call.method),
      isNot(contains('setTitleBarStyle')),
    );
    expect(width, DesktopWindow.miniSize.width);
    expect(height, DesktopWindow.miniSize.height);

    await window.setMode(DesktopWindowMode.normal);
    expect(window.mode, DesktopWindowMode.normal);
    expect(
      calls
          .lastWhere((call) => call.method == 'setTitleBarStyle')
          .arguments['titleBarStyle'],
      'normal',
    );
    expect(width, 1100);
    expect(height, 720);
  });
}
