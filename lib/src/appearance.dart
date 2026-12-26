part of '../main.dart';

const _appearanceKey = 'croon.appearance';
const _languageKey = 'croon.language';
bool get _touchLayout => switch (defaultTargetPlatform) {
  TargetPlatform.android ||
  TargetPlatform.iOS ||
  TargetPlatform.fuchsia => true,
  _ => false,
};

final _lightTheme = _croonTheme(Brightness.light);
final _darkTheme = _croonTheme(Brightness.dark);

ThemeData _croonTheme(Brightness brightness) {
  final colors = _croonColors(brightness);
  final windows = !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
  final theme = ThemeData(
    useMaterial3: true,
    colorScheme: colors,
    fontFamily: windows ? 'Segoe UI' : null,
    fontFamilyFallback: windows
        ? ['Microsoft YaHei UI', 'Microsoft YaHei']
        : null,
    scaffoldBackgroundColor: colors.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: colors.surface,
      foregroundColor: colors.onSurface,
      toolbarHeight: _touchLayout ? 56 : 48,
      scrolledUnderElevation: 0,
      titleTextStyle: TextStyle(
        fontSize: _touchLayout ? 18 : 16,
        fontWeight: FontWeight.w600,
        color: colors.onSurface,
      ),
      actionsIconTheme: IconThemeData(
        size: _touchLayout ? 24 : 19,
        color: colors.onSurfaceVariant,
      ),
    ),
  );

  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(9));
  return theme.copyWith(
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      side: BorderSide(
        color: colors.onSurfaceVariant.withValues(alpha: .6),
        width: 1.25,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(shape: shape),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: shape,
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(shape: shape),
    ),
  );
}

ColorScheme _croonColors(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  Color tone(int light, int night) => Color(dark ? night : light);
  return ColorScheme.fromSeed(
    seedColor: const Color(0xff168163),
    brightness: brightness,
    primary: tone(0xff107456, 0xff76daba),
    onPrimary: tone(0xffffffff, 0xff102d24),
    primaryContainer: tone(0xffd9f2e9, 0xff214339),
    onPrimaryContainer: tone(0xff12523e, 0xffb2edda),
    surface: tone(0xfffafafa, 0xff191a1d),
    onSurface: tone(0xff202227, 0xfff2f3f5),
    onSurfaceVariant: tone(0xff60646c, 0xffafb3bc),
    surfaceContainerLow: tone(0xffffffff, 0xff202125),
    surfaceContainer: tone(0xfff0f1f3, 0xff26282d),
    surfaceContainerHigh: tone(0xffe9eaed, 0xff303237),
    surfaceContainerHighest: tone(0xffe0e2e6, 0xff3b3d43),
    secondaryContainer: tone(0xffe5efec, 0xff283b36),
    onSecondaryContainer: tone(0xff1b4a3d, 0xffcbf4e6),
    outlineVariant: tone(0xffdedfe3, 0xff393b40),
  );
}

extension _CroonThemeColors on BuildContext {
  ColorScheme get colors => Theme.of(this).colorScheme;
}

