part of '../main.dart';

const _appearanceKey = 'croon.appearance';
const _languageKey = 'croon.language';
final _lightTheme = _croonTheme(Brightness.light);
final _darkTheme = _croonTheme(Brightness.dark);

ThemeData _croonTheme(Brightness brightness) {
  final light = brightness == Brightness.light;
  final colors = ColorScheme.fromSeed(
    seedColor: const Color(0xff386957),
    brightness: brightness,
    primary: light ? const Color(0xff386957) : null,
    surface: light ? const Color(0xfff6f6f0) : null,
    onSurface: light ? const Color(0xff243a32) : null,
    onSurfaceVariant: light ? const Color(0xff52665b) : null,
    surfaceContainerLow: light ? Colors.white : null,
    secondaryContainer: light ? const Color(0xffe5ede5) : null,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: colors,
    scaffoldBackgroundColor: colors.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: colors.surface,
      foregroundColor: colors.onSurface,
    ),
  );
}

extension _CroonThemeColors on BuildContext {
  ColorScheme get colors => Theme.of(this).colorScheme;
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
        Text(
          context.croonText("外观"),
          style: Theme.of(context).textTheme.titleSmall,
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
        prefixIcon: const Icon(Icons.language),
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
