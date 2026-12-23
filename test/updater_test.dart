import 'package:croon_client/src/updater.dart';
import 'package:croon_client/src/localization.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  testWidgets(
    'iOS 和 Linux 提示新版本并打开官方发布页',
    (tester) async {
      expect(Updater.supported, isTrue);
      final target = Updater.target!;
      expect(target.opensReleasePage, isTrue);
      PackageInfo.setMockInitialValues(
        appName: '沐声',
        packageName: 'croon',
        version: '0.2.8',
        buildNumber: '24',
        buildSignature: '',
      );
      const release = {
        'tag_name': 'v0.2.9',
        'body': '更新内容测试',
        'html_url': 'https://example.invalid',
      };
      final notice = UpdateNotice.instance;
      final original = notice.check;
      addTearDown(() async {
        notice.check = () async => null;
        await notice.refresh();
        notice.check = original;
      });
      notice.check = () => Updater.updateForRelease(release, target, '0.2.8');
      await notice.refresh();
      expect(notice.available, isTrue);
      expect(notice.info!.asset, isNull);
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final messenger = tester.binding.defaultBinaryMessenger;
      String? opened;
      messenger.setMockMethodCallHandler(channel, (call) async {
        opened = call.arguments['url'] as String;
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        MaterialApp(home: UpdateDialog(info: notice.info)),
      );
      await tester.pumpAndSettle();
      expect(find.text('更新内容测试'), findsOneWidget);
      expect(find.textContaining('0.2.9'), findsOneWidget);
      expect(find.text(croonText('安装更新')), findsNothing);
      await tester.tap(find.text(croonText('前往 GitHub 下载')));
      await tester.pumpAndSettle();
      expect(
        opened,
        'https://github.com/sliencio/croon_client/releases/tag/v0.2.9',
      );
      notice.check = () => Updater.updateForRelease(release, target, '0.2.9');
      await notice.refresh();
      expect(notice.available, isFalse);
    },
    variant: TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.linux}),
  );

  test('原有安装平台保留应用内下载', () async {
    for (final platform in [
      UpdateTarget.android,
      UpdateTarget.windows,
      UpdateTarget.macOS,
    ]) {
      expect(platform.opensReleasePage, isFalse);
    }
    final info = await Updater.updateForRelease(
      {
        'tag_name': 'v0.2.9',
        'assets': [
          {
            'name': 'windows-x64.zip',
            'browser_download_url': 'https://example.org/windows-x64.zip',
          },
        ],
      },
      UpdateTarget.windows,
      '0.2.8',
    );
    expect(info?.asset?.name, 'windows-x64.zip');
  });

  test('release 标签比当前版本新时才提示更新', () {
    expect(Updater.isNewerVersion('v0.2.5', '0.2.4'), isTrue);
    expect(Updater.isNewerVersion('0.2.4', '0.2.4'), isFalse);
    expect(Updater.isNewerVersion('0.3', '0.2.9'), isTrue);
    expect(Updater.isNewerVersion('1.0', '1.0.0'), isFalse);
    expect(Updater.isNewerVersion('v1.2.10', '1.2.9'), isTrue);
    expect(Updater.isNewerVersion('release-0.10.0', '0.9.0'), isTrue);
  });
}
