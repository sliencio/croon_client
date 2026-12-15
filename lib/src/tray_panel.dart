part of '../main.dart';

/// 托盘面板入口：由 runner 里的独立小窗口用 `tray-panel` 参数启动。
void runTrayPanel() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const TrayPanelApp());
}

class TrayPanelApp extends StatefulWidget {
  const TrayPanelApp({super.key});

  @override
  State<TrayPanelApp> createState() => _TrayPanelAppState();
}

class _TrayPanelAppState extends State<TrayPanelApp> {
  static const _channel = MethodChannel('croon/tray_panel');

  bool _playing = false;
  bool _dark = true;
  bool _favorite = false;
  bool _canFavorite = false;
  double _volume = 1;
  String _title = '';
  String _subtitle = '';
  String _showLabel = '显示主界面';
  String _quitLabel = '退出 Croon';

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'state' || call.arguments is! Map) return null;
      final state = (call.arguments as Map).cast<Object?, Object?>();
      if (!mounted) return null;
      setState(() {
        _playing = state['playing'] == true;
        _dark = state['dark'] != false;
        _favorite = state['favorite'] == true;
        _canFavorite = state['canFavorite'] == true;
        _volume = ((state['volume'] as num?) ?? 1).toDouble().clamp(0, 1);
        _title = state['title']?.toString() ?? '';
        _subtitle = state['subtitle']?.toString() ?? '';
        final show = state['showLabel']?.toString();
        final quit = state['quitLabel']?.toString();
        if (show != null && show.isNotEmpty) _showLabel = show;
        if (quit != null && quit.isNotEmpty) _quitLabel = quit;
      });
      return null;
    });
    unawaited(_channel.invokeMethod<void>('ready'));
  }

  void _send(String method, [Object? arguments]) {
    unawaited(
      _channel.invokeMethod<void>(method, arguments).catchError((Object _) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = _croonTheme(_dark ? Brightness.dark : Brightness.light);
    final colors = theme.colorScheme;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: Material(
        color: colors.surfaceContainerHigh,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _title.isEmpty ? '沐声' : _title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        SizedBox(
                          height: 16,
                          child: _subtitle.isEmpty
                              ? null
                              : Text(
                                  _subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                        ),
                      ],
                    ),
                  ),
                  if (_canFavorite)
                    IconButton(
                      tooltip: '',
                      visualDensity: VisualDensity.compact,
                      iconSize: 20,
                      color: _favorite
                          ? colors.primary
                          : colors.onSurfaceVariant,
                      icon: Icon(
                        _favorite
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                      ),
                      onPressed: () => _send('favorite'),
                    ),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _control(
                    icon: Icons.skip_previous_rounded,
                    action: 'prev',
                    color: colors.onSurface,
                    size: 24,
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: IconButton.filled(
                      tooltip: '',
                      iconSize: 26,
                      style: IconButton.styleFrom(
                        backgroundColor: colors.primary,
                        foregroundColor: colors.onPrimary,
                        minimumSize: const Size(44, 44),
                      ),
                      icon: Icon(
                        _playing
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                      ),
                      onPressed: () => _send('toggle'),
                    ),
                  ),
                  _control(
                    icon: Icons.skip_next_rounded,
                    action: 'next',
                    color: colors.onSurface,
                    size: 24,
                  ),
                ],
              ),
              SizedBox(
                height: 40,
                child: Row(
                  children: [
                    Icon(
                      _volume <= 0
                          ? Icons.volume_off_rounded
                          : _volume < .5
                          ? Icons.volume_down_rounded
                          : Icons.volume_up_rounded,
                      size: 18,
                      color: colors.onSurfaceVariant,
                    ),
                    Expanded(
                      child: Slider(
                        value: _volume,
                        onChanged: (value) {
                          setState(() => _volume = value);
                          _send('volume', value);
                        },
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: colors.outlineVariant),
              _actionRow(
                colors,
                Icons.open_in_full_rounded,
                _showLabel,
                'showMain',
              ),
              _actionRow(
                colors,
                Icons.power_settings_new_rounded,
                _quitLabel,
                'quit',
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _control({
    required IconData icon,
    required String action,
    required Color color,
    required double size,
  }) => IconButton(
    tooltip: '',
    iconSize: size,
    color: color,
    visualDensity: VisualDensity.compact,
    icon: Icon(icon),
    onPressed: () => _send(action),
  );

  Widget _actionRow(
    ColorScheme colors,
    IconData icon,
    String label,
    String action,
  ) => InkWell(
    onTap: () => _send(action),
    borderRadius: BorderRadius.circular(8),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
      child: Row(
        children: [
          Icon(icon, size: 17, color: colors.onSurfaceVariant),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: colors.onSurface),
            ),
          ),
        ],
      ),
    ),
  );
}
