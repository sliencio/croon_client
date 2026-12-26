import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:croon_client/main.dart';
import 'package:croon_client/src/api.dart';
import 'package:croon_client/src/audio_cache.dart';
import 'package:croon_client/src/cache_storage.dart';
import 'package:croon_client/src/chapter_label.dart';
import 'package:croon_client/src/chapter_playback.dart';
import 'package:croon_client/src/client_state.dart';
import 'package:croon_client/src/desktop_window.dart';
import 'package:croon_client/src/localization.dart';
import 'package:croon_client/src/media_controls.dart';
import 'package:croon_client/src/playback_device.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Audio extends Fake implements AudioPlayer {
  final _states = StreamController<PlayerState>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final loaded = <String>[];
  final loadedHeaders = <Map<String, String>?>[];
  bool rejectRemote = false;
  bool rejectDirectFormat = false;
  bool rejectStrmUpstream = false;
  Completer<void>? sourceLoading;
  int stops = 0;

  @override
  var processingState = ProcessingState.idle;
  @override
  var playing = false;
  @override
  var position = Duration.zero;
  @override
  var speed = 1.0;
  final _speedChanges = StreamController<double>.broadcast();
  @override
  Stream<double> get speedStream => _speedChanges.stream;

  void resetWindowsSpeed() {
    speed = 1;
    _speedChanges.add(speed);
  }
  @override
  var volume = 1.0;
  @override
  Duration get duration => const Duration(minutes: 2);
  @override
  Duration get bufferedPosition => position;
  @override
  Stream<PlayerState> get playerStateStream => _states.stream;
  @override
  Stream<PlayerEvent> get playerEventStream =>
      _positions.stream.map((_) => PlayerEvent(playing: playing));
  @override
  Stream<PlayerException> get errorStream => const Stream.empty();

  @override
  Future<void> setVolume(double value) async => volume = value;

  @override
  Future<void> setSpeed(double value) async {
    speed = value;
    speeds.add(value);
    _speedChanges.add(value);
  }

  final speeds = <double>[];

  void _publish(ProcessingState value) {
    processingState = value;
    _states.add(PlayerState(playing, value));
    _positions.add(position);
  }

  @override
  Future<Duration?> setUrl(
    String url, {
    Map<String, String>? headers,
    Duration? initialPosition,
    bool preload = true,
    dynamic tag,
  }) async {
    if (rejectRemote) throw StateError('模拟远端音源不可用');
    final uri = Uri.parse(url);
    loaded.add(uri.path);
    loadedHeaders.add(headers);
    if ((rejectDirectFormat && uri.path.endsWith('/audio')) ||
        (rejectStrmUpstream && uri.host == 'media.example.test')) {
      throw PlayerException(-11828, 'Unsupported audio format', null);
    }
    await sourceLoading?.future;
    position = initialPosition ?? Duration.zero;
    _publish(ProcessingState.ready);
    return duration;
  }

  @override
  Future<Duration?> setFilePath(
    String filePath, {
    Duration? initialPosition,
    bool preload = true,
    dynamic tag,
  }) async {
    loaded.add(filePath);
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
    stops++;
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
    await _speedChanges.close();
  }
}