class _SettingsList extends StatelessWidget {
  const _SettingsList({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final gutter = max(16.0, (constraints.maxWidth - 720) / 2);
      return ListView(
        padding: EdgeInsets.fromLTRB(gutter, 20, gutter, 12),
        children: children,
      );
    },
  );
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({this.title, required this.children});

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    const radius = BorderRadius.all(Radius.circular(14));
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title case final heading?)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 4, bottom: 8),
              child: Text(
                context.croonText(heading),
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: radius,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: dark ? 0.22 : 0.045),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Material(
              color: dark
                  ? colors.surfaceContainer
                  : colors.surfaceContainerLow,
              shape: RoundedRectangleBorder(
                borderRadius: radius,
                side: BorderSide(
                  color: colors.outlineVariant.withValues(
                    alpha: dark ? 0.6 : 0.75,
                  ),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (final (index, child) in children.indexed) ...[
                    if (index > 0)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(
                          start: 60,
                          end: 14,
                        ),
                        child: Divider(
                          height: 1,
                          thickness: 1,
                          color: colors.outlineVariant.withValues(alpha: 0.55),
                        ),
                      ),
                    child,
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    required this.icon,
    required this.title,
    this.subtitle,
    this.badge = false,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;

  /// 有可用更新时在右侧显示小红点。
  final bool badge;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 54),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(14, 9, 12, 9),
          child: Row(
            children: [
              _SettingsIconBadge(icon),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (subtitle case final description?) ...[
                      const SizedBox(height: 2),
                      Text(
                        description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: context.colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              if (badge) ...[
                Container(
                  key: const ValueKey('settings-update-dot'),
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: context.colors.error,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Icon(
                Icons.chevron_right_rounded,
                textDirection: Directionality.of(context),
                size: 18,
                color: context.colors.onSurfaceVariant.withValues(alpha: 0.75),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingsIconBadge extends StatelessWidget {
  const _SettingsIconBadge(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
    width: 34,
    height: 34,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: context.colors.primary.withValues(
        alpha: Theme.of(context).brightness == Brightness.dark ? 0.18 : 0.11,
      ),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Icon(icon, size: 19, color: context.colors.primary),
  );
}

class _PreferencesPage extends StatelessWidget {
  const _PreferencesPage();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.croonText("外观与语言"))),
    body: const _SettingsList(
      children: [
        _SettingsGroup(
          children: [
            Padding(padding: EdgeInsets.all(14), child: _LanguageSelector()),
            Padding(padding: EdgeInsets.all(14), child: _AppearanceSelector()),
          ],
        ),
      ],
    ),
  );
}

class _PlaybackPreferencesPage extends StatelessWidget {
  const _PlaybackPreferencesPage({
    required this.state,
    required this.enabled,
    required this.onChanged,
  });

  final ValueNotifier<Set<String>> enabled;
  final void Function(String type, bool enable) onChanged;

  final ClientState state;

  Future<void> _save(BuildContext context, int delay, int rewind) async {
    try {
      await state.setResumeRewind(delay, rewind);
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.croonText("保存失败：{0}", [error]))),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.croonText("播放偏好"))),
    body: ListenableBuilder(
      listenable: state,
      builder: (context, _) => _SettingsList(
        children: [
          ValueListenableBuilder(
            valueListenable: enabled,
            builder: (context, types, _) => _SettingsGroup(
              title: "内容类型",
              children: [
                for (final entry in _mediaLabels.entries)
                  SwitchListTile(
                    title: Text(context.croonText(entry.value)),
                    value: types.contains(entry.key),
                    onChanged: types.length == 1 && types.contains(entry.key)
                        ? null
                        : (value) => onChanged(entry.key, value),
                  ),
              ],
            ),
          ),
          _SettingsGroup(
            title: "有声书续播回退",
            children: [
              ListTile(
                title: Text(context.croonText("暂停达到")),
                trailing: _seconds(context, state.resumeAfterSeconds, [
                  15,
                  30,
                  60,
                  120,
                  300,
                ], (value) => _save(context, value, state.resumeRewindSeconds)),
              ),
              ListTile(
                title: Text(context.croonText("续播时回退")),
                trailing: _seconds(context, state.resumeRewindSeconds, [
                  0,
                  5,
                  10,
                  15,
                  20,
                  30,
                  60,
                ], (value) => _save(context, state.resumeAfterSeconds, value)),
              ),
            ],
          ),
          if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
            _SettingsGroup(
              children: [
                ListTile(
                  leading: const Icon(Icons.lock_outline_rounded),
                  title: Text(context.croonText("锁屏播放控制")),
                  subtitle: Text(context.croonText("允许播放通知在锁屏显示。若仍不可见，请检查系统的锁屏媒体控制设置。")),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _openPlaybackSettings(context),
                ),
              ],
            ),
        ],
      ),
    ),
  );

  Future<void> _openPlaybackSettings(BuildContext context) async {
    try {
      const channel = MethodChannel('croon/playback');
      final status = await channel.invokeMethod<String>('playbackStatus');
      if (!context.mounted) return;
      if (status != null && status.isNotEmpty) {
        var compatibility = await channel.invokeMethod<bool>(
          'lockScreenCompatibility',
        );
        if (!context.mounted) return;
        final open = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(context.croonText("锁屏播放控制")),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (compatibility != null)
                  StatefulBuilder(
                    builder: (context, update) => SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(context.croonText("锁屏兼容模式")),
                      subtitle: Text(context.croonText("锁屏时额外显示带播放按钮的普通通知，解锁后移除。")),
                      value: compatibility == true,
                      onChanged: (value) async {
                        final saved = await channel.invokeMethod<bool>(
                          'lockScreenCompatibility',
                          value,
                        );
                        if (context.mounted) update(() => compatibility = saved);
                      },
                    ),
                  ),
                SelectableText(status),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(context.croonText("取消")),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(context.croonText("设置")),
              ),
            ],
          ),
        );
        if (open != true) return;
      }
      if (await channel.invokeMethod<bool>('openNotificationSettings') == true) {
        return;
      }
    } on PlatformException {
      // 系统没有可用的设置页面时，提示用户手动进入。
    } on MissingPluginException {
      // 兼容尚未注册原生通道的旧安装。
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.croonText("请在系统设置中打开沐声的通知设置"))),
    );
  }

  Widget _seconds(
    BuildContext context,
    int current,
    List<int> choices,
    ValueChanged<int> change,
  ) => DropdownButtonHideUnderline(
    child: DropdownButton<int>(
      value: current,
      focusColor: Colors.transparent,
      onChanged: (value) {
        if (value != null) change(value);
      },
      items: [
        for (final seconds in ({...choices, current}.toList()..sort()))
          DropdownMenuItem(
            value: seconds,
            child: Text(
              context.croonText(seconds == 0 ? "关闭" : "{0} 秒", [seconds]),
            ),
          ),
      ],
    ),
  );
}

