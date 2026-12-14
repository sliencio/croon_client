import 'package:croon_client/src/media_search.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('全拼、首字母和一处拼写偏差都能搜索中文', () {
    for (final q in [
      '七里香',
      'qlx',
      'Qi Li Xiang',
      'qilixiang',
      'qilixianh',
      'qilixang',
      'qiliixiang',
      'qilixaing',
      'qlz',
    ]) {
      expect(MediaSearch(q).matches('七里香'), isTrue, reason: q);
    }
    for (final q in ['qzz', 'xyz', 'qilixzzng']) {
      expect(MediaSearch(q).matches('七里香'), isFalse, reason: q);
    }
    expect(MediaSearch('jay').matches('Jay Chou'), isTrue);
    expect(MediaSearch('qlx').matches('01 七里香 - 周杰伦'), isTrue);
  });
}
