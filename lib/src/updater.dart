import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Web 没有 dart:ffi，架构探测单独拆成条件导入。
import 'updater_abi_web.dart' if (dart.library.io) 'updater_abi_io.dart';

import 'package:crypto/crypto.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'desktop_window.dart';
import 'localization.dart';

enum UpdateTarget {
  android,
  windows,
  macOS,
  iOS,
  linux;

  bool get opensReleasePage => this == iOS || this == linux;
}

class ReleaseAsset {
  const ReleaseAsset({
    required this.name,
    required this.url,
    required this.size,
    this.digest,
  });

  final String name;
  final Uri url;
  final int size;
  final String? digest;
}

class UpdateInfo {
  const UpdateInfo({
    required this.version,
    required this.notes,
    required this.asset,
    required this.page,
  });

  final String version;
  final String notes;
  final ReleaseAsset? asset;
  final Uri page;
}

class _Probe {
  const _Probe(this.url, this.rate, this.bytes);

  final Uri url;

  /// 估算速度，单位 bytes/ms。
  final double rate;
  final int bytes;
}

/// 设置页和「关于」页共用的小红点状态：最近一次检查到的可用更新。
class UpdateNotice extends ChangeNotifier {
  UpdateNotice._();

  static final instance = UpdateNotice._();

  UpdateInfo? get info => _info;
  UpdateInfo? _info;
  bool get available => _info != null;

  bool get checking => _checking;
  bool _checking = false;

  Object? _error;
  Future<void>? _pending;

  /// 检查一次更新；同一时间只会有一个检查在进行。
  Future<void> refresh() =>
      _pending ??= _run().whenComplete(() => _pending = null);

  Future<void> _run() async {
    if (!Updater.supported) return;
    _checking = true;
    notifyListeners();
    try {
      _info = await check();
      _error = null;
    } catch (error) {
      _error = error;
      // 离线或 GitHub 不可达时保留上一次结果。
    } finally {
      _checking = false;
      notifyListeners();
    }
  }

  /// 测试里可以替换成固定结果。
  @visibleForTesting
  Future<UpdateInfo?> Function() check = Updater.check;
}

/// 客户端自更新：读取 GitHub Release、测速选线路（GitHub 直连 / gh-proxy）、
/// 下载安装包并交给系统安装。
class Updater {
  Updater._();

  static const repository = 'sliencio/croon_client';

  /// 国内访问 GitHub 很慢，Release 走这些加速前缀通常快得多。
  static const _mirrorPrefixes = [
    'https://v6.gh-proxy.org/',
    'https://gh-proxy.com/',
  ];
  static const _channel = MethodChannel('croon/updater');
  static const _probeBytes = 256 * 1024;
  static final http.Client _client = http.Client();
  static final Map<String, Uri> _endpoints = {};

  /// 最近一次选中的线路，界面用来展示“直连 / 加速”。
  static String? endpointLabel;

  static UpdateTarget? get target {
    if (kIsWeb) return null;
    switch (defaultTargetPlatform) {
      case TargetPlatform.iOS:
        return UpdateTarget.iOS;
      case TargetPlatform.linux:
        return UpdateTarget.linux;
      case TargetPlatform.android:
        return UpdateTarget.android;
      case TargetPlatform.windows:
        return UpdateTarget.windows;
      case TargetPlatform.macOS:
        return UpdateTarget.macOS;
      default:
        return null;
    }
  }

  static bool get supported => target != null;

  /// 东八区或中文环境视为国内：默认更信任加速线路。
  static bool get _likelyChina {
    final locale = PlatformDispatcher.instance.locale;
    return locale.languageCode == 'zh' ||
        DateTime.now().timeZoneOffset == const Duration(hours: 8);
  }

  static List<Uri> _candidates(Uri direct) => [
    direct,
    for (final prefix in _mirrorPrefixes)
      Uri.tryParse('$prefix${direct.toString()}'),
  ].whereType<Uri>().toList();

  /// 返回有更新时的信息；已是最新或该平台不支持时返回 null。
  static Future<UpdateInfo?> check() async {
    final platform = target;
    if (platform == null) return null;
    final package = await PackageInfo.fromPlatform();
    final release = await _release();
    if (release == null) throw const HttpException('GitHub Releases');
    return updateForRelease(release, platform, package.version);
  }

  static Future<UpdateInfo?> updateForRelease(
    Map<String, dynamic> release,
    UpdateTarget platform,
    String current,
  ) async {
    final tag = (release['tag_name'] ?? release['name'] ?? '').toString();
    final latest = _cleanVersion(tag);
    if (latest.isEmpty || !_newer(latest, current)) return null;
    final asset = platform.opensReleasePage
        ? null
        : await _pickAsset(release, platform);
    if (!platform.opensReleasePage && asset == null) return null;
    return UpdateInfo(
      version: latest,
      notes: (release['body'] ?? '').toString().trim(),
      asset: asset,
      page: Uri.parse(
        'https://github.com/$repository/releases/tag/${Uri.encodeComponent(tag)}',
      ),
    );
  }

