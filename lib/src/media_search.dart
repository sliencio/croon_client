import 'package:lpinyin/lpinyin.dart';

class MediaSearch {
  MediaSearch(String input) : query = input.trim().toLowerCase();
  final String query;
  late final String key = query.replaceAll(RegExp(r'\s+'), '');
  late final bool usePinyin = RegExp(r'^[a-z]{2,128}$').hasMatch(key);
  static final _other = RegExp('[^一-鿿]');
  static final _cache = <String, (String, String)>{};

  bool matches(String text) {
    if (query.isEmpty || text.toLowerCase().contains(query)) return true;
    if (!usePinyin) return false;
    final han = text.replaceAll(_other, '');
    if (han.isEmpty) return false;
    final (full, short) = _cache.putIfAbsent(han, () {
      final parts = PinyinHelper.getPinyinE(
        han,
      ).split(' ').where((s) => s.isNotEmpty);
      return (parts.join(), parts.map((s) => s[0]).join());
    });
    if (_cache.length > 2048) _cache.remove(_cache.keys.first);
    if (full.contains(key) || short.contains(key)) return true;
    // 和服务端一致，短码仅对完整的首字母串容错。
    if (key.length >= 3 && short.length >= 3 && _oneEdit(short, key)) {
      return true;
    }
    if (key.length < 5) return false;
    for (var i = 0; i + key.length - 1 <= full.length; i++) {
      for (
        var n = key.length - 1;
        n <= key.length + 1 && i + n <= full.length;
        n++
      ) {
        if (_oneEdit(full.substring(i, i + n), key)) return true;
      }
    }
    return false;
  }

  static bool _oneEdit(String a, String b) {
    if (a.length > b.length) return _oneEdit(b, a);
    if (b.length - a.length > 1) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] == b[i]) continue;
      if (a.length < b.length) return a.substring(i) == b.substring(i + 1);
      return a.substring(i + 1) == b.substring(i + 1) ||
          (i + 1 < a.length &&
              a[i] == b[i + 1] &&
              a[i + 1] == b[i] &&
              a.substring(i + 2) == b.substring(i + 2));
    }
    return true;
  }
}
