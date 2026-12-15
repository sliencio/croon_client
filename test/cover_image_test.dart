import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:croon_client/main.dart';
import 'package:croon_client/src/api.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('a visible song cover replaces its placeholder after download', (
    tester,
  ) async {
    final support = Directory.systemTemp.createTempSync('croon-cover-test-');
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      pathProvider,
      (call) async => support.path,
    );
    addTearDown(() {
      messenger.setMockMethodCallHandler(pathProvider, null);
      support.deleteSync(recursive: true);
    });
    final api = CroonApi(Uri.parse('https://cover-test.invalid'))
      ..token = 'test';
    addTearDown(api.close);
    final requested = Completer<void>();
    final response = Completer<http.Response>();
    var count = 0;
    await tester.runAsync(
      () => http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ListTile(
                  leading: WorkCover(
                    api: api,
                    work: Song.fromJson({'id': 7, 'work_id': 2}).albumWork,
                    size: 38,
                    trackCoverId: 7,
                    coverHash: 'test-cover',
                  ),
                  title: const Text('Song'),
                ),
              ),
            ),
          );
          final requestDeadline = DateTime.now().add(
            const Duration(seconds: 3),
          );
          while (!requested.isCompleted &&
              DateTime.now().isBefore(requestDeadline)) {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(requested.isCompleted, isTrue);
          expect(find.byIcon(Icons.music_note), findsOneWidget);
          expect(find.text('Song'), findsOneWidget);

          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder).drawColor(const Color(0xff197b62), BlendMode.src);
          final picture = recorder.endRecording();
          final image = picture.toImageSync(7, 9);
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          picture.dispose();
          response.complete(
            http.Response.bytes(png!.buffer.asUint8List(), 200),
          );
          final index = File('${support.path}/cover-cache/index.json');
          final deadline = DateTime.now().add(const Duration(seconds: 3));
          while (DateTime.now().isBefore(deadline)) {
            await tester.pump();
            if (find.byIcon(Icons.music_note).evaluate().isEmpty &&
                index.readAsStringSync().contains('test-cover')) {
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(find.byIcon(Icons.music_note), findsNothing);
          final cover = find.descendant(
            of: find.byType(WorkCover),
            matching: find.byType(RawImage),
          );
          expect(tester.widget<RawImage>(cover).image, isNotNull);
          final imageWidget = tester.widget<Image>(find.byType(Image));
          expect(
            (imageWidget.image as ResizeImage).imageProvider,
            isA<MemoryImage>(),
          );
          expect(count, 1);
          await tester.pumpWidget(const SizedBox.shrink());
        },
        () => MockClient((request) {
          expect(request.url.path, '/tracks/7/cover');
          count++;
          requested.complete();
          return response.future;
        }),
      ),
    );
  });
}