class _Network implements Connectivity {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => [
    ConnectivityResult.wifi,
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
  _Audio? podcastAudio,
  List<Position>? saved,
  Future<void> Function(Position)? beforeSave,
  FutureOr<Map<String, dynamic>> Function(Uri)? payload,
}) {
  var revision = 0;
  final api =
      CroonApi(
          Uri.parse('https://player-test.invalid'),
          client: MockClient((request) async {
            if (request.method == 'PUT' &&
                request.url.path.endsWith('/position')) {
              final data = jsonDecode(request.body) as Map<String, dynamic>;
              await beforeSave?.call(Position.fromJson(data));
              data['revision'] = ++revision;
              saved?.add(Position.fromJson(data));
              return http.Response(jsonEncode(data), 200);
            }
            return http.Response(
              jsonEncode(await payload?.call(request.url) ?? {}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }),
        )
        ..token = 'token'
        ..serverId = payload == null ? null : 'instance'
        ..member = {'id': 1, 'handle': 'reader'};
  return ClientState(
    api,
    audioPlayer: audio,
    createPodcastPlayer: podcastAudio == null ? null : () => podcastAudio,
    podcastAudioCache: podcastAudio == null
        ? null
        : AudioCache(
            api,
            podcasts: true,
            openStorage: (_) async => _Storage(),
            connectivity: _Network(),
            client: MockClient((_) async => http.Response('', 404)),
          ),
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

// material_ui 有自己的 Tooltip 实现，而 flutter_test 的 find.byTooltip 仍只识别
// package:flutter/material.dart 里那份旧实现；仅在 excludeFromSemantics 为 false 时
// 才能通过 RawTooltip 的语义匹配到。作者/演播的提示设了 excludeFromSemantics，
// 所以这里直接按消息文本匹配 material_ui 的 Tooltip。
Finder byTooltipMessage(String message) => find.byWidgetPredicate(
  (widget) => widget is Tooltip && widget.message == message,
  description: 'tooltip "$message"',
);

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 50 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue);
}

class _PlayerFixture extends StatefulWidget {
  const _PlayerFixture(this.state, {this.showStats = false});
  final ClientState state;
  final bool showStats;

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
    home: widget.showStats
        ? StatsPage(state: widget.state)
        : PlayerPage(state: widget.state),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // 首次读取设备信息会缓存 Future，避免它绑定到某个 widget 测试的虚拟时钟。
  setUpAll(() async {
    await PlaybackDevice.current;
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> flushProgress(WidgetTester tester) async {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }

  testWidgets('熄屏停止界面进度事件，后台每30秒保存，恢复后位置立即跟上', (tester) async {
    final audio = _Audio();
    final saved = <Position>[];
    final state = _state(audio, saved: saved);
    final visible = <Duration>[];
    final listener = state.positions.listen(visible.add);
    await state.openWork(_work('audiobook'), knownTracks: _tracks);
    await tester.pump();
    audio.position = const Duration(seconds: 4);
    await tester.pump(const Duration(milliseconds: 200));
    expect(visible.last, audio.position);
    visible.clear();
    saved.clear();

    state.setBackground(true);
    state.setBackground(true);
    await flushProgress(tester);
    expect(saved, hasLength(1));
    expect(state.cache.reportDownloadProgress, isFalse);
    await audio.seek(const Duration(seconds: 21));
    await tester.pump(const Duration(seconds: 15));
    expect(saved, hasLength(1));
    await tester.pump(const Duration(seconds: 15));
    await flushProgress(tester);
    expect(saved, hasLength(2));
    expect(saved.last.offsetMs, 21000);
    expect(visible, isEmpty);

    state.setBackground(false);
    await tester.pump();
    expect(visible.last, audio.position);
    expect(state.cache.reportDownloadProgress, isTrue);
    unawaited(listener.cancel());
    state.dispose();
  });

  testWidgets('后台倍速播放按片尾时间切章，不依赖界面进度刷新', (tester) async {
    final audio = _Audio();
    final state = _state(audio);
    final book = _work('audiobook');
    await state.openWork(book, knownTracks: _tracks);
    await state.setChapterSkips(book.id, const ChapterSkips(outro: 10));
    await state.setBookSpeed(2);
    state.setBackground(true);
    await audio.seek(const Duration(seconds: 109));
    await tester.pump();
    expect(state.trackIndex, 0);
    audio.position = const Duration(seconds: 110);
    await tester.pump(const Duration(milliseconds: 500));
    await flushProgress(tester);
    await flushProgress(tester);
    expect(state.trackIndex, 1);
    expect(audio.playing, isTrue);
    state.dispose();
  });

  test('普通界面通知不重复推送媒体状态，暂停仍立即生效', () async {
    final state = _state(_Audio());
    final handler = CroonMediaHandler()..attach(state);
    addTearDown(state.dispose);
    addTearDown(() => handler.detach(state));
    await state.openWork(_work('audiobook'), knownTracks: _tracks);
    final last = handler.playbackState.value;
    state.setChapterSleepTimer(2);
    expect(handler.playbackState.value, same(last));
    await handler.pause();
    expect(handler.playbackState.value.playing, isFalse);
  });

  testWidgets('播放偏好至少保留一项，单项隐藏下拉并记住选择', (tester) async {
    Future<void> start() async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: croonLocales,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: ClientShell(
            state: _state(_Audio(), payload: (_) => {}),
            onSwitchAccount: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Finder nav(String label) => find.descendant(
      of: find.byType(NavigationBar),
      matching: find.text(label),
    );
    Finder toggle(String label) => find.widgetWithText(SwitchListTile, label);
    await start();
    await tap(nav('设置'));
    await tap(find.text('播放偏好'));
    await tap(toggle('有声书'));
    await tap(toggle('播客'));
    expect(tester.widget<SwitchListTile>(toggle('音乐')).onChanged, isNull);
    Navigator.of(tester.element(toggle('播客'))).pop();
    await tester.pumpAndSettle();
    await tap(nav('媒体库'));
    expect(find.byTooltip('内容类型'), findsNothing);
    await tap(nav('设置'));
    await tap(find.text('播放偏好'));
    await tap(toggle('播客'));
    await tap(toggle('音乐'));
    Navigator.of(tester.element(toggle('播客'))).pop();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await start();
    expect(nav('主页'), findsNothing);
    expect(find.byTooltip('内容类型'), findsNothing);
    expect(find.byTooltip('订阅'), findsOneWidget);
    await tap(nav('设置'));
    await tap(find.text('播放偏好'));
    await tap(toggle('有声书'));
    Navigator.of(tester.element(toggle('播客'))).pop();
    await tester.pumpAndSettle();
    await tap(nav('媒体库'));
    expect(find.byTooltip('内容类型'), findsOneWidget);
  });

  testWidgets('book details collapse long summaries and align both actions', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final state = _state(_Audio());
    Future<void> openSummary(String summary) async {
      final work = Work.fromJson({
        ..._work('audiobook').toJson(),
        'summary': summary,
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: croonLocales,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: WorkPage(key: ValueKey(summary), state: state, work: work),
        ),
      );
      await tester.pumpAndSettle();
    }

    const longSummary = '第一段\n第二段\n第三段\n第四段\n第五段\n第六段';
    await openSummary(longSummary);
    final primary = find.widgetWithText(FilledButton, '继续收听');
    final secondary = find.widgetWithText(OutlinedButton, '加入书单');
    expect(
      tester.getCenter(primary).dy,
      closeTo(tester.getCenter(secondary).dy, 1),
    );
    expect(
      tester.getSize(secondary).width,
      lessThan(tester.getSize(primary).width),
    );
    expect(find.textContaining('第一段'), findsOneWidget);
    expect(find.textContaining('第六段'), findsNothing);
    final expand = find.text('展开');
    await tester.ensureVisible(expand);
    await tester.tap(expand);
    await tester.pumpAndSettle();
    expect(find.textContaining('第六段'), findsOneWidget);
    final collapse = find.text('收起');
    await tester.ensureVisible(collapse);
    await tester.tap(collapse);
    await tester.pumpAndSettle();
    expect(find.textContaining('第六段'), findsNothing);

    await openSummary('简短简介');
    expect(find.text('简短简介'), findsOneWidget);
    expect(expand, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    state.dispose();
  });

  testWidgets('book shelf switches layout and keeps the read check', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final state = _state(
      _Audio(),
      payload: (uri) => switch (uri.path) {
        '/works' => {
          'sort': 'recent',
          'total': 1,
          'works': [
            {
              ..._work('audiobook').toJson(),
              'track_count': 4,
              'shelf_progress': {'read_complete': true},
            },
          ],
        },
        _ => {},
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: croonLocales,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: ClientShell(state: state, onSwitchAccount: () {}),
      ),
    );
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('媒体库'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SliverGrid), findsOneWidget);
    expect(find.byTooltip('已读'), findsOneWidget);
    await tester.tap(find.byTooltip('列表视图'));
    await tester.pumpAndSettle();
    expect(find.byType(SliverGrid), findsNothing);
    expect(find.byTooltip('封面视图'), findsOneWidget);
    expect(find.byTooltip('已读'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('croon.book_library_list_mode'), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('returning from an artist restores the filtered list position', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final state = _state(
      _Audio(),
      payload: (uri) => switch (uri.path) {
        '/music/artists' => {
          'total': 40,
          'artists': [
            for (var i = 0; i < 40; i++)
              {'name': '歌手 $i', 'album_count': 1, 'track_count': 1},
          ],
        },
        _ => {},
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: croonLocales,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: ClientShell(state: state, onSwitchAccount: () {}),
      ),
    );
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('媒体库'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('内容类型'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('音乐').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('歌手'));
    await tester.pumpAndSettle();
    final library = find.byType(CustomScrollView);
    final scroll = tester.widget<CustomScrollView>(library).controller!;
    scroll.jumpTo(1200);
    await tester.pumpAndSettle();
    final artist = find.textContaining(RegExp(r'^歌手 \d+$')).hitTestable().first;
    final name = tester.widget<Text>(artist).data!;
    await tester.tap(artist);
    await tester.pumpAndSettle();
    expect(find.byType(SongListPage), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(scroll.offset, closeTo(1200, 1));
    expect(find.text(name).hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('空歌单可选择歌曲或直接粘贴歌名，无需再次填写名称', (tester) async {
    final state = _state(_Audio());
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: croonLocales,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: SongListPage(
          state: state,
          title: '通勤',
          songs: const [],
          playlistId: 7,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.playlist_add));
    await tester.pumpAndSettle();
    expect(find.text('选择歌曲'), findsOneWidget);
    await tester.tap(find.text('歌曲列表'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('歌单名称'), findsNothing);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    state.dispose();
  });

  testWidgets('artist albums expand in place and cache their track lists', (
    tester,
  ) async {
    final state = _state(_Audio());
    final song = Song.fromJson({
      'id': 1,
      'work_id': 7,
      'title': '第一首歌',
      'artist': '歌手甲',
      'album_title': '第一张专辑',
      'album_key': 'first',
    });
    final other = Song.fromJson({
      'id': 2,
      'work_id': 8,
      'title': '第二首歌',
      'artist': '歌手甲',
      'album_title': '第二张专辑',
      'album_key': 'second',
    });
    final bonus = Song.fromJson({
      'id': 3,
      'work_id': 7,
      'title': '合作曲目',
      'artist': '歌手乙',
      'album_title': '第一张专辑',
      'album_key': 'first',
    });
    final requested = <String>[];
    final played = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: croonLocales,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: SongListPage(
          state: state,
          title: '歌手甲',
          songs: [song, other],
          loadArtistAlbum: (selected) async {
            requested.add(selected.albumKey);
            return selected.id == song.id ? [song, bonus] : [other];
          },
          onPlay: (queue, index) async {
            played.addAll(queue.skip(index).map((track) => track.id));
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('全部歌曲'), findsOneWidget);
    expect(find.text('第一首歌'), findsOneWidget);
    expect(find.text('第一张专辑'), findsNothing);
    await tester.tap(find.byTooltip('显示内容'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部专辑'));
    await tester.pumpAndSettle();
    expect(find.text('第一首歌'), findsNothing);
    expect(requested, isEmpty);
    final route = ModalRoute.of(tester.element(find.text('第一张专辑')));
    await tester.tap(find.text('第一张专辑'));
    await tester.pumpAndSettle();
    expect(requested, ['first']);
    expect(find.text('第一首歌'), findsOneWidget);
    expect(ModalRoute.of(tester.element(find.text('第一首歌'))), same(route));
    expect(find.text('合作曲目'), findsOneWidget);
    await tester.tap(find.text('第一首歌'));
    await tester.pumpAndSettle();
    expect(played, [1, 3]);
    await tester.tap(find.text('第二张专辑'));
    await tester.pumpAndSettle();
    expect(find.text('第一首歌'), findsNothing);
    expect(find.text('第二首歌'), findsOneWidget);
    await tester.tap(find.text('第一张专辑'));
    await tester.pumpAndSettle();
    expect(requested, ['first', 'second']);
    expect(find.text('合作曲目'), findsOneWidget);
    await tester.tap(find.text('第一张专辑'));
    await tester.pumpAndSettle();
    expect(find.text('合作曲目'), findsNothing);
    expect(find.text('全部专辑'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    state.dispose();
  });

  testWidgets('旧书详情和刮削卡片从原始标题、简介显示作者及双播', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const summary =
        '尊贵的会员，欢迎订阅\n【内容简介】\n剑皇，一剑破万法。\n【作者/主播简介】\n作者：青鸾峰上，简介。\n播音：永远，简介。';
    final raw = {
      'id': 1,
      'source_id': 1,
      'title': '无敌剑域 -永远、霸主',
      'author': '',
      'narrator': '',
      'summary': summary,
      'track_count': 2142,
    };
    final state = _state(
      _Audio(),
      payload: (uri) => switch (uri.path) {
        '/plugins' => {
          'plugins': [
            {
              'id': 1,
              'name': 'croon-audiobook-scraper',
              'kind': 'wasm',
              'content_type': 'audiobook',
              'enabled': true,
            },
          ],
        },
        '/works/1/scrape' => {
          'candidates': [
            {
              'plugin': 'croon-audiobook-scraper',
              'title': '无敌剑域（杨无敌杨叶 | 永远&霸主）',
              'summary': summary,
            },
          ],
        },
        _ => {},
      },
    );
    state.api.member!['admin'] = true;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: croonLocales,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: WorkPage(state: state, work: Work.fromJson(raw)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('无敌剑域 -永远、霸主'), findsNothing);
    expect(byTooltipMessage('作者 · 青鸾峰上'), findsOneWidget);
    expect(byTooltipMessage('演播 · 永远、霸主'), findsOneWidget);
    expect(find.text('共 2142 集'), findsOneWidget);
    expect(find.textContaining('剑皇，一剑破万法。'), findsOneWidget);
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('刮削'));
    await tester.pumpAndSettle();
    final sheet = find.byType(BottomSheet);
    for (final text in ['青鸾峰上', '永远、霸主', '剑皇，一剑破万法。']) {
      expect(
        find.descendant(of: sheet, matching: find.text(text)),
        findsOneWidget,
      );
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    state.dispose();
  });

  testWidgets('applied scrape shows the selected cover in the work header', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const url = 'https://provider.invalid/selected.png';
    const imageProvider = NetworkImage(url);
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const Color(0xff23a87e), BlendMode.src);
    final picture = recorder.endRecording();
    final preview = picture.toImageSync(7, 9);
    picture.dispose();
    PaintingBinding.instance.imageCache.putIfAbsent(
      imageProvider,
      () => OneFrameImageStreamCompleter(
        SynchronousFuture(ImageInfo(image: preview)),
      ),
    );
    addTearDown(imageProvider.evict);

    final book = _work('audiobook');
    final state = _state(
      _Audio(),
      payload: (request) => switch (request.path) {
        '/plugins' => {
          'plugins': [
            {
              'id': 1,
              'name': 'croon-audiobook-scraper',
              'kind': 'wasm',
              'content_type': 'audiobook',
              'enabled': true,
            },
          ],
        },
        '/works/1/scrape' => {
          'candidates': [
            {
              'title': '候选版本',
              'author': '今何在',
              'narrator': '热剧场',
              'summary': '作品简介',
              'cover_url': url,
            },
          ],
        },
        '/works/1/scrape/apply' => {
          ...book.toJson(),
          'cover_path': 'covers/1.png',
          'cover_hash': 'saved-cover',
          'author': '今何在',
          'narrator': '热剧场',
          'track_count': 20,
        },
        _ => {},
      },
    );
    state.api.member!['admin'] = true;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: croonLocales,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: WorkPage(state: state, work: book),
      ),
    );
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('刮削'));
    await tester.pumpAndSettle();
    expect(byTooltipMessage('作者 · 今何在'), findsOneWidget);
    expect(byTooltipMessage('演播 · 热剧场'), findsOneWidget);
    expect(find.text('作品简介'), findsOneWidget);
    await tester.tap(find.text('候选版本'));
    await tester.pumpAndSettle();
    final header = find.byType(WorkCover);
    expect(tester.widget<WorkCover>(header).work.coverHash, 'saved-cover');
    expect(byTooltipMessage('作者 · 今何在'), findsOneWidget);
    expect(byTooltipMessage('演播 · 热剧场'), findsOneWidget);
    expect(find.byIcon(Icons.mic_rounded), findsOneWidget);
    expect(find.text('共 20 集'), findsOneWidget);
    final art = find.descendant(of: header, matching: find.byType(RawImage));
    expect(
      tester.widgetList<RawImage>(art).any((img) => img.image?.width == 7),
      isTrue,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    state.dispose();
  });

  test('music source filter reads wrapped and legacy work responses', () async {
    final state = _state(
      _Audio(),
      payload: (url) => switch (url.path) {
        '/music/songs' => {
          'songs': [
            {'id': 1, 'work_id': 20, 'title': 'From selected source'},
            {'id': 2, 'work_id': 21, 'title': 'From a different source'},
          ],
        },
        '/works/20' => {'work': _work('music', 20).toJson()},
        '/works/21' => {..._work('music', 21).toJson(), 'source_id': 2},
        _ => {},
      },
    );
    addTearDown(state.dispose);
    await state.browseLibrary('music', 'songs', '', 1);
    expect(state.libraryError, isNull);
    expect(state.librarySongs.map((song) => song.id), [1]);
  });

  test('books and artists load across short pages automatically', () async {
    final offsets = <String, List<int>>{};
    final state = _state(
      _Audio(),
      payload: (url) {
        if (url.path != '/works' && url.path != '/music/artists') return {};
        final offset = int.parse(url.queryParameters['offset']!);
        (offsets[url.path] ??= []).add(offset);
        return url.path == '/works'
            ? {
                'sort': 'recent',
                'total': 3,
                'works': [_work('audiobook', offset + 1).toJson()],
              }
            : {
                'total': 3,
                'artists': [
                  {'name': 'Artist $offset'},
                ],
              };
      },
    );
    addTearDown(state.dispose);
    await state.browseLibrary('audiobook', 'songs', '', null);
    expect(state.libraryRows.map((row) => row['id']), [1, 2, 3]);
    expect(state.libraryHasMore, isFalse);
    await state.browseLibrary('music', 'artists', '', 4);
    expect(state.libraryRows.map((row) => row['name']), [
      'Artist 0',
      'Artist 1',
      'Artist 2',
    ]);
    expect(offsets, {
      '/works': [0, 1, 2],
      '/music/artists': [0, 1, 2],
    });
  });

  test(
    'music shows its first page and restores it during a mode switch',
    () async {
      final nextPage = Completer<Map<String, dynamic>>();
      final refresh = Completer<Map<String, dynamic>>();
      var blockRefresh = false;
      final state = _state(
        _Audio(),
        payload: (uri) {
          if (uri.path == '/works') {
            return {
              'sort': 'recent',
              'total': 1,
              'works': [_work('audiobook').toJson()],
            };
          }
          if (uri.path != '/music/songs') return {};
          if (blockRefresh) return refresh.future;
          if (uri.queryParameters['offset'] == '1') return nextPage.future;
          return {
            'total': 2,
            'songs': [
              {'id': 1, 'work_id': 2, 'title': '第一个可见结果'},
            ],
          };
        },
      );
      addTearDown(state.dispose);
      final first = state.browseLibrary(
        'music',
        'songs',
        '',
        null,
        showCached: true,
      );
      await _until(() => state.librarySongs.isNotEmpty);
      expect(state.libraryLoading, isTrue);
      expect(state.librarySongs.single.id, 1);
      nextPage.complete({
        'total': 2,
        'songs': [
          {'id': 2, 'work_id': 2, 'title': '第二页'},
        ],
      });
      await first;
      await state.browseLibrary('audiobook', 'songs', '', null);
      blockRefresh = true;
      final back = state.browseLibrary(
        'music',
        'songs',
        '',
        null,
        showCached: true,
      );
      expect(state.librarySongs.map((song) => song.id), [1, 2]);
      expect(state.libraryLoading, isTrue);
      refresh.complete({
        'total': 1,
        'songs': [
          {'id': 3, 'work_id': 2, 'title': '最新结果'},
        ],
      });
      await back;
      expect(state.librarySongs.single.id, 3);
    },
  );

  test('artist details keep the full collaboration credits', () async {
    final state = _state(
      _Audio(),
      payload: (url) {
        if (url.path != '/music/songs') return {};
        expect(url.queryParameters['primary_artist'], '周杰伦');
        return {
          'songs': [
            {'id': 1, 'work_id': 20, 'title': '独唱', 'artist': '周杰伦'},
            {'id': 2, 'work_id': 21, 'title': '合唱', 'artist': '周杰伦 & 费玉清'},
          ],
          'total': 2,
        };
      },
    );
    addTearDown(state.dispose);
    final songs = await state.artistSongs('周杰伦', null);
    expect(songs.map((song) => song.artist), ['周杰伦', '周杰伦 & 费玉清']);
  });

  test('后台跳过曲库轮询并在恢复时只获取当前歌曲的歌词', () async {
    final requests = <String>[];
    final state = _state(_Audio(), payload: (url) {
      requests.add(url.path);
      if (url.path == '/me') return {'id': 1};
      if (url.path.endsWith('/music-metadata')) return {'lyrics': '歌词'};
      return {};
    });
    addTearDown(state.dispose);
    await state.browseLibrary('music', 'songs', '', null);
    state.setBackground(true);
    requests.clear();
    await state.checkMusicLibraryRevision();
    await state.openWork(_work('music'), knownTracks: [
      for (final id in [1, 2])
        Track.fromJson({'id': id, 'title': '歌$id', 'track_cover': true}),
    ]);
    await state.startTrack(1);
    expect(requests, isNot(contains('/music/revision')));
    expect(requests.where((path) => path.endsWith('/music-metadata')), isEmpty);
    state.setBackground(false);
    await _until(() => state.lyrics == '歌词');
    expect(requests.where((path) => path.endsWith('/music-metadata')), [
      '/tracks/2/music-metadata',
    ]);
  });

  test('music artwork refreshes once scraping finishes', () async {
    var revision = 0;
    var running = false;
    var songRequests = 0;
    final state = _state(
      _Audio(),
      payload: (url) {
        if (url.path == '/music/revision') {
          return {'revision': revision, 'running': running};
        }
        if (url.path != '/music/songs') return {};
        songRequests++;
        return {
          'songs': [
            {
              'id': 1,
              'work_id': 21,
              'title': 'Song',
              'track_cover': revision > 0,
              'cover_hash': revision > 0 ? 'scraped-cover' : '',
            },
          ],
        };
      },
    );
    addTearDown(state.dispose);
    await state.browseLibrary('music', 'songs', '', null);
    expect(state.librarySongs.single.trackCover, isFalse);
    await state.checkMusicLibraryRevision();
    revision++;
    running = true;
    await state.checkMusicLibraryRevision();
    expect(songRequests, 1);
    running = false;
    await state.checkMusicLibraryRevision();
    expect(state.librarySongs.single.coverHash, 'scraped-cover');
    expect(state.musicArtworkFor(state.librarySongs.single).trackId, 1);
    await state.checkMusicLibraryRevision();
    expect(songRequests, 2);
  });

  test(
    'unsupported remote audio falls back to seekable MP3 at the saved offset',
    () async {
      final audio = _Audio()..rejectDirectFormat = true;
      final state = _state(audio);
      addTearDown(state.dispose);
      const offset = Duration(seconds: 25);
      await state.openWork(
        _work('audiobook'),
        knownTracks: _tracks,
        requestedOffset: offset,
      );
      expect(audio.loaded, ['/tracks/1/audio', '/tracks/1/transcode']);
      expect(audio.position, offset);
      expect(audio.playing, isTrue);
      expect(state.loadingPlayback, isFalse);
    },
  );

  test('known Ogg source starts with compatibility audio on macOS', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final audio = _Audio();
    final state = _state(audio);
    addTearDown(state.dispose);
    final track = Track.fromJson({
      ..._tracks.first.toJson(),
      'audio_format': 'ogg',
    });
    await state.openWork(_work('audiobook'), knownTracks: [track]);
    expect(audio.loaded, ['/tracks/1/transcode']);
    expect(audio.playing, isTrue);
  });

  test('native STRM loads the upstream without Croon authorization', () async {
    final audio = _Audio();
    final state = _state(
      audio,
      payload: (uri) => uri.path == '/tracks/1/strm-target'
          ? {'url': 'https://media.example.test/direct.mp3'}
          : {},
    );
    addTearDown(state.dispose);
    final track = Track.fromJson({..._tracks.first.toJson(), 'strm': true});
    await state.openWork(_work('audiobook'), knownTracks: [track]);
    expect(audio.loaded, ['/direct.mp3']);
    expect(audio.loadedHeaders, [null]);
    expect(state.strmPlaybackRoute, StrmPlaybackRoute.direct);

    audio.rejectStrmUpstream = true;
    await state.openWork(_work('audiobook'), knownTracks: [track]);
    expect(audio.loaded.skip(1), ['/direct.mp3', '/tracks/1/audio']);
    expect(state.strmPlaybackRoute, StrmPlaybackRoute.relay);
  });

  test('shuffle next and track completion share one shuffled round', () async {
    final audio = _Audio();
    final state = _state(audio);
    addTearDown(state.dispose);
    final songs = [
      for (var id = 1; id <= 6; id++)
        Song.fromJson({'id': id, 'work_id': id, 'title': 'Song $id'}),
    ];
    await state.openSongs(songs, 5);
    state.cyclePlaybackMode();
    state.cyclePlaybackMode();
    expect(state.canSkipTrack(1), isTrue);
    final played = [state.trackIndex];
    await state.skipTrack(1);
    played.add(state.trackIndex);
    expect(state.trackIndex, lessThan(5));
    for (var i = 0; i < 4; i++) {
      final previous = state.trackIndex;
      audio.end();
      await _until(
        () =>
            !state.switchingTrack &&
            audio.playing &&
            state.trackIndex != previous,
      );
      played.add(state.trackIndex);
    }
    expect(played.toSet(), {0, 1, 2, 3, 4, 5});
    await state.skipTrack(-1);
    expect(state.trackIndex, played[4]);
    await state.skipTrack(1);
    expect(state.trackIndex, played[5]);
  });

  test('Windows 自动切章和手动切章后恢复播放器晚到的原速重置', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final audio = _Audio();
    final state = _state(audio);
    addTearDown(state.dispose);
    await state.openWork(_work('audiobook'), knownTracks: _tracks);
    await state.setBookSpeed(1.7);
    audio.end();
    await _until(() => state.trackIndex == 1 && audio.playing);
    audio.resetWindowsSpeed();
    await _until(() => audio.speed == 1.7);
    await state.startTrack(2);
    audio.resetWindowsSpeed();
    await _until(() => audio.speed == 1.7);
    await state.startTrack(3);
    await state.setBookSpeed(1);
    await Future<void>.delayed(Duration.zero);
    expect(state.bookSpeed, 1);
    expect(audio.speed, 1);
  });

  test(
    'custom audiobook speed raises and persists the slider ceiling',
    () async {
      final audio = _Audio();
      final state = _state(audio);
      addTearDown(state.dispose);
      final book = _work('audiobook');
      await state.openWork(book, knownTracks: _tracks);
      await state.setBookSpeed(3.8);
      expect(audio.speed, 3.8);
      expect(state.maxBookSpeed, 3.8);
      await state.setBookSpeed(1.7);
      audio.speeds.clear();
      await state.startTrack(1);
      expect(audio.speeds, [1.7]);
      await state.openWork(_work('audiobook', 2), knownTracks: _tracks);
      expect(audio.speed, 1);
      final restored = _state(_Audio());
      addTearDown(restored.dispose);
      await restored.openWork(book, knownTracks: _tracks);
      expect(restored.bookSpeed, 1.7);
      expect(restored.maxBookSpeed, 3.8);
    },
  );

  testWidgets(
    'audiobook details collapse long summaries and load every chapter page',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final summary = List.filled(12, '这是一行有声书简介。').join('\n');
      final book = Work.fromJson({
        ..._work('audiobook').toJson(),
        'track_count': 423,
        'summary': summary,
      });
      final offsets = <int>[];
      final state = _state(
        _Audio(),
        payload: (url) {
          if (url.path == '/works/1/position') {
            return {'track_id': 360, 'offset_ms': 14200};
          }
          if (url.path != '/works/1/tracks') return {};
          expect(url.queryParameters['limit'], '200');
          final offset = int.parse(url.queryParameters['offset']!);
          offsets.add(offset);
          return {
            'tracks': [
              for (
                var index = offset;
                index < offset + 60 && index < 423;
                index++
              )
                {'id': index + 1, 'ordinal': index + 1, 'title': '音轨'},
            ],
            'total': 60,
          };
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: croonLocales,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: WorkPage(state: state, work: book),
        ),
      );
      await tester.pumpAndSettle();
      expect(offsets, [0, 60, 120, 180, 240, 300, 360, 420]);
      expect(find.text('加载更多'), findsNothing);
      final scroll = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      expect(find.text('第 360 集').hitTestable(), findsOneWidget);
      expect(
        find.ancestor(
          of: find.text('第 360 集'),
          matching: find.byWidgetPredicate(
            (widget) => widget is Semantics && widget.properties.selected == true,
          ),
        ),
        findsOneWidget,
      );
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      final description = find.textContaining('这是一行有声书简介。');
      final collapsedHeight = tester.getSize(description).height;
      expect(find.textContaining(summary), findsNothing);
      await tester.ensureVisible(find.text('展开'));
      await tester.tap(find.text('展开'));
      await tester.pumpAndSettle();
      expect(tester.getSize(description).height, greaterThan(collapsedHeight));
      await tester.ensureVisible(find.text('收起'));
      await tester.tap(find.text('收起'));
      await tester.pumpAndSettle();
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      expect(tester.getSize(description).height, collapsedHeight);
      final field = find.byType(TextField);
      scroll.jumpTo(750);
      await tester.pumpAndSettle();
      final pinnedTop = tester.getTopLeft(field).dy;
      expect(pinnedTop, greaterThan(tester.getTopLeft(find.byType(AppBar)).dy));
      scroll.jumpTo(1400);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(field).dy, closeTo(pinnedTop, 1));
      expect(offsets, [0, 60, 120, 180, 240, 300, 360, 420]);
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('第 423 集'), findsOneWidget);
      await tester.tap(find.text('正序'));
      await tester.pumpAndSettle();
      expect(find.text('第 423 集').hitTestable(), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('第 423 集')).dy,
        lessThan(tester.getTopLeft(find.text('第 422 集')).dy),
      );
      await tester.enterText(field, '39');
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(find.text('第 39 集'), findsOneWidget);
      await tester.tap(find.byTooltip('清除搜索'));
      await tester.pumpAndSettle();
      expect(find.text('第 423 集').hitTestable(), findsOneWidget);
      await tester.tap(find.text('倒序'));
      await tester.pumpAndSettle();
      expect(find.text('第 1 集').hitTestable(), findsOneWidget);
      expect(offsets, [0, 60, 120, 180, 240, 300, 360, 420]);
      await tester.pumpWidget(const SizedBox.shrink());
      state.dispose();
    },
  );

  testWidgets(
    '各平台章节工具栏在选择后显示操作，缩窄窗口仍可编辑',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(776, 688));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final book = _work('audiobook');
      final state = _state(
        _Audio(),
        storage: _Storage(),
        payload: (uri) => uri.path.endsWith('/tracks')
            ? {'tracks': _tracks.map((t) => t.toJson()).toList(), 'total': 4}
            : {},
      );
      addTearDown(state.dispose);
      await state.openWork(book, knownTracks: _tracks);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: croonLocales,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: WorkPage(state: state, work: book),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(TextField)).width, lessThan(300));
      expect(find.text('全部已读'), findsNothing);
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      expect(find.text('全部未读'), findsOneWidget);
      expect(find.text('下载所选'), findsNothing);
      await tester.tap(find.text('第 2 集'));
      await tester.pumpAndSettle();
      expect(find.text('标记已读 (1)'), findsOneWidget);
      expect(find.text('下载所选'), findsOneWidget);
      await tester.binding.setSurfaceSize(const Size(360, 520));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -350));
      await tester.pumpAndSettle();
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(find.text('全部未读'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.all(),
  );

  testWidgets(
    'audiobook chapter search opens a distant episode on a narrow screen',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 660));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final book = Work.fromJson({
        ..._work('audiobook').toJson(),
        'track_count': 5000,
      });
      final requests = <Uri>[];
      final marked = <String>[];
      final distant = Track.fromJson({
        'id': 9201,
        'ordinal': 2987,
        'title': '远端音轨',
      });
      final state = _state(
        _Audio(),
        payload: (url) {
          if (url.path.startsWith('/works/1/read-marks/')) {
            marked.add(url.path);
          }
          if (url.path != '/works/1/tracks') return {};
          requests.add(url);
          if (url.queryParameters['chapter'] == '2987') {
            return {
              'tracks': [distant.toJson()],
              'total': 1,
            };
          }
          if (url.queryParameters['offset'] != '0') {
            return {'tracks': [], 'total': 5000};
          }
          return {
            'tracks': [
              for (var number = 1; number <= 60; number++)
                {'id': number, 'ordinal': number, 'title': '音轨'},
            ],
            'total': 5000,
          };
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: croonLocales,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: WorkPage(state: state, work: book),
        ),
      );
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -350));
      await tester.pumpAndSettle();
      expect(requests.length, 2, reason: '$requests');
      expect(find.byTooltip('编辑'), findsOneWidget);
      expect(find.text('按集数标记已读'), findsNothing);
      expect(
        tester.getCenter(field).dy,
        closeTo(tester.getCenter(find.byTooltip('编辑')).dy, 2),
      );
      await tester.enterText(field, '第 ２９８７ 集');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(requests.length, 3, reason: '$requests');
      expect(requests.last.queryParameters, {
        'limit': '1',
        'offset': '2986',
        'chapter': '2987',
      });
      final episode = find.text('第 2987 集');
      await tester.ensureVisible(episode);
      expect(episode, findsOneWidget);
      expect(find.text('第 1 集'), findsNothing);
      await tester.tap(find.byTooltip('编辑'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(episode);
      await tester.tap(episode);
      await tester.pumpAndSettle();
      final markRead = find.widgetWithText(TextButton, '标记已读 (1)');
      await tester.ensureVisible(markRead);
      await tester.tap(markRead);
      await tester.pumpAndSettle();
      expect(marked, ['/works/1/read-marks/9201']);
      await tester.tap(find.byTooltip('清除搜索'));
      await tester.pumpAndSettle();
      expect(find.text('第 2987 集'), findsNothing);
      expect(requests.length, 3);
      await tester.pumpWidget(const SizedBox.shrink());
      state.dispose();
    },
  );

  testWidgets(
    'work detail opens the player with the selected cover before audio is ready',
    (tester) async {
      final gate = Completer<void>();
      final audio = _Audio()..sourceLoading = gate;
      final book = Work.fromJson({
        ..._work('audiobook').toJson(),
        'cover_path': 'book-a',
        'cover_hash': 'book-a',
      });
      final state = _state(
        audio,
        payload: (url) => switch (url.path) {
          '/works/1/tracks' => {
            'tracks': [for (final track in _tracks) track.toJson()],
          },
          _ => {},
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: croonLocales,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: WorkPage(state: state, work: book),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('继续收听'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(state.loadingPlayback, isTrue);
      expect(state.homeRecent('audiobook')?.work.coverHash, 'book-a');
      expect(find.byType(PlayerPage), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(PlayerPage),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is WorkCover && widget.work.coverHash == 'book-a',
          ),
        ),
        findsWidgets,
      );
      final spinner = find.byWidgetPredicate(
        (widget) =>
            widget is CircularProgressIndicator &&
            widget.semanticsLabel == '正在加载…',
      );
      expect(
        find.descendant(of: find.byType(PlayerPage), matching: spinner),
        findsWidgets,
      );
      gate.complete();
      await tester.pumpAndSettle();
      expect(state.loadingPlayback, isFalse);
      expect(find.byType(PlayerPage), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      state.dispose();
    },
  );

  test('song cover and lyrics update while audio is still loading', () async {
    final audio = _Audio();
    final state = _state(
      audio,
      payload: (url) => switch (url.path) {
        '/tracks/10/music-metadata' => {
          'lyrics': '新歌歌词',
          'cover_path': 'song',
          'cover_hash': 'song-hash',
        },
        '/recent' when url.queryParameters['content_type'] == 'audiobook' => {
          'items': [
            {
              'work': _work('audiobook', 2).toJson(),
              'position': {
                'track_id': 20,
                'touched_at': '2099-01-01T00:00:00Z',
              },
            },
          ],
        },
        _ => {},
      },
    );
    addTearDown(state.dispose);
    final book = _work('audiobook');
    await state.openWork(book, knownTracks: _tracks);
    await state.refresh();
    expect(state.homeRecent('audiobook')?.work.id, book.id);
    final song = Song.fromJson({
      'id': 10,
      'work_id': 3,
      'title': '新歌',
      'track_cover': true,
      'cover_hash': 'song-hash',
    });
    final gate = Completer<void>();
    audio.sourceLoading = gate;
    final playback = state.openSongs([song], 0);
    try {
      expect(state.homeRecent('music')?.song?.id, song.id);
      expect(state.displayedCoverId, song.id);
      await _until(() => state.displayedLyrics == '新歌歌词');
      expect(state.displayedCoverHash, 'song-hash');
      expect(state.homeRecent('audiobook')?.work.id, book.id);
      expect(state.loadingPlayback, isTrue);
    } finally {
      gate.complete();
      await playback;
    }
  });

  test('来电只恢复中断前正在播放的音轨，手动暂停和停止优先', () async {
    final audio = _Audio();
    final state = _state(audio);
    addTearDown(state.dispose);
    await state.openWork(_work('audiobook'), knownTracks: _tracks);
    await state.audioInterruption(begin: true);
    expect(audio.playing, isFalse);
    await state.audioInterruption(begin: false, resume: true);
    expect(audio.playing, isTrue);
    await state.audioInterruption(begin: true);
    await state.pausePlayback();
    await state.audioInterruption(begin: false, resume: true);
    expect(audio.playing, isFalse);
    await state.audioInterruption(begin: true);
    await state.audioInterruption(begin: false, resume: true);
    expect(audio.playing, isFalse);
    await state.togglePlayback();
    await state.audioInterruption(begin: true);
    await state.stopPlayback();
    await state.audioInterruption(begin: false, resume: true);
    expect(audio.playing, isFalse);
  });

  test('从账号加载书籍播放设置并应用到新设备', () async {
    final audio = _Audio();
    final state = _state(
      audio,
      payload: (uri) => uri.path.endsWith('/playback-settings')
          ? {'intro': 12, 'outro': 9, 'speed': 1.6, 'rewind': 5, 'forward': 20}
          : {},
    );
    addTearDown(state.dispose);
    await state.openWork(_work('audiobook'), knownTracks: _tracks);
    expect(audio.speed, 1.6);
    expect(audio.position, const Duration(seconds: 12));
    expect(state.chapterSkips.outro, 9);
    expect(state.rewindSeconds, 5);
    expect(state.forwardSeconds, 20);
  });

  testWidgets('安卓播放偏好可打开播放通知的锁屏设置', (tester) async {
    const channel = MethodChannel('croon/playback');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'playbackStatus') return 'session=true';
      if (call.method == 'lockScreenCompatibility') {
        return call.arguments ?? false;
      }
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: croonLocales,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: ClientShell(
          state: _state(_Audio(), payload: (_) => {}),
          onSwitchAccount: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
      of: find.byType(NavigationBar),
      matching: find.text('设置'),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('播放偏好'));
    await tester.pumpAndSettle();
    final entry = find.text('锁屏播放控制');
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('session=true'), findsOneWidget);
    await tester.tap(find.text('锁屏兼容模式'));
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile).last).value, isTrue);
    await tester.tap(find.widgetWithText(FilledButton, '设置'));
    await tester.pumpAndSettle();
    expect(calls, [
      'playbackStatus',
      'lockScreenCompatibility',
      'lockScreenCompatibility',
      'openNotificationSettings',
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('有声书系统媒体控制可暂停、继续和切换章节', () async {
    final audio = _Audio();
    final state = _state(audio);
    final handler = CroonMediaHandler()..attach(state);
    addTearDown(state.dispose);
    addTearDown(() => handler.detach(state));
    await state.openWork(_work('audiobook'), knownTracks: _tracks);
    expect(handler.playbackState.value.playing, isTrue);
    expect(handler.playbackState.value.androidCompactActionIndices, [0, 1, 2]);
    await handler.pause();
    expect(audio.playing, isFalse);
    await handler.play();
    await _until(() => audio.playing);
    await handler.skipToNext();
    expect(handler.mediaItem.value?.id, '2');
    await handler.skipToPrevious();
    expect(handler.mediaItem.value?.id, '1');
  });

  test('锁屏媒体面板跟随播客并响应暂停和继续', () async {
    final podcast = _Audio();
    final state = _state(_Audio(), podcastAudio: podcast);
    final handler = CroonMediaHandler()..attach(state);
    addTearDown(state.dispose);
    addTearDown(() => handler.detach(state));
    await state.podcastPlayback.play([
      {'id': 41, 'feed_id': 9, 'title': '节目', 'feed_title': '订阅'},
    ]);
    await _until(() => handler.playbackState.value.playing);
    expect(handler.mediaItem.value?.title, '节目');
    await handler.pause();
    expect(podcast.playing, isFalse);
    await handler.play();
    expect(podcast.playing, isTrue);
    await handler.stop();
    expect(handler.mediaItem.value, isNull);
  });

  test(
    'system media metadata includes authenticated book and song covers',
    () async {
      final audio = _Audio();
      final state = _state(audio);
      final handler = CroonMediaHandler()..attach(state);
      addTearDown(state.dispose);
      addTearDown(() => handler.detach(state));
      final book = Work.fromJson({
        ..._work('audiobook').toJson(),
        'cover_path': 'cover',
      });
      await state.openWork(book, knownTracks: _tracks);
      final bookItem = handler.mediaItem.value!;
      expect(bookItem.artUri?.path, '/works/1/cover');
      expect(bookItem.artUri?.hasQuery, isFalse);
      expect(bookItem.artHeaders, {'Authorization': 'Bearer token'});

      final song = Song.fromJson({
        'id': 10,
        'work_id': 2,
        'title': 'Song',
        'album_title': 'Album',
        'track_cover': true,
      });
      await state.openSongs([song], 0, offset: Duration.zero);
      expect(handler.mediaItem.value?.artUri?.path, '/tracks/10/cover');
    },
  );

  testWidgets('详情页不重新打开就能看到刚听完的章节和整本书已读', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final audio = _Audio();
    final tracks = _tracks.take(2).toList();
    final book = Work.fromJson({
      ..._work('audiobook').toJson(),
      'track_count': 2,
    });
    final state = _state(
      audio,
      storage: _Storage(),
      payload: (uri) => uri.path.endsWith('/tracks')
          ? {'tracks': tracks.map((t) => t.toJson()).toList(), 'total': 2}
          : {},
    );
    addTearDown(state.dispose);
    await state.openWork(book, knownTracks: tracks);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: croonLocales,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: WorkPage(state: state, work: book),
      ),
    );
    await tester.pumpAndSettle();
    final checks = find.byWidgetPredicate(
      (widget) => widget is Icon && widget.semanticLabel == '已读',
    );
    expect(checks, findsNothing);
    audio.end();
    await tester.pumpAndSettle();
    expect(checks, findsOneWidget);
    expect(state.currentTrack?.id, 2);
    audio.end();
    await tester.pumpAndSettle();
    // 设备信息可能在其他测试的执行区初始化，等异步进度请求也完成。
    await tester.pump(const Duration(seconds: 3));
    for (var i = 0; i < 10 && state.cache.hasPendingPlayback; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }
    expect(state.cache.hasPendingPlayback, isFalse);
    expect(checks, findsNWidgets(2));
    expect(state.isBookRead(book), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  test('重置当前书清理播放和待同步位置，单章操作实时调整百分比', () async {
    final audio = _Audio();
    final saved = <Position>[];
    final state = _state(
      audio,
      storage: _Storage(),
      saved: saved,
      payload: (uri) => {'track_ids': <int>[], 'revision': 12},
    );
    addTearDown(state.dispose);
    final book = Work.fromJson({
      ..._work('audiobook').toJson(),
      'track_count': 2,
      'shelf_progress': {'read_complete': true, 'read_count': 2},
    });
    await state.openWork(book, knownTracks: _tracks.take(2).toList());
    await state.setChapterRead(book.id, 1, true);
    expect(state.shelfProgressFor(book)?.fraction(2), 0.5);
    await state.setChapterRead(book.id, 2, true);
    expect(state.isBookRead(book), isTrue);
    await state.setChapterRead(book.id, 1, false);
    expect(state.shelfProgressFor(book)?.fraction(2), 0.5);
    await state.markWholeBook(book.id, false);
    expect(state.currentWork, isNull);
    expect(state.homeRecent('audiobook'), isNull);
    expect(state.recentLists['audiobook'], isEmpty);
    expect(state.shelfProgressFor(book), isNull);
    expect(state.cache.pendingPositions, isEmpty);
    expect(state.cache.localPosition(book.id), isNull);
    expect(state.cache.revisionFor(book.id), 12);
    final count = saved.length;
    await state.saveProgress();
    expect(saved, hasLength(count));
  });

  test('听完一章只标记当前章，整本听完后显示已读', () async {
    final audio = _Audio();
    final marks = <String>[];
    final state = _state(
      audio,
      storage: _Storage(),
      payload: (uri) {
        if (uri.path.contains('/read-marks/')) marks.add(uri.path);
        return {};
      },
    );
    addTearDown(state.dispose);
    final book = Work.fromJson({
      ..._work('audiobook').toJson(),
      'track_count': 2,
    });
    await state.openWork(book, knownTracks: _tracks.take(2).toList());
    audio.end();
    await _until(
      () => state.trackIndex == 1 && audio.playing && marks.isNotEmpty,
    );
    expect(state.readMarksFor(book.id), {1});
    expect(state.isBookRead(book), isFalse);
    audio.end();
    await _until(
      () => state.playbackEnded && marks.length == 2 && state.position.finished,
    );
    expect(marks, ['/works/1/read-marks/1', '/works/1/read-marks/2']);
    expect(state.isBookRead(book), isTrue);
  });

  test('已读同步失败不阻塞切章，重启后可补传', () async {
    final storage = _Storage();
    final audio = _Audio();
    var attempted = false;
    final state = _state(
      audio,
      storage: storage,
      payload: (uri) {
        if (uri.path.contains('/read-marks/')) {
          attempted = true;
          throw Exception('网络异常');
        }
        return {};
      },
    );
    await state.openWork(_work('audiobook'), knownTracks: _tracks);
    audio.end();
    await _until(() => attempted && state.trackIndex == 1 && audio.playing);
    expect(state.cache.pendingReads, {1: 1});
    state.dispose();
    final calls = <String>[];
    final restored = _state(
      _Audio(),
      storage: storage,
      payload: (uri) {
        if (uri.path.contains('/read-marks/')) calls.add(uri.path);
        return {};
      },
    );
    addTearDown(restored.dispose);
    await restored.cache.ready;
    await restored.syncPendingProgress();
    await _until(() => restored.cache.pendingReads.isEmpty);
    expect(calls, ['/works/1/read-marks/1']);
  });

  test(
    'a completed book chapter advances to a downloaded chapter without stopping the player',
    () async {
      final audio = _Audio();
      final saved = <Position>[];
      final state = _state(audio, saved: saved, storage: _Storage());
      addTearDown(state.dispose);
      final book = _work('audiobook');
      await state.cache.enqueue(book, _tracks[1]);
      await _until(() => state.cache.contains(_tracks[1].id));
      await state.openWork(book, knownTracks: _tracks.take(2).toList());
      final initialStops = audio.stops;

      audio.end();

      await _until(() => audio.loaded.length == 2 && audio.playing);
      expect(state.currentTrack?.id, _tracks[1].id);
      expect(
        audio.loaded.last,
        Uri.file('/tmp/${_tracks[1].id}.mp3').toFilePath(),
      );
      expect(audio.position, Duration.zero);
      expect(audio.stops, initialStops);
      await _until(
        () => saved.any(
          (position) =>
              position.trackId == _tracks[1].id &&
              position.offsetMs == 0 &&
              !position.finished,
        ),
      );
    },
  );

  test(
    'book resume skips read chapters and preserves explicit chapter playback',
    () async {
      final audio = _Audio();
      final state = _state(
        audio,
        payload: (uri) => switch (uri.path) {
          '/works/1/position' => {'track_id': 2, 'offset_ms': 25000},
          '/works/1/read-marks' => {
            'track_ids': [1, 2, 3],
          },
          _ => {},
        },
      );
      addTearDown(state.dispose);
      final book = _work('audiobook');
      await state.openWork(book, knownTracks: _tracks);
      expect(state.currentTrack?.id, 4);
      expect(audio.position, Duration.zero);

      await state.openWork(book, knownTracks: _tracks, requestedTrack: 2);
      expect(state.currentTrack?.id, 2);
      expect(audio.position, const Duration(seconds: 25));
    },
  );

  test(
    'reopening a book waits for the latest checkpoint during an upload',
    () async {
      final audio = _Audio();
      final saved = <Position>[];
      final firstUpload = Completer<void>();
      final releaseUpload = Completer<void>();
      final state = _state(
        audio,
        storage: _Storage(),
        saved: saved,
        beforeSave: (_) async {
          if (firstUpload.isCompleted) return;
          firstUpload.complete();
          await releaseUpload.future;
        },
        payload: (uri) => uri.path == '/works/1/position' && saved.isNotEmpty
            ? saved.last.toJson().cast<String, dynamic>()
            : {},
      );
      addTearDown(state.dispose);
      addTearDown(() {
        if (!releaseUpload.isCompleted) releaseUpload.complete();
      });
      final book = _work('audiobook');
      await state.openWork(book, knownTracks: _tracks);
      await audio.seek(const Duration(seconds: 25));
      final saving = state.saveProgress();
      await firstUpload.future;

      await audio.seek(const Duration(seconds: 42));
      final reopening = state.openWork(book, knownTracks: _tracks);
      await _until(
        () => state.cache.pendingPositions[book.id]?.offsetMs == 42000,
      );
      releaseUpload.complete();
      await reopening;
      await saving;

      expect(saved.map((position) => position.offsetMs), [25000, 42000]);
      expect(audio.position, const Duration(seconds: 42));
      expect(state.cache.pendingPositions, isEmpty);
    },
  );

  test('home resume uses saved progress ahead of grouped activity', () async {
    Map<String, dynamic> row(int workId, int offset) => {
      'work': {'id': workId, 'source_id': 1, 'title': 'Book $workId'},
      'position': {'track_id': workId, 'offset_ms': offset},
    };
    final state = _state(
      _Audio(),
      payload: (uri) => switch (uri.path) {
        '/recent' when uri.queryParameters['content_type'] == 'audiobook' => {
          'items': [row(2, 42000)],
        },
        '/history/activity' => {
          'items': [row(1, 25000)],
          'grouped': true,
        },
        _ => {},
      },
    );
    addTearDown(state.dispose);
    await state.refresh();

    expect(state.recent['audiobook']?.work.id, 2);
    expect(state.recent['audiobook']?.position.offsetMs, 42000);
    expect(state.recentLists['audiobook']?.single.work.id, 1);
  });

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
      expect(state.readMarksFor(book.id), isEmpty);

      await audio.seek(const Duration(seconds: 110));
      await _until(() => state.trackIndex == 2 && audio.playing);
      expect(state.sleepChapters, 1);
      expect(state.readMarksFor(book.id), {2});
      audio.end();
      await _until(() => state.playbackEnded);
      expect(state.readMarksFor(book.id), {2, 3});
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

  test('续播按具体曲目读取进度，已播完的曲目从头播放', () async {
    final audio = _Audio();
    final queries = <String?>[];
    final state = _state(
      audio,
      payload: (uri) {
        if (uri.path == '/recent') {
          final id = uri.queryParameters['track_id'];
          queries.add(id);
          return {
            'items': [
              {
                'position': {
                  'track_id': int.parse(id!),
                  'offset_ms': id == '10' ? 67000 : 120000,
                },
              },
            ],
          };
        }
        return {};
      },
    );
    addTearDown(state.dispose);
    final songs = [
      for (final id in [10, 11])
        Song.fromJson({
          'id': id,
          'work_id': 2,
          'title': '歌曲 $id',
          'duration_ms': 120000,
        }),
    ];
    await state.openSongs(songs, 0);
    expect(audio.position, const Duration(seconds: 67));
    expect(state.currentSongId, 10);
    await state.pausePlayback();
    expect(state.currentSongId, 10);
    await state.openSongs(songs, 1);
    expect(audio.position, Duration.zero);
    expect(queries, ['10', '11']);
    expect(state.currentSongId, 11);
    await state.startTrack(0);
    expect(state.currentSongId, 10);
    await state.stopPlayback();
    expect(state.currentSongId, isNull);
  });

  test(
    'music resume restores queue order and the home card follows playback',
    () async {
      final songs = [
        for (final id in [10, 11, 12])
          Song.fromJson({
            'id': id,
            'work_id': id,
            'title': 'Song $id',
            'album_title': 'Album',
          }),
      ];
      final state = _state(_Audio());
      addTearDown(state.dispose);
      await state.openSongs(songs, 1);
      expect(state.recent['music']?.song?.id, 11);
      final prefs = await SharedPreferences.getInstance();
      await _until(
        () =>
            prefs.getKeys().any((key) => key.startsWith('croon.music_queue.')),
      );

      final audio = _Audio();
      final restored = _state(audio);
      addTearDown(restored.dispose);
      await restored.resumeSongs(songs[1]);
      expect(restored.tracks.map((track) => track.id), [10, 11, 12]);
      expect(restored.trackIndex, 1);
      audio.end();
      await _until(() => restored.recent['music']?.song?.id == 12);
      expect(restored.tracks.map((track) => track.id), [10, 11, 12]);
    },
  );

  test('只有有声书实际暂停达到阈值时才回退，手动跳转后保留位置', () async {
    final audio = _Audio();
    final state = _state(audio);
    addTearDown(state.dispose);
    await state.setResumeRewind(1, 15);
    await state.openWork(_work('audiobook'), knownTracks: _tracks);
    await state.seekTo(const Duration(seconds: 45));
    await state.pausePlayback();
    await Future<void>.delayed(const Duration(milliseconds: 1050));
    await state.togglePlayback();
    expect(audio.position, const Duration(seconds: 30));

    await state.pausePlayback();
    await Future<void>.delayed(const Duration(milliseconds: 1050));
    await state.seekTo(const Duration(seconds: 55));
    await state.togglePlayback();
    expect(audio.position, const Duration(seconds: 55));
    await state.startTrack(1, resume: const Duration(seconds: 40));
    expect(audio.position, const Duration(seconds: 40));
  });

  test('移除当前缓存时切到在线音源，保留进度、暂停状态和失败时的缓存', () async {
    final audio = _Audio();
    final state = _state(audio, storage: _Storage());
    addTearDown(state.dispose);
    final book = _work('audiobook');
    final chapter = _tracks.first;
    await state.cache.enqueue(book, chapter);
    await _until(() => state.cache.contains(chapter.id));
    await state.openCached(state.cache.entries.single);
    const offset = Duration(seconds: 39);
    await audio.seek(offset);
    expect(audio.playing, isTrue);

    audio.rejectRemote = true;
    await expectLater(state.removeCachedTrack(chapter.id), throwsStateError);
    expect(state.cache.contains(chapter.id), isTrue);
    expect(audio.position, offset);
    expect(audio.playing, isTrue);

    audio.rejectRemote = false;
    await state.pausePlayback();
    await state.removeCachedTrack(chapter.id);
    expect(state.cache.contains(chapter.id), isFalse);
    expect(audio.loaded.last, '/tracks/1/audio');
    expect(audio.position, offset);
    expect(audio.playing, isFalse);
  });

  testWidgets(
    'podcast plays in place and follows the user back to the library',
    (tester) async {
      final audio = _Audio();
      final podcast = _Audio();
      const episode = {
        'id': 41,
        'feed_id': 9,
        'feed_title': '测试订阅',
        'title': '测试播客节目',
      };
      final next = {...episode, 'id': 42, 'title': '队列里的下一集'};
      final state = _state(
        audio,
        podcastAudio: podcast,
        payload: (uri) => switch (uri.path) {
          '/podcasts' => {
            'feeds': [
              {'id': 9, 'title': '测试订阅'},
            ],
          },
          '/podcasts/episodes' => {
            'episodes': uri.queryParameters['view'] == 'continue'
                ? []
                : [episode],
          },
          '/podcast-queue' => {
            'episodes': [episode, next],
          },
          _ => {},
        },
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final dispatcher = tester.binding.platformDispatcher;
      dispatcher.localesTestValue = const [Locale('zh', 'CN')];
      addTearDown(dispatcher.clearLocalesTestValue);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 700);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.binding.setSurfaceSize(const Size(1100, 700));
      await tester.pumpWidget(const CroonApp());
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.pushReplacement<void, void>(
          MaterialPageRoute<void>(
            builder: (_) => ClientShell(state: state, onSwitchAccount: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('媒体库').last);
      await tester.pumpAndSettle();
      final mediaType = find.byTooltip('内容类型');
      final route = ModalRoute.of(tester.element(mediaType));
      Future<void> selectMediaType(String name) async {
        await tester.tap(mediaType);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(PopupMenuItem<String>, name));
        await tester.pumpAndSettle();
      }

      await selectMediaType('播客');
      expect(ModalRoute.of(tester.element(find.text('最新节目'))), same(route));
      await tester.tap(find.text('测试播客节目'));
      await tester.pumpAndSettle();

      expect(podcast.loaded, ['/podcast-episodes/41/audio']);
      expect(podcast.playing, isTrue);
      expect(find.text('最新节目'), findsOneWidget);
      expect(
        tester.getRect(find.byType(Slider)).left,
        greaterThan(tester.getRect(find.text('最新节目')).right),
      );
      await tester.tap(find.byTooltip('前进 30 秒'));
      await tester.pumpAndSettle();
      expect(podcast.position, const Duration(seconds: 30));
      await selectMediaType('有声书');

      expect(podcast.playing, isTrue);
      expect(find.text('测试播客节目'), findsOneWidget);
      expect(find.byType(Slider), findsNothing);
      tester.view.physicalSize = const Size(320, 568);
      await tester.binding.setSurfaceSize(const Size(320, 568));
      await tester.pumpAndSettle();
      await tester.tap(find.text('测试播客节目'));
      await tester.pumpAndSettle();
      expect(ModalRoute.of(tester.element(find.text('最新节目'))), same(route));
      expect(find.text('继续收听'), findsOneWidget);
      await tester.tap(find.text('测试播客节目').last);
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsOneWidget);
      await tester.tap(find.byTooltip('收起'));
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsNothing);

      await tester.tap(find.text('播放队列'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, '测试播客节目').first);
      await tester.pumpAndSettle();
      podcast.end();
      await tester.pumpAndSettle();
      expect(podcast.loaded.last, '/podcast-episodes/42/audio');
      expect(podcast.playing, isTrue);

      await state.openWork(_work('music'), knownTracks: _tracks);
      await tester.pumpAndSettle();
      expect(podcast.playing, isFalse);
      expect(state.currentPodcastPlayback?.episode, isNull);
      expect(audio.playing, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'music queue reveals the current song and search keeps queue order',
    (tester) async {
      final state = _state(_Audio())
        ..currentWork = _work('music')
        ..tracks = [
          for (var i = 1; i <= 32; i++)
            Track.fromJson({
              'id': i,
              'title': 'Song ${i.toString().padLeft(2, '0')}',
            }),
        ]
        ..trackIndex = 23;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 720);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(_PlayerFixture(state));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('播放队列'));
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(ListTile, 'Song 24').hitTestable(),
        findsOneWidget,
      );

      await tester.enterText(find.byType(TextField), 'song 30');
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'Song 24'), findsNothing);
      await tester.tap(find.widgetWithText(ListTile, 'Song 30'));
      await tester.pumpAndSettle();
      expect(state.trackIndex, 29);
      expect(
        state.tracks.map((track) => track.id),
        List.generate(32, (i) => i + 1),
      );
    },
  );

  testWidgets(
    'music transport stays at the bottom of both narrow and wide windows',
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
        tester.getRect(playButton).top,
        greaterThan(tester.getRect(find.byType(WorkCover)).bottom),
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
      final audio = _Audio();
      final state = _state(audio, storage: _Storage())
        ..currentWork = _work('audiobook')
        ..tracks = _tracks
        ..trackIndex = 0;
      await tester.pumpWidget(_PlayerFixture(state));
      await tester.pumpAndSettle();

      final rewind = find.widgetWithIcon(IconButton, Icons.replay_30);
      final forward = find.widgetWithIcon(IconButton, Icons.forward_30);
      final slider = tester.getCenter(find.byType(Slider));
      // Seek buttons sit below the slider, one at each end of the track.
      expect(tester.getCenter(rewind).dy, greaterThan(slider.dy));
      expect(tester.getCenter(forward).dy, tester.getCenter(rewind).dy);
      expect(tester.getCenter(rewind).dx, lessThan(slider.dx));
      expect(tester.getCenter(forward).dx, greaterThan(slider.dx));
      expect(
        tester.getTopLeft(rewind).dx,
        closeTo(tester.getTopLeft(find.byType(Slider)).dx, 8),
      );
      expect(
        tester.getTopRight(forward).dx,
        closeTo(tester.getTopRight(find.byType(Slider)).dx, 8),
      );
      expect(find.text('收听历史'), findsOneWidget);
      expect(find.byTooltip('缓存音轨'), findsNothing);
      await tester.tap(find.text('章节目录'));
      await tester.pumpAndSettle();
      final chapter = find.widgetWithText(ListTile, '第 2 集');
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
      expect(find.text('书签'), findsOneWidget);
      await tester.tap(find.text('播放设置'));
      await tester.pumpAndSettle();
      final inputs = find.byType(TextFormField);
      await tester.enterText(inputs.at(0), '15');
      await tester.enterText(inputs.at(1), '25');
      await tester.enterText(inputs.at(2), '12');
      await tester.ensureVisible(inputs.at(3));
      await tester.enterText(inputs.at(3), '45');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(state.chapterSkips.intro, 15);
      expect(state.chapterSkips.outro, 25);
      expect(state.rewindSeconds, 12);
      expect(state.forwardSeconds, 45);
      await tester.tap(find.byTooltip('前进 45 秒'));
      await tester.pumpAndSettle();
      expect(audio.position, const Duration(seconds: 45));
      await tester.tap(find.byTooltip('后退 12 秒'));
      await tester.pumpAndSettle();
      expect(audio.position, const Duration(seconds: 33));

      await tester.tap(find.text('定时关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('按章节'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('播完 2 章'));
      await tester.pumpAndSettle();
      expect(state.sleepChapters, 2);
      expect(find.text('还剩 2 章'), findsOneWidget);
      expect(find.byIcon(Icons.bedtime), findsOneWidget);
      final cancelTimer = find.text('取消定时');
      expect(cancelTimer, findsNothing);
      await tester.tap(find.text('还剩 2 章'));
      await tester.pumpAndSettle();
      await tester.tap(cancelTimer);
      await tester.pumpAndSettle();
      expect(state.sleepChapters, isNull);
      expect(cancelTimer, findsNothing);

      await tester.tap(find.text('定时关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('15 分钟后'));
      await tester.pumpAndSettle();
      expect(state.sleepUntil, isNotNull);
      expect(find.byIcon(Icons.bedtime), findsOneWidget);
      expect(find.text('15:00'), findsOneWidget);
      expect(cancelTimer, findsNothing);
      await tester.tap(find.text('已定时'));
      await tester.pumpAndSettle();
      await tester.tap(cancelTimer);
      await tester.pumpAndSettle();
      expect(state.sleepUntil, isNull);
      expect(find.text('定时关闭'), findsOneWidget);
    },
  );
  testWidgets(
    '有声书播放器只显示书名和章节',
    (tester) async {
      final work = Work.fromJson({
        ..._work('audiobook').toJson(),
        'narrator': '林间',
        'track_count': 120,
      });
      final state =
          _state(
              _Audio(),
              payload: (uri) => uri.path == '/tracks/3/chapters'
                  ? {
                      'chapters': [
                        {'title': '001.mp3', 'start_ms': 0, 'end_ms': 60000},
                        {
                          'title': '002.mp3',
                          'start_ms': 60000,
                          'end_ms': 120000,
                        },
                      ],
                    }
                  : {},
            )
            ..currentWork = work
            ..tracks = [
              Track.fromJson({'id': 3, 'title': '003_回目.mp3', 'ordinal': 3}),
            ]
            ..trackIndex = 0;
      await tester.pumpWidget(_PlayerFixture(state));
      await tester.pumpAndSettle();
      expect(find.text(work.displayTitle), findsOneWidget);
      expect(find.textContaining(' - 林间'), findsNothing);
      expect(find.text('第 3/120 集'), findsOneWidget);
      expect(find.textContaining('003_回目'), findsNothing);
      await tester.tap(find.text('章节目录'));
      await tester.pumpAndSettle();
      expect(find.text('第 1 集'), findsOneWidget);
      expect(find.text('第 2 集'), findsOneWidget);
      expect(find.textContaining('.mp3'), findsNothing);
    },
  );

  testWidgets('窄屏播放器在封面下方保留进度与章节入口', (tester) async {
    final state = _state(_Audio())
      ..currentWork = _work('audiobook')
      ..tracks = _tracks
      ..trackIndex = 0;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final size in [const Size(390, 844), const Size(360, 520)]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(_PlayerFixture(state));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final immersive = find.byKey(const ValueKey('immersive-player'));
      final cover = find.descendant(
        of: immersive,
        matching: find.byType(WorkCover),
      );
      expect(tester.getSize(cover).width, size.width);
      final timeline = tester.getRect(find.byType(Slider));
      final next = tester.getRect(find.byTooltip('下一章'));
      final play = tester.getRect(find.byTooltip('播放'));
      final queue = tester.getRect(find.byTooltip('章节目录'));
      expect(timeline.bottom, lessThan(next.top));
      expect(next.bottom, lessThanOrEqualTo(size.height));
      expect(play.width, 50);
      expect(play.center.dx, closeTo(size.width / 2, 1));
      expect(queue.left, greaterThan(next.right));
      expect(queue.center.dy, closeTo(play.center.dy, 1));
      final nextIcon = tester.element(find.byIcon(Icons.skip_next_rounded));
      expect(IconTheme.of(nextIcon).color, Colors.white);
      final playIcon = tester.element(find.byIcon(Icons.play_arrow_rounded));
      expect(IconTheme.of(playIcon).color, Colors.white);
    }
    state.tracks = [
      for (var i = 1; i <= 50; i++)
        Track.fromJson({'id': i, 'ordinal': i, 'title': '音轨 $i'}),
    ];
    state.trackIndex = 32;
    await tester.tap(find.byTooltip('章节目录'));
    await tester.pumpAndSettle();
    expect(
      find
          .descendant(
            of: find.byType(BottomSheet),
            matching: find.text('第 33 集'),
          )
          .hitTestable(),
      findsOneWidget,
    );
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(720, 600);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('immersive-player')), findsNothing);
    expect(find.byType(Slider), findsOneWidget);
  });

  testWidgets('窄屏音乐播放器的队列和竖向音量可操作', (tester) async {
    final audio = _Audio();
    final state = _state(audio)
      ..currentWork = _work('music')
      ..tracks = _tracks
      ..trackIndex = 0;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 520);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_PlayerFixture(state));
    await tester.pumpAndSettle();

    final queue = find.byTooltip('播放队列');
    expect(
      tester.getRect(queue).left,
      greaterThan(tester.getRect(find.byTooltip('下一首')).right),
    );
    await tester.tap(find.text('音量'));
    await tester.pumpAndSettle();
    final volume = find.descendant(
      of: find.byType(RotatedBox),
      matching: find.byType(Slider),
    );
    final slider = tester.getRect(volume);
    expect(slider.height, greaterThan(slider.width));
    await tester.tapAt(Offset(slider.center.dx, slider.bottom - 16));
    await tester.pumpAndSettle();
    final low = state.volume;
    await tester.tapAt(Offset(slider.center.dx, slider.top + 16));
    await tester.pumpAndSettle();
    expect(state.volume, greaterThan(low));
    expect(audio.volume, state.volume);
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    await tester.tap(queue);
    await tester.pumpAndSettle();
    expect(find.text(_tracks[1].title), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    '桌面和手机的歌词毛玻璃覆盖整个封面，按钮保持原文字',
    (tester) async {
      final state = _state(_Audio())
        ..currentWork = _work('music')
        ..tracks = _tracks
        ..trackIndex = 0
        ..lyrics = List.generate(30, (i) => '歌词第 $i 行').join('\n');
      tester.view.devicePixelRatio = 1;
      final mobile = defaultTargetPlatform != TargetPlatform.windows;
      tester.view.physicalSize = mobile
          ? const Size(390, 844)
          : const Size(360, 520);
      if (mobile) {
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 16);
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 16);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
      }
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(_PlayerFixture(state));
      await tester.pumpAndSettle();
      final label = find.text('歌词');
      final selection = find.ancestor(
        of: label,
        matching: find.byWidgetPredicate(
          (widget) => widget is Semantics && widget.properties.selected != null,
        ),
      );
      expect(tester.widget<Semantics>(selection).properties.selected, isFalse);
      await tester.tap(label);
      await tester.pumpAndSettle();
      expect(tester.widget<Semantics>(selection).properties.selected, isTrue);
      expect(find.text('封面'), findsNothing);
      expect(find.byIcon(Icons.lyrics_outlined), findsOneWidget);

      final lyrics = find.byType(LyricsView);
      final glass = find.byType(BackdropFilter);
      expect(glass, findsOneWidget);
      final overlay = tester.getRect(glass);
      final cover = tester.getRect(find.byType(WorkCover));
      expect(overlay, cover);
      expect(overlay.top, 0);
      expect(
        tester.getRect(lyrics).top - tester.getRect(find.byType(AppBar)).bottom,
        8,
      );
      expect(
        overlay.bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(Slider)).top),
      );
      expect(overlay.contains(tester.getCenter(label)), isTrue);
      expect(find.text('歌词第 0 行').hitTestable(), findsOneWidget);

      if (!mobile) {
        tester.view.physicalSize = const Size(900, 620);
        await tester.pumpAndSettle();
        expect(tester.getSize(glass).height, greaterThan(330));
        expect(tester.getRect(glass), tester.getRect(find.byType(WorkCover)));
      }
      await tester.tap(label);
      await tester.pumpAndSettle();
      expect(tester.widget<Semantics>(selection).properties.selected, isFalse);
      expect(glass, findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('small desktop windows fit their sizes and show the chapter', (
    tester,
  ) async {
    final work = Work.fromJson({
      ..._work('audiobook').toJson(),
      'narrator': '林间',
      'track_count': 120,
    });
    final state = _state(_Audio())
      ..currentWork = work
      ..tracks = [
        Track.fromJson({'id': 3, 'title': '003.mp3', 'ordinal': 3}),
      ]
      ..trackIndex = 0;
    Future<void> show(Size size, Widget window) async {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: croonLocales,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Material(child: window),
        ),
      );
      await tester.pump();
    }

    addTearDown(() => tester.binding.setSurfaceSize(null));
    await show(DesktopWindow.miniSize, SmallPlayerWindow(state: state));
    expect(tester.takeException(), isNull);
    expect(find.text(shortTitle(work.title)), findsOneWidget);
    expect(find.text('第 3/120 集'), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);

    await show(DesktopWindow.microSize, MicroPlayerWindow(state: state));
    expect(tester.takeException(), isNull);
    expect(find.text('3'), findsOneWidget);
    await tester.tap(find.text('3'));
    await tester.pump();
    expect(find.text('3/120'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    state.dispose();
  });

  testWidgets(
    'audiobook history expands the actual chapters and device details',
    (tester) async {
      final queries = <Map<String, String>>[];
      final work = _work('audiobook').toJson()..['narrator'] = '林间';
      Map<String, Object?> row(int ordinal) => {
        'work': work,
        'chapter': '回目 $ordinal',
        'chapter_ordinal': ordinal,
        'position': {
          'track_id': ordinal,
          'platform': 'iPhone',
          'device_name': 'iPhone 16',
        },
      };
      final state =
          _state(
              _Audio(),
              payload: (uri) {
                if (uri.path != '/history/activity') return {};
                queries.add(uri.queryParameters);
                if (uri.queryParameters['work_id'] == '1') {
                  return {
                    'items': [row(3), row(2)],
                    'total': 2,
                  };
                }
                return {
                  'items': [row(3)],
                  'total': 1,
                  'grouped': true,
                };
              },
            )
            ..currentWork = _work('audiobook')
            ..tracks = _tracks
            ..trackIndex = 0;
      await tester.pumpWidget(_PlayerFixture(state));
      await tester.pumpAndSettle();
      await tester.tap(find.text('收听历史'));
      await tester.pumpAndSettle();
      final group = find.byType(ExpansionTile);
      expect(group, findsOneWidget);
      expect(find.text('林间'), findsOneWidget);
      expect(find.text('第 3 集'), findsOneWidget);
      expect(find.text('第 2 集'), findsNothing);
      expect(queries.single['group_by'], 'work');

      await tester.tap(find.text(shortTitle(_work('audiobook').title)));
      await tester.pumpAndSettle();
      expect(queries.last['work_id'], '1');
      expect(find.text('第 2 集'), findsOneWidget);
      expect(find.textContaining('iPhone 16'), findsNWidgets(2));
      await tester.tap(find.text(shortTitle(_work('audiobook').title)));
      await tester.pumpAndSettle();
      expect(find.text('第 2 集'), findsNothing);
    },
  );

  testWidgets(
    'statistics show a trend and recent books without daily progress bars',
    (tester) async {
      final work = _work('audiobook');
      final now = DateTime.now();
      String date(int daysAgo) => DateTime(
        now.year,
        now.month,
        now.day - daysAgo,
      ).toIso8601String().substring(0, 10);
      final state = _state(
        _Audio(),
        payload: (uri) {
          if (uri.path == '/history/statistics') {
            expect(uri.queryParameters['days'], '30');
            return {
              'period_days': 30,
              'days': [
                {'date': date(4), 'listened_ms': 72000},
                {'date': date(0), 'listened_ms': 126000},
              ],
              'listened_ms': 198000,
            };
          }
          return {
            'items': [
              {'work': work.toJson()},
            ],
            'total': 1,
            'grouped': true,
          };
        },
      );
      await tester.pumpWidget(_PlayerFixture(state, showStats: true));
      await tester.pumpAndSettle();
      expect(find.text('收听趋势'), findsOneWidget);
      expect(find.text('近七天收听'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      final trend = find.descendant(
        of: find.bySemanticsLabel(RegExp(r'^收听趋势\n')),
        matching: find.byType(CustomPaint),
      );
      expect(
        trend,
        paints
          ..something(
            (method, args) =>
                method == #drawPath &&
                (args[0] as Path).computeMetrics().single.isClosed &&
                (args[1] as Paint).shader != null,
          )
          ..something(
            (method, args) =>
                method == #drawPath &&
                !(args[0] as Path).computeMetrics().single.isClosed &&
                (args[1] as Paint).style == PaintingStyle.stroke,
          ),
      );
      await tester.drag(find.byType(ListView).first, const Offset(0, -280));
      await tester.pumpAndSettle();
      expect(find.text('最近收听书籍'), findsOneWidget);
      expect(find.text(shortTitle(work.title)), findsOneWidget);
    },
  );
}
