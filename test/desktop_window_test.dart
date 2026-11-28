import 'package:croon_client/src/desktop_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
