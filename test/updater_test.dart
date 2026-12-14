import 'package:croon_client/src/updater.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('release 标签比当前版本新时才提示更新', () {
    expect(Updater.isNewerVersion('v0.2.5', '0.2.4'), isTrue);
    expect(Updater.isNewerVersion('0.2.4', '0.2.4'), isFalse);
    expect(Updater.isNewerVersion('0.3', '0.2.9'), isTrue);
    expect(Updater.isNewerVersion('1.0', '1.0.0'), isFalse);
    expect(Updater.isNewerVersion('v1.2.10', '1.2.9'), isTrue);
    expect(Updater.isNewerVersion('release-0.10.0', '0.9.0'), isTrue);
  });
}
