import 'package:material_ui/material_ui.dart';

import 'localization.dart';

class BookCredits extends StatelessWidget {
  const BookCredits({
    super.key,
    required this.author,
    required this.narrator,
    this.chapters,
    this.iconColor,
  });

  final String author;
  final String narrator;
  final int? chapters;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final compact = chapters == null;
    final tint =
        iconColor ??
        (theme.brightness == Brightness.dark
            ? const Color(0xff73d4ff)
            : const Color(0xff008acc));

    Widget item(IconData icon, String label, String value) {
      return Tooltip(
        message: '$label · $value',
        excludeFromSemantics: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: compact ? 15 : 17,
              color: tint,
              semanticLabel: label,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                value,
                maxLines: compact ? 1 : null,
                overflow: compact ? TextOverflow.ellipsis : null,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Wrap(
      alignment: compact ? WrapAlignment.start : WrapAlignment.center,
      spacing: 14,
      runSpacing: 6,
      children: [
        if (author.trim().isNotEmpty)
          item(Icons.person_rounded, context.croonText("作者"), author.trim()),
        if (narrator.trim().isNotEmpty)
          item(Icons.mic_rounded, context.croonText("演播"), narrator.trim()),
        if (chapters case final count?)
          item(
            Icons.queue_music_rounded,
            context.croonText("章节"),
            '$count ${context.croonText("章节")}',
          ),
      ],
    );
  }
}
