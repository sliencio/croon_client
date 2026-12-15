import 'package:croon_client/src/scroll_top_title.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('点标题把列表滚回顶部', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(title: ScrollTopTitle('列表', controller: controller)),
          body: ListView.builder(
            controller: controller,
            itemCount: 100,
            itemBuilder: (_, i) => SizedBox(height: 60, child: Text('$i')),
          ),
        ),
      ),
    );

    controller.jumpTo(1200);
    await tester.pump();
    expect(controller.offset, greaterThan(0));

    await tester.tap(find.text('列表'));
    await tester.pumpAndSettle();
    expect(controller.offset, 0);
  });
}
