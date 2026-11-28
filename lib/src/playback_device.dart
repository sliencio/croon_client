import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';

class PlaybackDevice {
  const PlaybackDevice(this.platform, [this.name = '']);

  final String platform, name;

  Map<String, String> toJson() => {
    if (platform.isNotEmpty) 'platform': platform,
    if (name.trim().isNotEmpty) 'device_name': name.trim(),
  };

  String get label {
    if (name.isEmpty) return platform;
    if (platform.isEmpty ||
        name.toLowerCase().startsWith(platform.toLowerCase())) {
      return name;
    }
    return '$platform · $name';
  }

  static final Future<PlaybackDevice> current = _detect();

  static Future<PlaybackDevice> _detect() async {
    final fallback = kIsWeb
        ? 'Web'
        : switch (defaultTargetPlatform) {
            TargetPlatform.android => 'Android',
            TargetPlatform.iOS => 'iOS',
            TargetPlatform.macOS => 'Mac',
            TargetPlatform.windows => 'Windows',
            TargetPlatform.linux => 'Linux',
            TargetPlatform.fuchsia => '',
          };
    try {
      return await _readDevice().timeout(
        const Duration(seconds: 2),
        onTimeout: () => PlaybackDevice(fallback),
      );
    } catch (_) {
      return PlaybackDevice(fallback);
    }
  }

  static Future<PlaybackDevice> _readDevice() async {
    final info = DeviceInfoPlugin();
    if (kIsWeb) {
      final browser = await info.webBrowserInfo;
      final ua = (browser.userAgent ?? '').toLowerCase();
      final platform = (browser.platform ?? '').toLowerCase();
      return PlaybackDevice(switch (ua) {
        _ when ua.contains('iphone') => 'iPhone',
        _
            when ua.contains('ipad') ||
                (platform.startsWith('mac') &&
                    (browser.maxTouchPoints ?? 0) > 1) =>
          'iPad',
        _ when ua.contains('android') => 'Android',
        _ when ua.contains('windows') || platform.startsWith('win') =>
          'Windows',
        _ when ua.contains('macintosh') || platform.startsWith('mac') => 'Mac',
        _ when ua.contains('linux') => 'Linux',
        _ => 'Web',
      });
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        final device = await info.androidInfo;
        final model = device.model.trim();
        final maker = device.manufacturer.trim();
        final modelLabel =
            maker.isEmpty || model.toLowerCase().startsWith(maker.toLowerCase())
            ? model
            : '$maker $model'.trim();
        final name = device.name.trim();
        return PlaybackDevice(
          'Android',
          name.isEmpty ||
                  name.toLowerCase() == 'android' ||
                  name.toLowerCase() == 'unknown'
              ? modelLabel
              : name,
        );
      case TargetPlatform.iOS:
        final device = await info.iosInfo;
        final platform = device.model.startsWith('iPad')
            ? 'iPad'
            : device.model.startsWith('iPhone')
            ? 'iPhone'
            : 'iOS';
        final name = device.name.trim();
        return PlaybackDevice(
          platform,
          name.isEmpty || name == platform ? device.modelName : name,
        );
      case TargetPlatform.macOS:
        return PlaybackDevice('Mac', (await info.macOsInfo).computerName);
      case TargetPlatform.windows:
        return PlaybackDevice('Windows', (await info.windowsInfo).computerName);
      case TargetPlatform.linux:
        return const PlaybackDevice('Linux');
      case TargetPlatform.fuchsia:
        return const PlaybackDevice('');
    }
  }
}
