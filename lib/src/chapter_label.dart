import 'package:flutter/widgets.dart';

import 'api.dart';
import 'client_state.dart';
import 'localization.dart';

/// The chapter number shown to people: the server ordinal when it has one,
/// otherwise the track's position in its list. File names are never shown.
int trackNumber(Track track, int index) =>
    track.ordinal > 0 ? track.ordinal : index + 1;

/// "第 3 集", or "第 3/120 集" when the total chapter count is known.
String chapterLabel(BuildContext context, int? number, [int total = 0]) {
  if (number == null || number <= 0) return '';
  return context.croonText("第 {0} 集", [
    total >= number ? '$number/$total' : number,
  ]);
}

/// "书名 - 演播", leaving out the narrator when there is none.
String bookLine(Work work) =>
    [work.title, work.narrator].where((v) => v.trim().isNotEmpty).join(' - ');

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
