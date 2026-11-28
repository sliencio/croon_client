import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:croon_client/main.dart';
import 'package:croon_client/src/api.dart';
import 'package:croon_client/src/audio_cache.dart';
import 'package:croon_client/src/cache_storage.dart';
import 'package:croon_client/src/chapter_playback.dart';
import 'package:croon_client/src/client_state.dart';
import 'package:croon_client/src/localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Audio extends Fake implements AudioPlayer {
  final _states = StreamController<PlayerState>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final loaded = <String>[];

  @override
  var processingState = ProcessingState.idle;
  @override
  var playing = false;
  @override
  var position = Duration.zero;
  @override
  var speed = 1.0;
  @override
  Duration get duration => const Duration(minutes: 2);
  @override
  Stream<PlayerState> get playerStateStream => _states.stream;
  @override
  Stream<Duration> get positionStream => _positions.stream;
  @override
  Stream<PlaybackEvent> get playbackEventStream => const Stream.empty();

  void _publish(ProcessingState value) {
    processingState = value;
    _states.add(PlayerState(playing, value));
  }

  @override
  Future<Duration?> setUrl(
    String url, {
    Map<String, String>? headers,
    Duration? initialPosition,
    bool preload = true,
    dynamic tag,
  }) async {
    loaded.add(Uri.parse(url).path);
    position = initialPosition ?? Duration.zero;
    _publish(ProcessingState.ready);
    return duration;
  }

  @override
  Future<void> seek(Duration? value, {int? index}) async {
    position = value ?? Duration.zero;
    _positions.add(position);
  }

  @override
  Future<void> play() async {
    playing = true;
    _publish(ProcessingState.ready);
  }

  @override
  Future<void> stop() async {
    playing = false;
    _publish(ProcessingState.idle);
  }

  @override
  Future<void> pause() async {
    playing = false;
    _publish(processingState);
  }

  void end() {
    position = duration;
    _publish(ProcessingState.completed);
  }

  @override
  Future<void> dispose() async {
    await _states.close();
    await _positions.close();
  }
}

class _Network implements Connectivity {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => [
    ConnectivityResult.mobile,
  ];
  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      const Stream.empty();
}

class _Storage implements CacheStorage {
  final files = <String, String>{};
  final downloaded = <String>{};

  @override
  Future<String?> read(String name) async => files[name];
  @override
  Future<void> write(String name, String text) async => files[name] = text;
  @override
  Future<Uri?> locate(String name) async =>
      downloaded.contains(name) ? Uri.file('/tmp/$name') : null;
  @override
  Future<void> remove(String name) async => downloaded.remove(name);
  @override
  Future<int> download(
    String name,
    Stream<List<int>> bytes,
    int? expected,
  ) async {
    final count = await bytes.fold(0, (sum, chunk) => sum + chunk.length);
    downloaded.add(name);
    return count;
  }

  @override
  Future<int?> freeBytes() async => null;
  @override
  Future<void> cleanOrphans(Set<String> names) async {}
}

const _duration = Duration(minutes: 2);
final _tracks = [
  for (var i = 1; i <= 4; i++)
    Track.fromJson({
      'id': i,
      'title': '章节 $i',
      'ordinal': i,
      'duration_ms': _duration.inMilliseconds,
    }),
];

Work _work(String contentType, [int id = 1]) => Work.fromJson({
  'id': id,
  'source_id': 1,
  'title': '长标题的作品，用来检查窄屏下的布局',
  'author': '演播者',
  'content_type': contentType,
});

ClientState _state(
  _Audio audio, {
  CacheStorage? storage,
  List<Position>? saved,
}) {
  var revision = 0;
  final api =
      CroonApi(
          Uri.parse('https://player-test.invalid'),
          client: MockClient((request) async {
            if (request.method == 'PUT') {
              final data = jsonDecode(request.body) as Map<String, dynamic>;
              data['revision'] = ++revision;
              saved?.add(Position.fromJson(data));
              return http.Response(jsonEncode(data), 200);
            }
            return http.Response('{}', 200);
          }),
        )
        ..token = 'token'
        ..member = {'id': 1, 'handle': 'reader'};
  return ClientState(
    api,
    audioPlayer: audio,
    audioCache: AudioCache(
      api,
      openStorage: (_) async => storage,
      connectivity: _Network(),
      client: MockClient(
        (_) async => http.Response.bytes(
          [1, 2, 3],
          200,
          headers: {'content-type': 'audio/mpeg'},
        ),
      ),
    ),
  );
}

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 50 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue);
}

class _PlayerFixture extends StatefulWidget {
  const _PlayerFixture(this.state);
  final ClientState state;

  @override
  State<_PlayerFixture> createState() => _PlayerFixtureState();
}

