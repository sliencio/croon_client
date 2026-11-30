import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';

import 'harmonyos.dart';

class PlaybackDevice {
  const PlaybackDevice(this.platform, [this.name = '', this.clientType = '']);

  factory PlaybackDevice.fromJson(Map<String, dynamic> json) {
    final platform = json['platform'] as String? ?? '';
    final name = json['device_name'] as String? ?? '';
    final clientType = (json['client_type'] as String? ?? '')
        .trim()
        .toLowerCase();
    if ((clientType.isEmpty || clientType == 'vscode') &&
        name.trim().toLowerCase() == 'vs code') {
      return PlaybackDevice(platform, '', 'vscode');
    }
    return PlaybackDevice(platform, name, clientType);
  }

  final String platform, name, clientType;

  Map<String, String> toJson() => {
    if (platform.isNotEmpty) 'platform': platform,
    if (name.trim().isNotEmpty) 'device_name': name.trim(),
    if (clientType.isNotEmpty) 'client_type': clientType,
  };

  String get label {
    if (name.isEmpty) return platform;
    if (platform.isEmpty ||
        name.toLowerCase().startsWith(platform.toLowerCase())) {
      return name;
    }
    return '$platform · $name';
  }

  static final Future<PlaybackDevice> current = _detect().then(
    (device) => PlaybackDevice(device.platform, device.name, 'croon'),
  );

  static Future<PlaybackDevice> _detect() async {
    final fallback = kIsWeb
        ? 'Web'
        : switch (defaultTargetPlatform) {
            TargetPlatform.android => 'Android',
            TargetPlatform.iOS => 'iOS',
            TargetPlatform.macOS => 'Mac',
            TargetPlatform.windows => 'Windows',
            TargetPlatform.linux => 'Linux',
            _ => isHarmonyOS ? 'HarmonyOS' : '',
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

  static String _nameAndModel(String name, String model, String platform) {
    final label = name.trim();
    final hardware = model.trim();
    final normalized = label.toLowerCase();
    if (label.isEmpty ||
        normalized == 'unknown' ||
        normalized == platform.toLowerCase()) {
      return hardware;
    }
    if (hardware.isEmpty || normalized.contains(hardware.toLowerCase())) {
      return label;
    }
    return '$label ($hardware)';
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
    if (isHarmonyOS) {
      return PlaybackDevice(
        'HarmonyOS',
        await harmonyRuntime.invokeMethod<String>('deviceModel') ?? '',
      );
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
          _nameAndModel(name, modelLabel, 'Android'),
        );
      case TargetPlatform.iOS:
        final device = await info.iosInfo;
        final platform = device.model.toLowerCase().contains('ipad')
            ? 'iPad'
            : device.model.toLowerCase().contains('iphone')
            ? 'iPhone'
            : 'iOS';
        final name = device.name.trim();
        return PlaybackDevice(
          platform,
          _nameAndModel(name, device.modelName, platform),
        );
      case TargetPlatform.macOS:
        final device = await info.macOsInfo;
        return PlaybackDevice(
          'Mac',
          _nameAndModel(device.computerName, device.modelName, 'Mac'),
        );
      case TargetPlatform.windows:
        return PlaybackDevice('Windows', (await info.windowsInfo).computerName);
      case TargetPlatform.linux:
        return const PlaybackDevice('Linux');
      default:
        return const PlaybackDevice('');
    }
  }
}