  static Future<Map<String, dynamic>?> _release() async {
    final api = Uri.parse(
      'https://api.github.com/repos/$repository/releases/latest',
    );
    // Windows 安装包的校验值只从官方接口获取，文件仍可走加速线路。
    final sources = target == UpdateTarget.windows ? [api] : _candidates(api);
    for (final uri in sources) {
      try {
        final response = await _client
            .get(uri, headers: const {'Accept': 'application/vnd.github+json'})
            .timeout(const Duration(seconds: 8));
        if (response.statusCode != 200) continue;
        final decoded = jsonDecode(utf8.decode(response.bodyBytes));
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {
        // 换下一条线路继续尝试。
      }
    }
    return null;
  }

  static Future<ReleaseAsset?> _pickAsset(
    Map<String, dynamic> release,
    UpdateTarget platform,
  ) async {
    final rows = (release['assets'] as List? ?? []).whereType<Map>().map(
      (row) => Map<String, dynamic>.from(row),
    );
    final arch = await _arch(platform);
    ReleaseAsset? best;
    var bestScore = -1;
    for (final row in rows) {
      final name = (row['name'] ?? '').toString();
      final url = Uri.tryParse((row['browser_download_url'] ?? '').toString());
      if (name.isEmpty || url == null || !url.hasScheme) continue;
      final lower = name.toLowerCase();
      var score = _platformScore(lower, platform);
      if (score < 0) continue;
      score += _archScore(lower, arch);
      if (score <= bestScore) continue;
      bestScore = score;
      best = ReleaseAsset(
        name: name,
        url: url,
        size: (row['size'] as num?)?.toInt() ?? 0,
        digest: row['digest'] as String?,
      );
    }
    return best;
  }

  static int _platformScore(String name, UpdateTarget platform) {
    switch (platform) {
      case UpdateTarget.iOS:
      case UpdateTarget.linux:
        return -1;
      case UpdateTarget.android:
        return name.endsWith('.apk') ? 100 : -1;
      case UpdateTarget.windows:
        if (name == 'croon-setup-x64.exe') return 200;
        if (!name.contains('windows') && !name.contains('win64')) return -1;
        if (name.endsWith('.exe')) return 180;
        if (name.endsWith('.msi')) return 110;
        if (name.endsWith('.zip')) return 60;
        return -1;
      case UpdateTarget.macOS:
        if (name.contains('windows') || name == 'web.zip') return -1;
        if (name.endsWith('.dmg')) return 120;
        if (name.endsWith('.pkg')) return 110;
        if (name.endsWith('.zip')) return 60;
        return -1;
    }
  }

  static Future<String> _arch(UpdateTarget platform) async {
    if (platform == UpdateTarget.android) {
      try {
        final info = await DeviceInfoPlugin().androidInfo;
        for (final abi in info.supportedAbis.map(
          (value) => value.toLowerCase(),
        )) {
          if (abi.contains('arm64')) return 'arm64';
          if (abi.contains('armeabi') || abi.contains('arm')) return 'arm';
          if (abi.contains('x86_64')) return 'x86_64';
          if (abi.contains('x86')) return 'x86';
        }
      } catch (_) {
        // 取不到时按主流 ARM64 处理。
      }
      return 'arm64';
    }
    final abi = currentAbi();
    if (abi.contains('arm64')) return 'arm64';
    if (abi.contains('x64')) return 'x64';
    return '';
  }

  static int _archScore(String name, String arch) {
    if (arch.isEmpty) return 0;
    final arm64 = name.contains('arm64') || name.contains('aarch64');
    final x64 =
        name.contains('x64') ||
        name.contains('amd64') ||
        name.contains('x86_64');
    if (arch == 'arm64' && arm64) return 50;
    if (arch == 'x64' && x64) return 50;
    if (arch == 'arm' && (name.contains('armeabi') || name.contains('arm32'))) {
      return 50;
    }
    if (arch == 'x86_64' && x64) return 50;
    if (arch == 'x86' && name.contains('x86') && !x64) return 50;
    if (name.contains('universal')) return 30;
    return 0;
  }

  /// 实测直连与加速线路的下载速度，挑最快的一条；国内默认偏向加速。
  static Future<Uri> resolve(Uri direct) async {
    final key = direct.toString();
    final cached = _endpoints[key];
    if (cached != null) return cached;
    final probes = await Future.wait(_candidates(direct).map(_probe));
    _Probe? best;
    for (final probe in probes) {
      if (probe.bytes <= 0) continue;
      if (best == null || probe.rate > best.rate) best = probe;
    }
    final directProbe = probes.first;
    final usableMirror = best != null && best.url != direct ? best : null;
    final preferMirror =
        usableMirror != null &&
        (_likelyChina ||
            directProbe.bytes <= 0 ||
            usableMirror.rate > directProbe.rate);
    final chosen = preferMirror ? usableMirror : directProbe;
    _endpoints[key] = chosen.url;
    endpointLabel = chosen.url == direct ? "GitHub 直连" : "gh-proxy 加速";
    return chosen.url;
  }

  static Future<_Probe> _probe(Uri uri) async {
    final watch = Stopwatch()..start();
    try {
      final request = http.Request('GET', uri)
        ..headers['Range'] = 'bytes=0-${_probeBytes - 1}';
      final response = await _client
          .send(request)
          .timeout(const Duration(seconds: 6));
      if (response.statusCode >= 400) return _Probe(uri, 0, 0);
      var bytes = 0;
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 3),
      )) {
        bytes += chunk.length;
        if (bytes >= _probeBytes || watch.elapsedMilliseconds >= 6000) break;
      }
      watch.stop();
      final elapsed = watch.elapsedMilliseconds.clamp(1, 1 << 30);
      return _Probe(uri, bytes / elapsed, bytes >= 1024 ? bytes : 0);
    } catch (_) {
      return _Probe(uri, 0, 0);
    }
  }

  static Future<File> download(
    UpdateInfo info, {
    void Function(double progress)? onProgress,
  }) async {
    final asset = info.asset;
    if (asset == null) throw UnsupportedError('请前往发布页下载');
    final endpoint = await resolve(asset.url);
    if (asset.name.contains('/') ||
        asset.name.contains('\\') ||
        asset.name.contains(':')) {
      throw const FormatException('安装包文件名无效');
    }
    final directory = await (await getTemporaryDirectory()).createTemp(
      'croon-update-',
    );
    final file = File('${directory.path}/${asset.name}');
    final response = await _client
        .send(http.Request('GET', endpoint))
        .timeout(const Duration(seconds: 30));
    if (response.statusCode >= 400) {
      throw HttpException('HTTP ${response.statusCode}', uri: endpoint);
    }
    final total = response.contentLength ?? asset.size;
    final sink = file.openWrite();
    var received = 0;
    try {
      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) onProgress?.call(received / total);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    if (asset.size > 0 && received != asset.size) {
      throw const HttpException('下载文件大小不符');
    }
    onProgress?.call(1);
    return file;
  }

  /// macOS 交给 NSWorkspace，Windows 直接启动安装包，Android 通过原生 Intent 安装。
  static Future<void> install(File file, ReleaseAsset asset) async {
    switch (target) {
      case UpdateTarget.macOS:
        await _channel.invokeMethod<void>('openPath', {'path': file.path});
      case UpdateTarget.windows:
        final path = file.path.toLowerCase();
        if (path.endsWith('.exe') || path.endsWith('.msi')) {
          await verifyInstaller(file, asset);
        }
        if (path.endsWith('.msi')) {
          await Process.start('msiexec', [
            '/i',
            file.path,
          ], mode: ProcessStartMode.detached);
        } else if (path.endsWith('.zip')) {
          // 压缩包无法直接安装，打开所在目录让用户解压覆盖。
          await Process.start('explorer', [
            '/select,',
            file.path,
          ], mode: ProcessStartMode.detached);
        } else if (path.endsWith('.exe')) {
          await Process.start(file.path, [
            '/SILENT',
            '/NORESTART',
            '/CROONPID=$pid',
          ], mode: ProcessStartMode.detached);
          await DesktopWindow.instance.requestExit();
        }
      case UpdateTarget.android:
        await _channel.invokeMethod<void>('installApk', {'path': file.path});
      case UpdateTarget.iOS:
      case UpdateTarget.linux:
      case null:
        throw UnsupportedError('in-app update is not supported');
    }
  }

  static Future<void> verifyInstaller(File file, ReleaseAsset asset) async {
    final hash = await sha256.bind(file.openRead()).first;
    if (asset.digest != 'sha256:$hash') {
      throw const FormatException('安装包校验失败，请重新下载');
    }
  }

  /// 供测试使用：判断 release 标签是否比当前版本新。
  @visibleForTesting
  static bool isNewerVersion(String release, String current) =>
      _newer(_cleanVersion(release), current);

  static String _cleanVersion(String raw) {
    var value = raw.trim();
    if (value.startsWith('v') || value.startsWith('V')) {
      value = value.substring(1);
    }
    return RegExp(r'\d+(?:\.\d+)*').firstMatch(value)?.group(0) ?? '';
  }

  static bool _newer(String latest, String current) {
    final left = latest.split('.').map(int.tryParse).toList();
    final right = current.split('.').map(int.tryParse).toList();
    for (
      var i = 0;
      i < (left.length > right.length ? left.length : right.length);
      i++
    ) {
      final a = i < left.length ? left[i] ?? 0 : 0;
      final b = i < right.length ? right[i] ?? 0 : 0;
      if (a != b) return a > b;
    }
    return false;
  }
}

