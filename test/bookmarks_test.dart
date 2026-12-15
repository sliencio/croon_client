import 'dart:convert';

import 'package:croon_client/main.dart';
import 'package:croon_client/src/api.dart';
import 'package:croon_client/src/client_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('书签总览只请求加过书签的作品', (tester) async {
    final requests = <Uri>[];
    final api =
        CroonApi(
            Uri.parse('https://bookmarks-test.invalid'),
            client: MockClient((request) async {
              requests.add(request.url);
              return http.Response(
                jsonEncode({'works': <Object>[], 'total': 0}),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }),
          )
          ..token = 'token'
          ..member = {'id': 1, 'handle': 'reader'};
    final state = ClientState(api);
    addTearDown(api.close);

    await tester.pumpWidget(
      MaterialApp(home: BookmarksPage(state: state)),
    );
    await tester.pumpAndSettle();

    final list = requests.where((url) => url.path.endsWith('/works')).toList();
    expect(list, isNotEmpty);
    expect(list.first.queryParameters['bookmarked'], '1');
    expect(list.first.queryParameters['content_type'], 'audiobook');

    await tester.pumpWidget(const SizedBox.shrink());
    state.dispose();
    api.close();
  });
}
