import 'package:croon_client/src/chapter_label.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('shortTitle keeps only the book name', () {
    expect(shortTitle('三体 第一部 地球往事 演播：某某'), '三体');
    expect(shortTitle('斗破苍穹-天蚕土豆_演播'), '斗破苍穹');
    expect(shortTitle('盗墓笔记|南派三叔'), '盗墓笔记');
    expect(shortTitle('《凡人修仙传》全集'), '凡人修仙传');
    expect(shortTitle('诡秘之主（完结）'), '诡秘之主');
    expect(shortTitle('  十日终焉  '), '十日终焉');
  });

  test('English titles keep their spaces, but still cut at dashes', () {
    expect(shortTitle('The Hobbit'), 'The Hobbit');
    expect(shortTitle('Dune - Unabridged'), 'Dune');
    expect(shortTitle('Foundation_Part 1'), 'Foundation');
  });

  test('titles that start with a separator are left whole', () {
    expect(shortTitle('-test'), '-test');
    expect(shortTitle('---'), '---');
  });
}