class _PlayerFixtureState extends State<_PlayerFixture> {
  @override
  void dispose() {
    widget.state.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    locale: const Locale('zh'),
    supportedLocales: croonLocales,
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: PlayerPage(state: widget.state),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'skip settings preserve progress and leave very short tracks playable',
    () {
      const skips = ChapterSkips(intro: 20, outro: 10);
      const bookmark = Duration(seconds: 50);
      expect(
        skips.startAt(Duration.zero, _duration),
        const Duration(seconds: 20),
      );
      expect(skips.startAt(bookmark, _duration), bookmark);
      expect(
        skips.reachedOutro(const Duration(seconds: 110), _duration),
        isTrue,
      );
      expect(
        skips.reachedOutro(const Duration(seconds: 109), _duration),
        isFalse,
      );
      const short = Duration(seconds: 30);
      expect(skips.startAt(Duration.zero, short), Duration.zero);
      expect(skips.reachedOutro(short, short), isFalse);
    },
  );

  test(
    'chapter timer stops after counted completions including skipped outros',
    () async {
      final audio = _Audio();
      final saved = <Position>[];
      final state = _state(audio, saved: saved);
      final book = _work('audiobook');
      await state.setChapterSkips(
        book.id,
        const ChapterSkips(intro: 20, outro: 10),
      );
      await state.openWork(book, knownTracks: _tracks);
      expect(audio.position, const Duration(seconds: 20));

      state.setSleepTimer(const Duration(minutes: 30));
      state.setChapterSleepTimer(2);
      expect(state.sleepUntil, isNull);
      await state.startTrack(1);
      expect(state.sleepChapters, 2);

      await audio.seek(const Duration(seconds: 110));
      await _until(() => state.trackIndex == 2 && audio.playing);
      expect(state.sleepChapters, 1);
      audio.end();
      await _until(
        () => state.playbackEnded && saved.any((item) => item.trackId == 4),
      );
      expect(state.trackIndex, 2);
      expect(audio.playing, isFalse);
      expect(state.sleepChapters, isNull);
      expect(audio.loaded, hasLength(3));
      expect(saved.last.offsetMs, 0);

      await state.togglePlayback();
      expect(state.trackIndex, 3);
      expect(audio.position, const Duration(seconds: 20));
      expect(audio.playing, isTrue);
      await state.openWork(_work('audiobook', 2), knownTracks: _tracks);
      expect(audio.position, Duration.zero);
    },
  );

  testWidgets(
    'music controls fit on a narrow phone and beside the cover on a wide window',
    (tester) async {
      final state = _state(_Audio())
        ..currentWork = _work('music')
        ..tracks = _tracks
        ..trackIndex = 0
        ..musicCaption = '一行较长的歌曲演唱者及专辑名称';
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(320, 568));
      await tester.pumpWidget(_PlayerFixture(state));
      await tester.pumpAndSettle();

      final playButton = find.widgetWithIcon(
        IconButton,
        Icons.play_arrow_rounded,
      );
      expect(tester.widget<IconButton>(playButton).iconSize, 42);
      expect(tester.getSize(find.byType(WorkCover)).aspectRatio, 1);
      expect(tester.getRect(playButton).bottom, lessThan(568));
      expect(tester.takeException(), isNull);

      await tester.binding.setSurfaceSize(const Size(950, 460));
      await tester.pumpAndSettle();
      expect(
        tester.getCenter(playButton).dx,
        greaterThan(tester.getCenter(find.byType(WorkCover)).dx),
      );
      await tester.tap(find.text('歌词'));
      await tester.pumpAndSettle();
      expect(find.byType(LyricsView), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'audiobook tools move to the menu and downloads stay in the chapter list',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final state = _state(_Audio(), storage: _Storage())
        ..currentWork = _work('audiobook')
        ..tracks = _tracks
        ..trackIndex = 0;
      await tester.pumpWidget(_PlayerFixture(state));
      await tester.pumpAndSettle();

      expect(find.widgetWithIcon(IconButton, Icons.replay_30), findsOneWidget);
      expect(find.widgetWithIcon(IconButton, Icons.forward_30), findsOneWidget);
      expect(find.byTooltip('缓存音轨'), findsNothing);
      await tester.tap(find.text('章节目录'));
      await tester.pumpAndSettle();
      final chapter = find.widgetWithText(ListTile, '章节 2');
      await tester.tap(
        find.descendant(of: chapter, matching: find.byTooltip('缓存音轨')),
      );
      await tester.pumpAndSettle();
      expect(state.cache.contains(2), isTrue, reason: state.cache.error);
      expect(state.trackIndex, 0);
      Navigator.of(tester.element(chapter)).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      expect(find.text('收听历史'), findsOneWidget);
      expect(find.text('书签'), findsNothing);
      await tester.tap(find.text('跳过片头片尾'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).first, '15');
      await tester.enterText(find.byType(TextFormField).last, '25');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(state.chapterSkips.intro, 15);
      expect(state.chapterSkips.outro, 25);

      await tester.tap(find.text('定时关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('按章节'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('播完 2 章'));
      await tester.pumpAndSettle();
      expect(state.sleepChapters, 2);
      expect(find.text('还剩 2 章'), findsOneWidget);
    },
  );
}
