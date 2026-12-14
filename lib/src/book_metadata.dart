/// 只解析明确的署名和有演播依据的标题后缀，原始书名仍用于服务端匹配。
class BookMetadata {
  const BookMetadata(this.title, this.author, this.narrator);

  static final _credit = RegExp(
    r'(?:^|[\n\r;；|｜丨，,。】])\s*【?(作者|原著|作家|演播者?|播讲者?|主播|播音|旁白|朗读者?)\s*(?:】\s*[:：]?|[:：])\s*([^\n\r，,。；;：:|｜丨【】《》（(]{1,64})(?=$|[\n\r，,。；;：:|｜丨【】《》（(])',
  );
  static final _original = RegExp(
    r'(?:^|[\n|｜丨【（])\s*(?:原著[：:]?\s*([\u3400-\u9fff]{2,10})|([\u3400-\u9fff]{2,10})原著)(?=[，,。；;|｜丨】）\s]|$)',
  );
  static final _bio = RegExp(r'【作者简介】\s*([\u3400-\u9fff]{2,10})[，,]');
  static final _shortName = RegExp(r'^[\u3400-\u9fff]{2,5}$');
  static final _han = RegExp(r'[\u3400-\u9fff]');
  static final _group = RegExp(r'[\s]*[&＆、+/]+[\s]*');
  static final _suffix = RegExp(r'^(.+?)\s*[-–—]\s*([^-–—]+)$');
  static final _edition = RegExp(r'^(.+?)\s*[（(]([^()（）]*)[)）]$');
  static final _separator = RegExp(r'[|｜丨︱]');
  static final _names = RegExp(
    r'^[\u3400-\u9fffA-Za-z0-9_·]{1,16}(?:、[\u3400-\u9fffA-Za-z0-9_·]{1,16})*$',
  );
  static final _roles = RegExp(r'^(?:演播者?|播讲者?|主播|播音|旁白)\s*[:：]\s*');
  static final _editionWords = RegExp(
    r'完结|全集|更新|尊享|会员|双播|多人剧|广播剧|有声书|系列|番外|结局|前传|后传|续集|终章|第.+[季卷部集章]|[季卷部册集篇版]$|^\d+$',
  );

  final String title, author, narrator;

  factory BookMetadata.parse(
    String title,
    String author,
    String narrator,
    String summary, {
    bool libraryTitle = false,
  }) {
    var name = title.trim();
    var writer = author.trim();
    var voice = narrator.trim();
    final source = '$summary\n$title';
    for (final m in _credit.allMatches(source)) {
      final value = m[2]!.trim();
      if (value.isEmpty) continue;
      if (const {'作者', '作家', '原著'}.contains(m[1])) {
        if (writer.isEmpty) writer = value;
      } else if (voice.isEmpty) {
        voice = value;
      }
    }

    if (writer.isEmpty) {
      final original = _original.firstMatch(source);
      writer =
          original?[1] ?? original?[2] ?? _bio.firstMatch(summary)?[1] ?? '';
    }
    final edition = _edition.firstMatch(name);
    final suffix = edition ?? _suffix.firstMatch(name);
    if (suffix != null) {
      final parts = suffix[2]!.split(_separator);
      final last = parts.last.trim();
      final people = last.replaceFirst(_roles, '').replaceAll(_group, '、');
      final names = people.split('、');
      final matchesVoice =
          voice.isNotEmpty &&
          (names.contains(voice) ||
              people == voice.replaceAll(_group, '、') ||
              (libraryTitle && people.length >= 2 && voice.endsWith(people)));
      // 本地目录常用「书名-演播」；远端候选不凭单个无标记的后缀猜人名。
      final localVoice =
          libraryTitle &&
          edition == null &&
          voice.isEmpty &&
          _han.hasMatch(suffix[1]!) &&
          !RegExp(r'[0-9]$').hasMatch(suffix[1]!.trim()) &&
          _shortName.hasMatch(people) &&
          people != writer;
      final groupVoice =
          names.length > 1 &&
          _han.hasMatch(people) &&
          (edition == null || parts.length > 1) &&
          voice.isEmpty;
      if (_names.hasMatch(people) &&
          !_editionWords.hasMatch(people) &&
          (matchesVoice || _roles.hasMatch(last) || localVoice || groupVoice)) {
        name = suffix[1]!.trim();
        if (voice.isEmpty ||
            (narrator.trim().isEmpty &&
                names.length > 1 &&
                names.contains(voice))) {
          voice = people;
        }
      }
    }
    return BookMetadata(name, writer, voice);
  }
}

String bookSummaryPreview(String summary) {
  final heading = RegExp(
    r'(?:^|\n|【)(?:内容简介|故事简介|作品简介|内容介绍|剧情简介)(?:】|[:：]|\r?\n)',
  ).firstMatch(summary);
  if (heading == null) return summary.trim();
  final body = summary.substring(heading.end).split('【').first.trim();
  return body.isEmpty ? summary.trim() : body;
}
