part of '../main.dart';

/// The session whose playback the small desktop windows control.
final _activeClient = ValueNotifier<ClientState?>(null);
final _hostKey = GlobalKey();

class _DesktopWindowSettingsPage extends StatefulWidget {
  const _DesktopWindowSettingsPage();

  @override
  State<_DesktopWindowSettingsPage> createState() =>
      _DesktopWindowSettingsPageState();
}

class _DesktopWindowSettingsPageState
    extends State<_DesktopWindowSettingsPage> {
  final _window = DesktopWindow.instance;
  bool _saving = false;

  Future<void> _save(DesktopCloseBehavior? value) async {
    if (value == null || _saving || value == _window.closeBehavior) return;
    setState(() => _saving = true);
    try {
      await _window.setCloseBehavior(value);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.croonText("保存失败：{0}", [error]))),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _label(DesktopCloseBehavior value) =>
      context.croonText(switch (value) {
        DesktopCloseBehavior.ask => "每次询问",
        DesktopCloseBehavior.exit => "直接退出",
        DesktopCloseBehavior.minimize => "最小化到任务栏",
      });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.croonText("桌面窗口"))),
    body: _SettingsList(
      children: [
        _SettingsGroup(
          children: [
            ListTile(
              leading: const _SettingsIconBadge(Icons.close_rounded),
              title: Text(context.croonText("点击关闭按钮时")),
              trailing: ListenableBuilder(
                listenable: _window,
                builder: (context, _) => DropdownButtonHideUnderline(
                  child: DropdownButton<DesktopCloseBehavior>(
                    focusColor: Colors.transparent,
                    value: _window.closeBehavior,
                    onChanged: _saving ? null : _save,
                    items: [
                      for (final behavior in DesktopCloseBehavior.values)
                        DropdownMenuItem(
                          value: behavior,
                          child: Text(_label(behavior)),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            ListTile(
              leading: const _SettingsIconBadge(
                Icons.picture_in_picture_alt_outlined,
              ),
              title: Text(
                context.croonText("窗口模式"),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: () => _window.setMode(DesktopWindowMode.mini),
                      child: Text(context.croonText("小窗模式")),
                    ),
                    OutlinedButton(
                      onPressed: () => _window.setMode(DesktopWindowMode.micro),
                      child: Text(context.croonText("小小窗模式")),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton.icon(
            onPressed: _window.requestExit,
            icon: const Icon(Icons.logout_rounded),
            label: Text(context.croonText("退出 沐声")),
          ),
        ),
      ],
    ),
  );
}

/// Keeps the full UI mounted but hidden while the window is a small player,
/// and draws the small player on top.
class _DesktopWindowHost extends StatelessWidget {
  const _DesktopWindowHost({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final window = DesktopWindow.instance;
    if (!window.supported) return child;
    final surface = Theme.of(context).colorScheme.surface;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => window.updateSurface(surface),
    );
    return ListenableBuilder(
      listenable: window,
      builder: (context, _) {
        final compact = window.mode != DesktopWindowMode.normal;
        final size = window.normalSize;
        // The full UI keeps its last size, so shrinking the window neither
        // reflows it nor throws layout errors.
        final app = KeyedSubtree(
          key: _hostKey,
          child: compact
              ? OverflowBox(
                  minWidth: size.width,
                  maxWidth: size.width,
                  minHeight: size.height,
                  maxHeight: size.height,
                  alignment: Alignment.topLeft,
                  child: MediaQuery(
                    data: MediaQuery.of(context).copyWith(size: size),
                    child: child,
                  ),
                )
              : child,
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            Offstage(
              offstage: compact,
              child: TickerMode(enabled: !compact, child: app),
            ),
            if (compact) const Positioned.fill(child: _CompactPlayerOverlay()),
          ],
        );
      },
    );
  }
}

// The compact player sits outside the main Navigator. Its slider uses an
// OverlayPortal, so it needs its own Overlay even when seeking is disabled.
class _CompactPlayerOverlay extends StatefulWidget {
  const _CompactPlayerOverlay();

  @override
  State<_CompactPlayerOverlay> createState() => _CompactPlayerOverlayState();
}

class _CompactPlayerOverlayState extends State<_CompactPlayerOverlay> {
  late final _changes = Listenable.merge([
    DesktopWindow.instance,
    _activeClient,
  ]);
  late final _entry = OverlayEntry(
    builder: (context) => ListenableBuilder(
      listenable: _changes,
      builder: (context, _) => Material(
        color: Theme.of(context).colorScheme.surface,
        child: DesktopWindow.instance.isMicro
            ? MicroPlayerWindow(state: _activeClient.value)
            : SmallPlayerWindow(state: _activeClient.value),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Overlay(initialEntries: [_entry]);

  @override
  void dispose() {
    _entry.remove();
    _entry.dispose();
    super.dispose();
  }
}

ButtonStyle _compactButton() => IconButton.styleFrom(
  minimumSize: const Size(34, 34),
  padding: EdgeInsets.zero,
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  visualDensity: VisualDensity.compact,
);

/// Skip-previous / play / skip-next, shared by both small windows.
List<Widget> _transportButtons(
  BuildContext context,
  ClientState? s, {
  double size = 24,
  double gap = 8,
}) {
  final ready = s != null && s.currentTrack != null;
  final playing = s != null && (s.player.playing || s.waitingForPlayback);
  return [
    IconButton(
      style: _compactButton(),
      iconSize: size,
      icon: const Icon(Icons.skip_previous_rounded),
      onPressed: ready && s.trackIndex > 0
          ? () => s.startTrack(s.trackIndex - 1)
          : null,
    ),
    SizedBox(width: gap),
    IconButton.filled(
      style: _compactButton(),
      iconSize: size + 2,
      icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
      onPressed: ready ? s.togglePlayback : null,
    ),
    SizedBox(width: gap),
    IconButton(
      style: _compactButton(),
      iconSize: size,
      icon: const Icon(Icons.skip_next_rounded),
      onPressed: ready && s.trackIndex + 1 < s.tracks.length
          ? () => s.startTrack(s.trackIndex + 1)
          : null,
    ),
  ];
}

/// A drag handle with the window buttons, for the small player.
class _WindowBar extends StatelessWidget {
  const _WindowBar();

  @override
  Widget build(BuildContext context) {
    final window = DesktopWindow.instance;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => window.startDragging(),
      child: SizedBox(
        height: 30,
        child: Row(
          children: [
            const SizedBox(width: 12),
            Icon(
              Icons.graphic_eq,
              size: 16,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: 6),
            const Text(
              '沐声',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
            ),
            const Spacer(),
            IconButton(
              style: _compactButton(),
              iconSize: 16,
              icon: const Icon(Icons.crop_7_5_outlined),
              onPressed: () => window.setMode(DesktopWindowMode.micro),
            ),
            IconButton(
              style: _compactButton(),
              iconSize: 16,
              icon: const Icon(Icons.open_in_full_rounded),
              onPressed: () => window.setMode(DesktopWindowMode.normal),
            ),
            IconButton(
              style: _compactButton(),
              iconSize: 16,
              icon: const Icon(Icons.close_rounded),
              onPressed: window.close,
            ),
            const SizedBox(width: 4),
          ],
        ),
      ),
    );
  }
}

/// 小窗: cover, title, chapter, a seekable progress line and transport.
class SmallPlayerWindow extends StatelessWidget {
  const SmallPlayerWindow({super.key, required this.state});
  final ClientState? state;

  @override
  Widget build(BuildContext context) {
    final s = state;
    if (s == null) return const Column(children: [_WindowBar()]);
    return AnimatedBuilder(
      animation: s,
      builder: (context, _) {
        final work = s.currentWork;
        final music = work?.contentType == 'music';
        final title = work == null
            ? '沐声'
            : music
            ? s.currentTrack?.title ?? work.title
            : bookName(work);
        final subtitle = work == null
            ? ''
            : music
            ? work.author
            : s.currentChapterLabel(context);
        return Column(
          children: [
            const _WindowBar(),
            Expanded(
              child: Center(
                child: LayoutBuilder(
                  builder: (context, box) {
                    // The cover follows the window height, so the layout fills
                    // the window whatever size the system gives it.
                    final cover =
                        ((box.maxHeight.isFinite ? box.maxHeight : 126) - 14)
                            .clamp(56.0, 112.0)
                            .toDouble();
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          if (work != null)
                            WorkCover(
                              api: s.api,
                              work: work,
                              size: cover,
                              offline: s.offline,
                              trackCoverId: music ? s.musicCoverId : null,
                              coverHash: music ? s.musicCoverHash : null,
                            ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 16,
                                  ),
                                ),
                                if (subtitle.isNotEmpty)
                                  Text(
                                    subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: context.colors.onSurfaceVariant,
                                    ),
                                  ),
                                const SizedBox(height: 4),
                                _MiniSeek(state: s),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: _transportButtons(
                                    context,
                                    s,
                                    size: 26,
                                    gap: 20,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Elapsed time and a seek slider; the position is only written on release.
class _MiniSeek extends StatefulWidget {
  const _MiniSeek({required this.state});
  final ClientState state;

  @override
  State<_MiniSeek> createState() => _MiniSeekState();
}

class _MiniSeekState extends State<_MiniSeek> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    return StreamBuilder<Duration>(
      stream: s.player.positionStream,
      initialData: s.player.position,
      builder: (context, snapshot) {
        final total =
            (s.player.duration ??
                    Duration(milliseconds: s.currentTrack?.durationMs ?? 0))
                .inMilliseconds;
        final fraction = total > 0
            ? ((snapshot.data?.inMilliseconds ?? 0) / total).clamp(0.0, 1.0)
            : 0.0;
        final value = _drag ?? fraction;
        final style = TextStyle(
          fontSize: 11,
          color: context.colors.onSurfaceVariant,
        );
        return Row(
          children: [
            Text(
              formatDuration(Duration(milliseconds: (total * value).round())),
              style: style,
            ),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 5,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 10,
                  ),
                ),
                child: Slider(
                  value: value,
                  onChanged: total > 0
                      ? (next) => setState(() => _drag = next)
                      : null,
                  onChangeEnd: (next) async {
                    setState(() => _drag = null);
                    await s.seekTo(
                      Duration(milliseconds: (total * next).round()),
                    );
                    await s.saveProgress();
                  },
                ),
              ),
            ),
            Text(formatDuration(Duration(milliseconds: total)), style: style),
          ],
        );
      },
    );
  }
}

/// 小小窗: a progress ring with the chapter number, transport, expand, close.
class MicroPlayerWindow extends StatefulWidget {
  const MicroPlayerWindow({super.key, required this.state});
  final ClientState? state;

  @override
  State<MicroPlayerWindow> createState() => MicroPlayerWindowState();
}

class MicroPlayerWindowState extends State<MicroPlayerWindow> {
  /// Tap the ring to switch between "3" and "3/120".
  bool _showTotal = false;

  @override
  Widget build(BuildContext context) {
    final window = DesktopWindow.instance;
    final s = widget.state;
    return Stack(
      children: [
        // The empty space drags the window; buttons sit above this layer.
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onPanStart: (_) => window.startDragging(),
          ),
        ),
        Positioned.fill(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: s == null
                ? const SizedBox.shrink()
                : AnimatedBuilder(
                    animation: s,
                    builder: (context, _) => Row(
                      children: [
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => setState(() => _showTotal = !_showTotal),
                          child: _ChapterRing(state: s, showTotal: _showTotal),
                        ),
                        Expanded(
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: _transportButtons(
                              context,
                              s,
                              size: 24,
                              gap: 16,
                            ),
                          ),
                        ),
                        Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IconButton(
                              style: _compactButton(),
                              iconSize: 16,
                              icon: const Icon(Icons.open_in_full_rounded),
                              onPressed: () =>
                                  window.setMode(DesktopWindowMode.mini),
                            ),
                            IconButton(
                              style: _compactButton(),
                              iconSize: 16,
                              icon: const Icon(Icons.close_rounded),
                              onPressed: window.close,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ],
    );
  }
}

class _ChapterRing extends StatelessWidget {
  const _ChapterRing({required this.state, required this.showTotal});
  final ClientState state;
  final bool showTotal;

  @override
  Widget build(BuildContext context) {
    final track = state.currentTrack, work = state.currentWork;
    final music = work?.contentType == 'music';
    final number = track == null ? null : trackNumber(track, state.trackIndex);
    final total = work == null
        ? 0
        : (work.trackCount > 0 ? work.trackCount : state.tracks.length);
    final label = number == null
        ? '--'
        : showTotal && !music
        ? '$number/$total'
        : '$number';
    return SizedBox.square(
      dimension: 58,
      child: StreamBuilder<Duration>(
        stream: state.player.positionStream,
        initialData: state.player.position,
        builder: (context, snapshot) {
          final duration =
              (state.player.duration ??
                      Duration(milliseconds: track?.durationMs ?? 0))
                  .inMilliseconds;
          final value = duration > 0
              ? ((snapshot.data?.inMilliseconds ?? 0) / duration).clamp(
                  0.0,
                  1.0,
                )
              : 0.0;
          return Stack(
            alignment: Alignment.center,
            children: [
              SizedBox.expand(
                child: CircularProgressIndicator(
                  value: value,
                  strokeWidth: 4,
                  backgroundColor: context.colors.primary.withValues(
                    alpha: .15,
                  ),
                ),
              ),
              Text(
                label,
                style: TextStyle(
                  fontSize: label.length > 4 ? 10 : 14,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