class _AppearanceScope extends InheritedWidget {
  const _AppearanceScope({
    required this.mode,
    required this.onChanged,
    required this.locale,
    required this.onLocaleChanged,
    required super.child,
  });

  final ThemeMode mode;
  final ValueChanged<ThemeMode> onChanged;
  final Locale? locale;
  final ValueChanged<Locale?> onLocaleChanged;

  static _AppearanceScope of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_AppearanceScope>()!;

  @override
  bool updateShouldNotify(_AppearanceScope oldWidget) =>
      mode != oldWidget.mode || locale != oldWidget.locale;
}

class _AppearanceSelector extends StatelessWidget {
  const _AppearanceSelector();

  @override
  Widget build(BuildContext context) {
    final appearance = _AppearanceScope.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const _SettingsIconBadge(Icons.palette_outlined),
            const SizedBox(width: 12),
            Text(
              context.croonText("外观"),
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ],
        ),
        const SizedBox(height: 6),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<ThemeMode>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: ThemeMode.dark,
                label: Text(context.croonText("深色")),
              ),
              ButtonSegment(
                value: ThemeMode.light,
                label: Text(context.croonText("浅色")),
              ),
              ButtonSegment(
                value: ThemeMode.system,
                label: Text(context.croonText("自动")),
                tooltip: context.croonText("跟随系统"),
              ),
            ],
            selected: {appearance.mode},
            onSelectionChanged: (selected) =>
                appearance.onChanged(selected.single),
          ),
        ),
      ],
    );
  }
}

class _LanguageSelector extends StatelessWidget {
  const _LanguageSelector();

  @override
  Widget build(BuildContext context) {
    final preferences = _AppearanceScope.of(context);
    final selected = preferences.locale?.toLanguageTag() ?? 'system';
    return DropdownButtonFormField<String>(
      key: ValueKey(selected),
      initialValue: selected,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: context.croonText("界面语言"),
        prefixIcon: const Padding(
          padding: EdgeInsetsDirectional.fromSTEB(8, 4, 8, 4),
          child: _SettingsIconBadge(Icons.language),
        ),
        border: const OutlineInputBorder(),
      ),
      items: [
        DropdownMenuItem(
          value: 'system',
          child: Text(context.croonText("跟随系统")),
        ),
        for (final entry in croonLanguageNames.entries)
          DropdownMenuItem(value: entry.key, child: Text(entry.value)),
      ],
      onChanged: (value) =>
          preferences.onLocaleChanged(croonLocaleForTag(value)),
    );
  }
}
