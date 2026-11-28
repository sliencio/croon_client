class ChapterSkips {
  const ChapterSkips({int intro = 0, int outro = 0})
    : intro = intro < 0 ? 0 : (intro > 9999 ? 9999 : intro),
      outro = outro < 0 ? 0 : (outro > 9999 ? 9999 : outro);

  final int intro, outro;

  bool _fits(Duration duration) => duration > Duration(seconds: intro + outro);

  Duration startAt(Duration resume, Duration duration) {
    final start = Duration(seconds: intro);
    return _fits(duration) && resume < start ? start : resume;
  }

  bool reachedOutro(Duration position, Duration duration) =>
      outro > 0 &&
      _fits(duration) &&
      position >= duration - Duration(seconds: outro);
}
