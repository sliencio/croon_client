import 'package:material_ui/material_ui.dart';

/// 点一下页面标题，把对应的列表滚回顶部。
///
/// 长列表滚到很下面以后，页面上没有别的固定入口能回去，
/// 顶部的标题是最顺手的那个。
class ScrollTopTitle extends StatelessWidget {
  const ScrollTopTitle(
    this.text, {
    super.key,
    required this.controller,
    this.style,
  });

  final String text;
  final ScrollController? controller;
  final TextStyle? style;

  void _scrollToTop() {
    final scroll = controller;
    if (scroll == null || !scroll.hasClients) return;
    scroll.animateTo(
      0,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: _scrollToTop,
    child: Text(text, style: style),
  );
}
