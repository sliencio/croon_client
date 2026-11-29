import 'package:flutter/widgets.dart';

import 'api.dart';
import 'client_state.dart';
import 'localization.dart';

/// The chapter number shown to people: the server ordinal when it has one,
/// otherwise the track's position in its list. File names are never shown.
int trackNumber(Track track, int index) =>
    track.ordinal > 0 ? track.ordinal : index + 1;

/// "第 3 集", or "第 3/120 集" when the total chapter count is known.
String chapterLabel(BuildContext context, int? number, [int total = 0]) =>
    formatChapterLabel(number, total: total, translate: context.croonText);

String formatChapterLabel(
  int? number, {
  int total = 0,
  CroonTranslator translate = croonText,
}) {
  if (number == null || number <= 0) return '';
  return translate("第 {0} 集", [total >= number ? '$number/$total' : number]);
}

/// Cuts a long audiobook title down to the book's own name: everything before
/// the first separator. Titles are often "书名 第一部 全集 演播：某某" or
/// "书名-作者_演播", where only the first part is the book.
///
/// Spaces and CJK punctuation only count as separators in titles that contain
/// CJK text, so English titles like "The Hobbit" stay whole.
String shortTitle(String title) {
  var text = title.trim();
  // 《书名》 → 书名
  final quoted = RegExp(r'^[《「『“"](.+?)[》」』”"]').firstMatch(text);
  if (quoted != null) return quoted[1]!.trim();
  final cjk = RegExp(
    r'[\u3400-\u9fff\u3040-\u30ff\uac00-\ud7af]',
  ).hasMatch(text);
  final separators = cjk
      ? RegExp(r'[\s\u3000\-_|｜–—~～、，,：:/／(（\[【《「]')
      : RegExp(r'[\-_|｜–—~/]');
  final cut = separators.firstMatch(text);
  if (cut != null && cut.start > 0) text = text.substring(0, cut.start);
  text = text.trim();
  return text.isEmpty ? title.trim() : text;
}

/// The name to show for a work: music keeps its full album name.
String bookName(Work work) =>
    work.contentType == 'music' ? work.title : shortTitle(work.title);

/// "书名 - 演播", leaving out the narrator when there is none.
String bookLine(Work work) => [
  bookName(work),
  work.narrator,
].where((v) => v.trim().isNotEmpty).join(' - ');

extension CurrentChapter on ClientState {
  /// "第 3/120 集" for the track being played, or '' when none is loaded.
  String currentChapterLabel(BuildContext context) {
    final track = currentTrack, work = currentWork;
    if (track == null || work == null) return '';
    return chapterLabel(
      context,
      trackNumber(track, trackIndex),
      work.trackCount > 0 ? work.trackCount : tracks.length,
    );
  }
}
