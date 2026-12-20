part of '../main.dart';

class _BookHeader extends StatelessWidget {
  const _BookHeader({
    required this.cover,
    required this.work,
    required this.actions,
  });

  final Widget cover, actions;
  final Work work;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      cover,
      const SizedBox(width: 24),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              work.displayTitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w600,
                height: 1.25,
              ),
            ),
            if (work.author.isNotEmpty || work.narrator.isNotEmpty) ...[
              const SizedBox(height: 9),
              BookCredits(author: work.author, narrator: work.narrator),
            ],
            const SizedBox(height: 18),
            actions,
          ],
        ),
      ),
    ],
  );
}

class _ChapterActions extends StatelessWidget {
  const _ChapterActions({
    required this.selectLabel,
    required this.select,
    required this.count,
    required this.mark,
    required this.download,
    required this.bulk,
  });

  final String selectLabel;
  final int count;
  final VoidCallback? select, mark, download;
  final Map<String, VoidCallback?> bulk;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    Widget action(
      String text,
      VoidCallback? onPressed, {
      bool accent = false,
    }) => TextButton(
      style: TextButton.styleFrom(
        foregroundColor: accent ? colors.primary : colors.onSurfaceVariant,
        textStyle: Theme.of(
          context,
        ).textTheme.labelLarge?.copyWith(fontSize: 13),
        padding: const EdgeInsets.symmetric(horizontal: 9),
        minimumSize: Size(0, _touchLayout ? 48 : 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: onPressed,
      child: Text(text),
    );
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      runSpacing: 4,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            action(selectLabel, select, accent: true),
            if (count > 0) ...[
              action(
                '${context.croonText("标记已读")} ($count)',
                mark,
                accent: true,
              ),
              if (download != null) action(context.croonText("下载所选"), download),
            ],
          ],
        ),
        Wrap(
          children: [
            for (final item in bulk.entries) action(item.key, item.value),
          ],
        ),
      ],
    );
  }
}

class _ChapterRow extends StatelessWidget {
  const _ChapterRow({
    required this.title,
    required this.current,
    required this.playing,
    required this.read,
    required this.selected,
    required this.checkbox,
    required this.durationMs,
    required this.cache,
    required this.onTap,
  });

  final String title;
  final bool current, playing, read, selected;
  final int durationMs;
  final Widget? checkbox, cache;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final accent = selected || current;
    final muted = colors.onSurfaceVariant;
    final highlight = selected || (current && checkbox == null);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: highlight
            ? null
            : Border(
                bottom: BorderSide(
                  width: .5,
                  color: colors.outlineVariant.withValues(alpha: .55),
                ),
              ),
      ),
      child: Material(
        color: highlight
            ? colors.primary.withValues(alpha: selected ? .13 : .08)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        clipBehavior: Clip.antiAlias,
        child: Semantics(
          selected: checkbox == null ? current : selected,
          child: InkWell(
            onTap: onTap,
            child: Row(
              children: [
                SizedBox(
                  width: 44,
                  child:
                      checkbox ??
                      (current || read
                          ? Icon(
                              current
                                  ? Icons.graphic_eq_rounded
                                  : Icons.check_rounded,
                              semanticLabel: context.croonText(
                                current ? (playing ? "正在播放" : "继续收听") : "已读",
                              ),
                              size: 18,
                              color: colors.primary,
                            )
                          : null),
                ),
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: _touchLayout ? 15 : 14,
                            fontWeight: accent
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: highlight
                                ? colors.primary
                                : read
                                ? muted
                                : colors.onSurface,
                          ),
                        ),
                      ),
                      if (current && checkbox != null) ...[
                        const SizedBox(width: 10),
                        Icon(
                          Icons.graphic_eq_rounded,
                          size: 16,
                          color: colors.primary,
                          semanticLabel: context.croonText(
                            playing ? "正在播放" : "继续收听",
                          ),
                        ),
                      ],
                      if (read && (checkbox != null || current)) ...[
                        const SizedBox(width: 10),
                        Icon(
                          Icons.check_rounded,
                          size: 15,
                          color: colors.primary,
                          semanticLabel: context.croonText("已读"),
                        ),
                      ],
                    ],
                  ),
                ),
                if (durationMs > 0)
                  Text(
                    formatDuration(Duration(milliseconds: durationMs)),
                    style: TextStyle(
                      fontSize: 12,
                      color: muted,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                if (cache != null) ...[
                  const SizedBox(width: 4),
                  IconButtonTheme(
                    data: IconButtonThemeData(
                      style: IconButton.styleFrom(
                        iconSize: 18,
                        foregroundColor: muted,
                      ),
                    ),
                    child: cache!,
                  ),
                ],
                if (cache == null) const SizedBox(width: 10),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