enum _Phase { checking, upToDate, available, downloading, downloaded, error }

/// “检查更新”对话框：探测线路、显示进度、下载完成后拉起安装。
class UpdateDialog extends StatefulWidget {
  const UpdateDialog({super.key, this.info});

  /// 已经检查到的更新；传入时不再重新请求 GitHub。
  final UpdateInfo? info;

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  _Phase _phase = _Phase.checking;
  UpdateInfo? _info;
  File? _file;
  String _current = '';
  double _progress = 0;
  bool _resolving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    try {
      final package = await PackageInfo.fromPlatform();
      if (mounted) setState(() => _current = package.version);
      final notice = UpdateNotice.instance;
      if (widget.info == null) {
        await notice.refresh();
        if (notice._error case final error?) throw error;
      }
      final info = widget.info ?? notice.info;
      if (!mounted) return;
      setState(() {
        _info = info;
        _phase = info == null ? _Phase.upToDate : _Phase.available;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.error;
        _error = '$error';
      });
    }
  }

  Future<void> _openRelease() async {
    final page = _info!.page;
    try {
      if (await launchUrl(page, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // 系统没有可用浏览器时一并提示。
    }
    if (!mounted) return;
    setState(() {
      _phase = _Phase.error;
      _error = croonText("打开失败：{0}", [page.toString()]);
    });
  }

  Future<void> _download() async {
    final info = _info;
    if (info == null) return;
    setState(() {
      _phase = _Phase.downloading;
      _resolving = true;
      _progress = 0;
      _error = null;
    });
    try {
      final file = await Updater.download(
        info,
        onProgress: (value) {
          if (!mounted) return;
          setState(() {
            _resolving = false;
            _progress = value;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _resolving = false;
        _file = file;
        _phase = _Phase.downloaded;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.error;
        _error = '$error';
      });
    }
  }

  Future<void> _install() async {
    final file = _file;
    if (file == null) return;
    try {
      await Updater.install(file, _info!.asset!);
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.error;
        _error = croonText("更新失败：{0}", ['$error']);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    return AlertDialog(
      title: Text(croonText("检查更新")),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(child: _body(info)),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(croonText("关闭")),
        ),
        if (_phase == _Phase.available)
          if (info?.asset == null)
            FilledButton(
              onPressed: _openRelease,
              child: Text(croonText("前往 GitHub 下载")),
            )
          else
            FilledButton(onPressed: _download, child: Text(croonText("开始下载"))),
        if (_phase == _Phase.downloaded)
          FilledButton(onPressed: _install, child: Text(croonText("安装更新"))),
        if (_phase == _Phase.error)
          FilledButton(onPressed: _run, child: Text(croonText("重试"))),
      ],
    );
  }

  Widget _body(UpdateInfo? info) {
    switch (_phase) {
      case _Phase.checking:
        return Row(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Text(croonText("正在检查更新…")),
          ],
        );
      case _Phase.upToDate:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(croonText("已是最新版本")),
            const SizedBox(height: 8),
            Text(
              croonText("当前版本：{0}", [_current]),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        );
      case _Phase.available:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(croonText("最新版本：{0}", [info?.version ?? ''])),
            const SizedBox(height: 4),
            Text(
              croonText("当前版本：{0}", [_current]),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if ((info?.notes ?? '').isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(croonText("更新说明")),
              const SizedBox(height: 4),
              Text(
                info!.notes,
                softWrap: true,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        );
      case _Phase.downloading:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_resolving ? croonText("正在测试下载线路…") : croonText("正在下载…")),
            const SizedBox(height: 10),
            LinearProgressIndicator(value: _resolving ? null : _progress),
            if (!_resolving) ...[
              const SizedBox(height: 6),
              Text(
                '${(_progress * 100).clamp(0, 100).toStringAsFixed(0)}%'
                '${Updater.endpointLabel == null ? '' : ' · ${Updater.endpointLabel}'}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        );
      case _Phase.downloaded:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(croonText("下载完成，准备安装。")),
            if (Updater.endpointLabel != null) ...[
              const SizedBox(height: 6),
              Text(
                Updater.endpointLabel!,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        );
      case _Phase.error:
        return Text(croonText("更新失败：{0}", [_error ?? '']));
    }
  }
}
