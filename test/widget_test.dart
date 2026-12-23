import 'dart:async';
import 'dart:convert';
import 'package:croon_client/main.dart';
import 'package:croon_client/src/api.dart';
import 'package:croon_client/src/desktop_window.dart';
import 'package:croon_client/src/localization.dart';
import 'package:croon_client/src/scroll_top_title.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    binding.platformDispatcher.localesTestValue = const [Locale('zh', 'CN')];
  });
  tearDown(binding.platformDispatcher.clearLocalesTestValue);

  test('书架按已读章数显示进度，忽略播放位置和播放结束状态', () {
    final work = Work.fromJson({
      'id': 1,
      'source_id': 2,
      'track_count': 20,
      'shelf_progress': {
        'read_count': 5,
        'chapter_ordinal': 20,
        'finished': true,
      },
    });
    expect(work.totalMs, 0);
    expect(work.shelfProgress?.fraction(work.trackCount), 0.25);
    expect(ShelfProgress({'finished': true}).fraction(20), 0);
    expect(ShelfProgress({'chapter_ordinal': 5}).fraction(0), isNull);
  });

  test('旧服务端的歌曲标题只在歌手明确匹配时隐藏重复前缀', () {
    final song = {
      'id': 1,
      'work_id': 2,
      'title': 'G_E_M_ 邓紫棋 - A_I_N_Y_',
      'artist': 'G.E.M. 邓紫棋',
    };
    expect(Song.fromJson(song).displayTitle, 'A.I.N.Y.');
    expect(
      Song.fromJson({...song, 'artist': '其他歌手'}).displayTitle,
      song['title'],
    );
    expect(
      Song.fromJson({...song, 'display_title': song['title']}).displayTitle,
      song['title'],
    );
  });

  testWidgets('书架进度条与封面底边重叠', (tester) async {
    final api = CroonApi(Uri.parse('https://example.com'));
    addTearDown(api.close);
    final work = Work.fromJson({'id': 1, 'source_id': 2});
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: WorkCover(api: api, work: work, size: 120, progress: 0.25),
        ),
      ),
    );
    final cover = tester.getRect(find.byType(WorkCover));
    final indicator = find.byType(LinearProgressIndicator);
    final bar = tester.getRect(indicator);
    expect(bar.bottom, cover.bottom);
    expect(bar.width, cover.width);
    expect(tester.getRect(find.text('25%')).bottom, lessThan(bar.top));
    expect(tester.widget<LinearProgressIndicator>(indicator).value, 0.25);
  });

  test('登录后携带鉴权并解析真实作品', () async {
    final calls = <http.Request>[];
    final api = CroonApi(
      Uri.parse('https://example.com/api'),
      client: MockClient((request) async {
        calls.add(request);
        if (request.url.path == '/api/session') {
          expect(jsonDecode(request.body), {
            'handle': 'reader',
            'secret': 'pass',
          });
          return http.Response(
            jsonEncode({
              'token': 'token-1',
              'member': {'id': 3, 'handle': 'reader'},
            }),
            200,
          );
        }
        expect(request.headers['Authorization'], 'Bearer token-1');
        expect(request.url.queryParameters['limit'], '200');
        return http.Response(
          jsonEncode({
            'works': [
              {
                'id': 7,
                'source_id': 2,
                'title': '山野来信',
                'author': '林间',
                'track_count': 3,
                'total_ms': 12000,
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    await api.login('reader', 'pass');
    final rows = await api.list('/works', 'works', query: {'limit': '200'});
    final work = Work.fromJson(rows.single);
    expect(work.id, 7);
    expect(work.title, '山野来信');
    expect(work.trackCount, 3);
    expect(calls.length, 2);
    expect(calls.first.headers['Accept-Language'], croonLocale.toLanguageTag());
    api.close();
  });

  test('修订号冲突保留服务器返回内容', () async {
    final api = CroonApi(
      Uri.parse('https://example.com'),
      client: MockClient((request) async {
        expect(request.method, 'PUT');
        expect(jsonDecode(request.body)['revision'], 4);
        return http.Response(
          jsonEncode({
            'error': {
              'code': 'stale_revision',
              'message': 'another device has a newer position',
            },
            'current': {'track_id': 9, 'revision': 5, 'offset_ms': 3000},
          }),
          409,
        );
      }),
    );
    api.token = 'token';
    await expectLater(
      api.request('PUT', '/works/7/position', body: {'revision': 4}),
      throwsA(
        isA<ApiException>()
            .having((e) => e.status, '状态码', 409)
            .having((e) => e.body?['current']['revision'], '修订号', 5),
      ),
    );
    api.close();
  });

  test('拒绝包含凭据和查询参数的地址', () {
    expect(
      () => CroonApi.parseAddress('http://user:pass@example.com'),
      throwsFormatException,
    );
    expect(
      () => CroonApi.parseAddress('https://example.com/?token=secret'),
      throwsFormatException,
    );
    expect(CroonApi.parseAddress('https://example.com/base/').path, '/base');
  });

  testWidgets('登录界面要求完整信息', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const CroonApp());
    await tester.pumpAndSettle();
    await tester.tap(find.text('登录'));
    await tester.pump();
    expect(find.textContaining('请输入有效的服务器地址'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(4));
  });

  testWidgets('首次打开可以从登录页直接进入离线缓存', (tester) async {
    await tester.pumpWidget(
      CroonApp(
        apiFactory: (_) {
          fail('Guest offline sign-in must not create a server connection');
        },
      ),
    );
    await tester.pumpAndSettle();
    final offline = find.widgetWithText(OutlinedButton, '离线登录');
    await tester.ensureVisible(offline);
    await tester.tap(offline);
    await tester.pump();
    expect(find.text('离线缓存'), findsOneWidget);
  });

  testWidgets('自动登录未完成时可以立即切到已保存账号的离线模式', (tester) async {
    FlutterSecureStorage.setMockInitialValues({
      'croon.session': jsonEncode({
        'address': 'https://example.com',
        'token': 'old-token',
        'remember_token': 'known-device',
        'member': {'id': 3, 'handle': 'reader'},
      }),
    });
    final response = Completer<http.Response>();
    await tester.pumpWidget(
      CroonApp(
        apiFactory: (uri) => CroonApi(
          uri,
          client: MockClient((request) {
            expect(request.url.path, '/session/restore');
            return response.future;
          }),
        ),
      ),
    );
    await tester.pump();
    final offline = find.widgetWithText(OutlinedButton, '离线登录');
    await tester.tap(offline);
    await tester.pump();
    expect(find.text('离线缓存'), findsOneWidget);

    response.complete(
      http.Response(
        jsonEncode({
          'token': 'new-token',
          'member': {'id': 3, 'handle': 'reader'},
        }),
        200,
      ),
    );
    await tester.pump();
    expect(find.text('离线缓存'), findsOneWidget);
  });

  testWidgets('登录页匹配系统首选语言并设置文字方向', (tester) async {
    tester.platformDispatcher.localesTestValue = const [
      Locale('ko', 'KR'),
      Locale('ar', 'EG'),
      Locale('en', 'US'),
    ];
    await tester.pumpWidget(const CroonApp());
    await tester.pumpAndSettle();
    final button = find.text('تسجيل الدخول');
    expect(button, findsOneWidget);
    expect(Directionality.of(tester.element(button)), TextDirection.rtl);
  });

  testWidgets('地区区分繁体中文，不支持的语言回退英语', (tester) async {
    tester.platformDispatcher.localesTestValue = const [Locale('zh', 'HK')];
    await tester.pumpWidget(const CroonApp());
    await tester.pumpAndSettle();
    expect(find.text('登入'), findsOneWidget);

    tester.platformDispatcher.localesTestValue = const [Locale('ko')];
    await tester.pumpAndSettle();
    expect(find.text('Sign in'), findsOneWidget);
  });

  testWidgets('设置语言后立即更新界面和请求并记住选择', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final headers = <String?>[];
    late CroonApi api;
    final app = CroonApp(
      apiFactory: (uri) => api = CroonApi(
        uri,
        client: MockClient((request) async {
          headers.add(request.headers['Accept-Language']);
          final data = switch (request.url.path) {
            '/session' || '/session/restore' => {
              'token': 'access',
              'remember_token': 'remembered-device',
              'member': {'id': 1, 'handle': 'reader'},
            },
            _ => <String, Object>{},
          };
          return http.Response(jsonEncode(data), 200);
        }),
      ),
    );
    final select = find.byType(DropdownButtonFormField<String>);
    Future<void> pick(String label) async {
      await tester.tap(select);
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'example.com');
    await tester.enterText(find.byType(TextField).at(2), 'reader');
    await tester.enterText(find.byType(TextField).at(3), 'pwd');
    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    final preferences = find.text('外观与语言');
    expect(
      tester.getTopLeft(find.text('偏好设置')).dy,
      lessThan(tester.getTopLeft(preferences).dy),
    );
    expect(find.text('切换账号'), findsOneWidget);
    expect(find.text('界面语言'), findsNothing);
    await tester.tap(preferences);
    await tester.pumpAndSettle();
    expect(find.text('界面语言'), findsOneWidget);

    await pick('English');
    expect(find.text('Interface language'), findsOneWidget);
    await api.get('/about');
    expect(headers.last, 'en');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Appearance and language'));
    await tester.pumpAndSettle();
    expect(find.text('Interface language'), findsOneWidget);
    expect(
      tester
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .value,
      'en',
    );

    await pick('Follow system');
    expect(find.text('界面语言'), findsOneWidget);
    await api.get('/about');
    expect(headers.last, 'zh-Hans');
  });

  testWidgets('外观可手动切换、记住选择并重新跟随系统', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final dispatcher = tester.platformDispatcher;
    addTearDown(dispatcher.clearPlatformBrightnessTestValue);
    dispatcher.platformBrightnessTestValue = Brightness.dark;
    final selector = find.byType(SegmentedButton<ThemeMode>);
    Brightness brightness() => Theme.of(tester.element(selector)).brightness;

    final app = CroonApp(
      apiFactory: (uri) => CroonApi(
        uri,
        client: MockClient((request) async {
          final payload = switch (request.url.path) {
            '/session' || '/session/restore' => {
              'token': 'abc',
              'remember_token': 'remembered-device',
              'member': {'id': 1, 'handle': 'reader'},
            },
            '/about' => {'version': '1.2.3'},
            _ => <String, Object>{},
          };
          return http.Response(jsonEncode(payload), 200);
        }),
      ),
    );
    Future<void> openSettings() async {
      await tester.tap(find.text('设置').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('外观与语言'));
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    expect(selector, findsNothing);
    await tester.enterText(find.byType(TextField).at(0), 'example.com');
    await tester.enterText(find.byType(TextField).at(2), 'reader');
    await tester.enterText(find.byType(TextField).at(3), 'pwd');
    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();
    await openSettings();
    expect(brightness(), Brightness.dark);
    expect(Theme.of(tester.element(selector)).colorScheme.primary, const Color(0xff76daba));

    await tester.tap(find.text('浅色'));
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.light);
    expect(Theme.of(tester.element(selector)).colorScheme.primary, const Color(0xff107456));

    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    dispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.dark);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    expect(find.text('登录'), findsNothing);
    expect(
      Navigator.of(tester.element(find.byType(NavigationBar))).canPop(),
      isFalse,
    );
    await openSettings();
    expect(brightness(), Brightness.dark);
    expect(tester.widget<SegmentedButton<ThemeMode>>(selector).selected, {
      ThemeMode.dark,
    });

    await tester.tap(find.text('自动'));
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.light);
    dispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.dark);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    PackageInfo.setMockInitialValues(
      appName: '沐声',
      packageName: 'croon',
      version: '4.5.6',
      buildNumber: '27',
      buildSignature: '',
    );
    final about = find.text('关于');
    await tester.drag(find.byType(ListView).last, const Offset(0, -420));
    await tester.pumpAndSettle();
    await tester.tap(about);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, '4.5.6'), findsOneWidget);
    expect(find.widgetWithText(ListTile, '1.2.3'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    final account = find.text('切换账号');
    await tester.ensureVisible(account);
    await tester.tap(account);
    await tester.pumpAndSettle();
    final signOut = find.text('退出当前账号');
    await tester.ensureVisible(signOut);
    await tester.tap(signOut);
    await tester.pumpAndSettle();
    expect(find.text('确认退出'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('添加服务器'), findsOneWidget);
    await tester.ensureVisible(signOut);
    await tester.tap(signOut);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认退出'));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    expect(find.text('登录'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField).at(0)).controller!.text,
      'example.com',
    );
    // The password is remembered, so signing back in needs no retyping.
    expect(
      tester.widget<TextField>(find.byType(TextField).at(3)).controller!.text,
      'pwd',
    );
  });
  testWidgets('有声书和音乐历史显示设备与播放应用图标', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final client = MockClient((request) async {
      Object data = {};
      if (request.url.path == '/session') {
        data = {
          'token': 'token',
          'member': {'id': 1, 'handle': 'reader'},
        };
      } else if (request.url.path == '/recent') {
        final music = request.url.queryParameters['content_type'] == 'music';
        data = {
          'items': [
            {
              'work': {
                'id': music ? 2 : 1,
                'source_id': 1,
                'title': music ? '测试专辑' : '测试有声书',
                'content_type': music ? 'music' : 'audiobook',
              },
              if (music) 'song': {'id': 3, 'work_id': 2, 'title': '测试歌曲'},
              'position': music
                  ? {'platform': 'Mac', 'device_name': ' VS CODE '}
                  : {'platform': 'Android', 'client_type': 'croon'},
            },
          ],
        };
      }
      return http.Response(
        jsonEncode(data),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    await tester.pumpWidget(
      CroonApp(apiFactory: (uri) => CroonApi(uri, client: client)),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'https://example.com');
    await tester.enterText(find.byType(TextField).at(2), 'reader');
    await tester.enterText(find.byType(TextField).at(3), 'password');
    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    final history = find.text('收听历史');
    await tester.scrollUntilVisible(history, 250);
    await tester.tap(history);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Android'), findsOneWidget);
    expect(find.byTooltip('沐声'), findsOneWidget);
    expect(find.byType(ExpansionTile), findsOneWidget);

    await tester.tap(find.widgetWithText(Tab, '音乐'));
    await tester.pumpAndSettle();
    expect(find.text('测试歌曲'), findsOneWidget);
    expect(find.byTooltip('Mac'), findsOneWidget);
    expect(find.byTooltip('VS Code'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('登录后展示服务端作品并加载章节', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final requests = <String>[];
    var subscribed = false;
    var showMusicPlaylist = false;
    var seriesTitle = '测试系列';
    const musicSongs = [
      {
        'id': 10,
        'work_id': 8,
        'title': '歌手 - 真实歌曲_H',
        'album_title': '真实专辑',
        'album_key': 'shared-album',
        'album_artist': '专辑歌手',
        'artist': '歌手',
      },
      {
        'id': 11,
        'work_id': 12,
        'title': '另一首歌曲',
        'album_title': '真实专辑',
        'album_key': 'shared-album',
        'artist': '歌手',
      },
    ];
    const seriesBook = {
      'id': 13,
      'source_id': 2,
      'title': '系列作品',
      'collection_id': 9,
      'content_type': 'audiobook',
    };
    const longSource = '这是一个特别长的有声书媒体源名称';
    final sources = <Map<String, dynamic>>[
      {
        'id': 2,
        'title': longSource,
        'kind': 'local',
        'root_path': '/audiobooks',
        'content_type': 'audiobook',
        'layout': 'book',
        'enabled': true,
      },
    ];
    final mock = MockClient((request) async {
      requests.add('${request.method} ${request.url.path}');
      Object data;
      switch (request.url.path) {
        case '/session':
          data = {
            'token': 'abc',
            'member': {'id': 1, 'handle': 'reader', 'admin': true},
          };
        case '/me':
          data = {'id': 1, 'handle': 'reader', 'admin': true};
        case '/collections':
          data = {
            'collections': [
              {'id': 9, 'title': seriesTitle},
            ],
          };
        case '/collections/9/works':
          data = {
            'works': [seriesBook],
            'total': 1,
          };
        case '/collections/9':
          expect(request.method, 'PATCH');
          seriesTitle = jsonDecode(request.body)['title'] as String;
          return http.Response('', 204);
        case '/works':
          data = {
            'works': [
              {
                'id': 7,
                'source_id': 2,
                'title': '真实作品',
                'author': '作者',
                'track_count': 1,
                'content_type': 'audiobook',
                'shelf_progress': {'chapter_ordinal': 1, 'offset_ms': 38000},
              },
              {
                'id': 8,
                'source_id': 3,
                'title': '真实专辑',
                'author': '歌手',
                'content_type': 'music',
                'track_count': 1,
              },
              seriesBook,
            ],
            'total': 3,
          };
        case '/works/7/bookmarks':
          data = {'bookmarks': []};
        case '/works/7':
          expect(request.method, 'PATCH');
          data = {
            'id': 7,
            'source_id': 2,
            'track_count': 1,
            ...jsonDecode(request.body) as Map<String, dynamic>,
          };
        case '/works/7/read-marks':
          data = {
            'track_ids': request.method == 'PUT' ? [9] : [],
          };
        case '/works/7/read-marks/9':
          expect(request.method, 'PUT');
          return http.Response('', 204);
        case '/works/7/tracks':
          expect(request.url.queryParameters['limit'], '200');
          data = {
            'tracks': [
              {'id': 9, 'title': '第一章', 'duration_ms': 60000},
            ],
          };
        case '/recent':
          data = {'items': [], 'total': 0};
        case '/favorites':
          data = {'works': [], 'total': 0};
        case '/library/sources':
          if (request.method == 'POST') {
            sources.add({
              'id': 3,
              ...jsonDecode(request.body) as Map<String, dynamic>,
            });
          }
          data = {'sources': sources};
        case '/library/sources/3/scan':
          expect(request.url.queryParameters['mode'], 'full');
          data = {'works': 1, 'tracks': 2, 'skipped': 0};
        case '/library/sources/3/schedule':
          if (request.method == 'PUT') {
            expect(jsonDecode(request.body), {
              'interval_minutes': 2880,
              'auto_scrape': true,
            });
          }
          data = {'interval_minutes': 360, 'auto_scrape': false};
        case '/library/sources/3':
          if (request.method == 'PATCH') {
            sources[1].addAll(jsonDecode(request.body) as Map<String, dynamic>);
          } else if (request.method == 'DELETE') {
            sources.removeLast();
          }
          data = {};
        case '/playlists':
          if (request.method == 'POST') {
            expect(jsonDecode(request.body), {
              'title': '通勤歌单',
              'content_type': 'music',
            });
            data = {'id': 5};
          } else {
            data = {
              'playlists': [
                if (showMusicPlaylist)
                  {
                    'id': 5,
                    'title': '通勤歌单',
                    'content_type': 'music',
                    'item_count': 2,
                  },
              ],
            };
          }
        case '/playlists/5':
          data = {'songs': musicSongs};
        case '/playlists/5/tracks/10':
        case '/playlists/5/tracks/11':
          return http.Response('', 204);
        case '/podcasts':
          if (request.method == 'POST') {
            subscribed = true;
            data = {'id': 9};
          } else {
            data = {
              'feeds': [
                if (subscribed) {'id': 9, 'title': '播客测试频道'},
              ],
            };
          }
        case '/podcasts/episodes':
          data = {'episodes': []};
        case '/podcasts/9/episodes':
          data = {
            'episodes': [
              {
                'id': 20,
                'feed_id': 9,
                'feed_title': '播客测试频道',
                'title': '播客测试节目',
                'downloaded': false,
              },
            ],
          };
        case '/music/songs':
          final params = request.url.queryParameters;
          if (params.containsKey('album_key')) {
            expect(params['album_key'], 'shared-album');
          }
          final offset = int.parse(params['offset'] ?? '0');
          data = {
            'songs': musicSongs.skip(offset).take(1).toList(),
            'total': 2,
          };
        case '/music/artists':
          data = {
            'artists': [
              {'name': '歌手', 'album_count': 1, 'track_count': 1},
            ],
            'total': 1,
          };
        case '/stats':
          data = {'works': 1, 'tracks': 1, 'sources': 1};
        default:
          return http.Response('', 404);
      }
      return http.Response(
        jsonEncode(data),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    await tester.pumpWidget(
      CroonApp(apiFactory: (uri) => CroonApi(uri, client: mock)),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'https://example.com');
    await tester.enterText(find.byType(TextField).at(2), 'reader');
    await tester.enterText(find.byType(TextField).at(3), 'password');
    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();
    expect(find.textContaining('欢迎回来'), findsOneWidget);
    expect(find.textContaining('沐声，'), findsOneWidget);
    // 首页不再有搜索栏，搜索入口在媒体库页头。
    await tester.tap(find.text('媒体库').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('搜索'));
    await tester.pumpAndSettle();
    final search = find.byType(TextField);
    final source = find.byTooltip('媒体源');
    final openSearch = find.byTooltip('搜索');
    final mediaType = find.byTooltip('内容类型');
    Future<void> selectMediaType(String name) async {
      await tester.tap(mediaType);
      await tester.pumpAndSettle();
      final item = find.widgetWithText(PopupMenuItem<String>, name);
      expect(
        tester.getRect(item).top,
        greaterThan(tester.getRect(mediaType).bottom),
      );
      await tester.tap(item);
      await tester.pumpAndSettle();
    }

    void expectFiltersOnOneRow() {
      // 只有一个媒体源时不显示来源下拉，内容类型留在页头，搜索按钮在下一行。
      final heading = tester.getRect(find.byType(ScrollTopTitle).first);
      final selector = tester.getRect(mediaType);
      expect(heading.right, lessThanOrEqualTo(selector.left));
      expect(heading.center.dy, closeTo(selector.center.dy, 1));
      final searchRect = tester.getRect(openSearch);
      expect(searchRect.top, greaterThan(selector.bottom));
    }

    expect(source, findsNothing);

    expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
    final priorSearches = requests
        .where((entry) => entry == 'GET /works')
        .length;
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'zhong',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      requests.where((entry) => entry == 'GET /works'),
      hasLength(priorSearches),
    );
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '中文',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(
      requests.where((entry) => entry == 'GET /works'),
      hasLength(priorSearches + 1),
    );
    expect(tester.widget<TextField>(search).controller!.text, '中文');
    expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
    await tester.tap(find.byTooltip('清除搜索'));
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(search, findsNothing);
    await tester.binding.setSurfaceSize(const Size(320, 844));
    await tester.pumpAndSettle();
    expectFiltersOnOneRow();
    await tester.binding.setSurfaceSize(const Size(1100, 844));
    await tester.pumpAndSettle();
    expectFiltersOnOneRow();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    expect(find.text('外观与语言'), findsOneWidget);
    await tester.tap(find.text('媒体源'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('添加媒体源'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).at(0), '新媒体源');
    await tester.enterText(find.byType(TextFormField).at(1), '/new-books');
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('新媒体源'), findsOneWidget);
    // 有了第二个媒体源，媒体库页头重新出现来源下拉，并排在内容类型左边。
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('媒体库').last);
    await tester.pumpAndSettle();
    expect(source, findsOneWidget);
    expect(
      tester.getRect(source).right,
      lessThan(tester.getRect(mediaType).left),
    );
    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('媒体源'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(PopupMenuButton<String>).last);
    await tester.pumpAndSettle();
    expect(find.text('全量扫描'), findsOneWidget);
    await tester.tapAt(const Offset(8, 10));
    await tester.pumpAndSettle();
    expect(find.text('全量扫描'), findsNothing);
    await tester.tap(find.byType(PopupMenuButton<String>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('全量扫描'));
    await tester.pumpAndSettle();
    expect(requests, contains('POST /library/sources/3/scan'));
    await tester.tap(find.byType(PopupMenuButton<String>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('定时扫描'));
    await tester.pumpAndSettle();
    expect(find.text('6'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).first, '2');
    await tester.tap(find.text('小时').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('天').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('扫描后自动增量刮削'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(requests, contains('PUT /library/sources/3/schedule'));
    expect(find.text('定时扫描设置已保存'), findsOneWidget);

    await tester.tap(find.byType(PopupMenuButton<String>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, '改名后的媒体源');
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('改名后的媒体源'), findsOneWidget);

    await tester.tap(find.byType(PopupMenuButton<String>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();
    expect(find.text('改名后的媒体源'), findsNothing);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    final bookmarks = find.text('书签');
    await tester.ensureVisible(bookmarks);
    await tester.pumpAndSettle();
    await tester.tap(bookmarks);
    await tester.pumpAndSettle();
    await tester.tap(find.text('真实作品'));
    await tester.pumpAndSettle();
    expect(find.text('暂无书签'), findsOneWidget);
    expect(requests, contains('GET /works/7/bookmarks'));
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('媒体库').last);
    await tester.pumpAndSettle();
    expect(find.text('真实作品'), findsWidgets);
    expect(find.text('0%'), findsOneWidget);
    expect(find.text('第 1 集 · 00:38'), findsNothing);
    final progressCover = find.ancestor(
      of: find.text('0%'),
      matching: find.byType(WorkCover),
    );
    final seriesCover = find.descendant(
      of: find
          .ancestor(of: find.text('测试系列'), matching: find.byType(InkWell))
          .first,
      matching: find.byType(WorkCover),
    );
    expect(tester.getSize(progressCover), tester.getSize(seriesCover));
    final bookCover = tester.getSize(progressCover);
    expect(bookCover.width / bookCover.height, closeTo(0.75, 0.02));
    expect(find.text('系列'), findsOneWidget);
    expect(find.text('作者'), findsNothing);

    await tester.tap(find.text('真实作品').last);
    await tester.pumpAndSettle();
    expect(find.text('第一章'), findsNothing);
    expect(find.text('第 1 集'), findsOneWidget);
    expect(requests, contains('GET /works/7/tracks'));
    expect(requests, contains('GET /works'));
    expect(find.text('继续收听'), findsOneWidget);
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑资料'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, '新作品名');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('新作品名'), findsWidgets);
    expect(requests, contains('PATCH /works/7'));
    final markThrough = find.text('按集数标记已读');
    expect(markThrough, findsNothing);
    await tester.ensureVisible(find.byTooltip('编辑'));
    await tester.tap(find.byTooltip('编辑'));
    await tester.pumpAndSettle();
    expect(find.text('全部已读'), findsOneWidget);
    expect(find.text('全部未读'), findsOneWidget);
    await tester.ensureVisible(markThrough);
    await tester.tap(markThrough);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '1');
    await tester.tap(find.text('标记已读').last);
    await tester.pumpAndSettle();
    final readMark = find.byWidgetPredicate(
      (w) => w is Icon && w.semanticLabel == '已读',
    );
    expect(readMark, findsOneWidget);
    expect(requests, contains('PUT /works/7/read-marks/9'));
    for (final action in ['全部未读', '全部已读']) {
      await tester.ensureVisible(find.text(action).first);
      await tester.tap(find.text(action).first);
      await tester.pumpAndSettle();
      expect(readMark, action == '全部已读' ? findsOneWidget : findsNothing);
    }
    expect(
      requests,
      containsAll(['DELETE /works/7/read-marks', 'PUT /works/7/read-marks']),
    );
    ScaffoldMessenger.of(
      tester.element(find.byType(WorkPage)),
    ).clearSnackBars();
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    final series = find.text('测试系列');
    await tester.ensureVisible(series);
    await tester.tap(series);
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).last, '改名后的系列');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('改名后的系列'), findsOneWidget);
    expect(requests, contains('PATCH /collections/9'));
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await selectMediaType('音乐');
    expect(find.text('真实歌曲'), findsOneWidget);
    expect(find.text('播放全部'), findsOneWidget);
    expect(find.text('全部歌曲'), findsNothing);
    // 音乐下没有媒体源，下拉同样不显示。
    expect(source, findsNothing);
    expect(find.text('真实作品'), findsNothing);
    expect(requests, contains('GET /music/songs'));
    final songFilter = find.widgetWithText(TextButton, '歌曲');
    final playlistFilter = find.widgetWithText(TextButton, '歌单');
    for (final width in [360.0, 320.0]) {
      await tester.binding.setSurfaceSize(Size(width, 844));
      await tester.pumpAndSettle();
      expect(search, findsNothing);
      expect(
        tester.getRect(playlistFilter).right,
        lessThan(tester.getRect(openSearch).left),
      );
      expect(
        tester.getRect(playlistFilter).right,
        lessThan(tester.getRect(openSearch).left),
      );
      expect(
        tester.getCenter(openSearch).dy,
        closeTo(tester.getCenter(songFilter).dy, 1),
      );
      expect(tester.getSize(songFilter).width, greaterThanOrEqualTo(42));
      final playAll = tester.getRect(find.text('播放全部'));
      final select = tester.getRect(find.text('选择'));
      final divider = tester.getRect(
        find.byKey(const ValueKey('song-action-divider')),
      );
      expect(playAll.left, lessThan(42));
      expect(playAll.right, lessThan(divider.left));
      expect(divider.right, lessThan(select.left));
      expect(select.left - playAll.right, lessThan(24));
    }
    expect(find.text('歌手 · 真实专辑'), findsNothing);
    await tester.tap(openSearch);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
    await tester.enterText(search, '真实歌曲');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(search, findsNothing);
    await tester.tap(openSearch);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller!.text, '真实歌曲');
    await tester.tap(find.byTooltip('清除搜索'));
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(search, findsNothing);
    expect(tester.takeException(), isNull);
    final songActions = find.byTooltip('歌曲操作').first;
    await tester.ensureVisible(songActions);
    await tester.tap(songActions);
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加到歌单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建歌单'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).last, '通勤歌单');
    await tester.tap(find.text('创建'));
    await tester.pumpAndSettle();
    expect(
      requests,
      containsAllInOrder(['POST /playlists', 'PUT /playlists/5/tracks/10']),
    );
    final select = find.widgetWithText(TextButton, '选择');
    await tester.ensureVisible(select);
    await tester.tap(select);
    await tester.pumpAndSettle();
    expect(find.text('播放全部'), findsNothing);
    expect(find.byKey(const ValueKey('song-action-divider')), findsNothing);
    expect(
      tester.getTopLeft(find.text('全选')).dx,
      lessThan(tester.getTopLeft(find.text('完成')).dx),
    );
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加到歌单 (2)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建歌单'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).last, '通勤歌单');
    await tester.tap(find.text('创建'));
    await tester.pumpAndSettle();
    expect(
      requests,
      containsAllInOrder([
        'POST /playlists',
        'PUT /playlists/5/tracks/10',
        'PUT /playlists/5/tracks/11',
      ]),
    );
    await tester.binding.setSurfaceSize(const Size(1100, 844));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextButton, '专辑'), findsNothing);
    await tester.tap(find.widgetWithText(TextButton, '歌手'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '歌手'));
    await tester.pumpAndSettle();
    expect(find.text('真实歌曲'), findsOneWidget);
    expect(find.text('全部歌曲'), findsOneWidget);
    await tester.tap(find.byTooltip('显示内容'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部专辑'));
    await tester.pumpAndSettle();
    expect(find.text('真实专辑'), findsOneWidget);
    expect(find.textContaining('专辑歌手'), findsOneWidget);
    final artistRoute = ModalRoute.of(tester.element(find.text('真实专辑')));
    await tester.tap(find.text('真实专辑'));
    await tester.pumpAndSettle();
    expect(find.text('真实歌曲'), findsOneWidget);
    expect(find.text('另一首歌曲'), findsOneWidget);
    expect(ModalRoute.of(tester.element(find.text('真实歌曲'))), same(artistRoute));
    await tester.tap(find.text('真实专辑'));
    await tester.pumpAndSettle();
    expect(find.text('全部专辑'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    showMusicPlaylist = true;
    await tester.binding.setSurfaceSize(const Size(416, 720));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '歌单'));
    await tester.pumpAndSettle();
    final selectedColor = Theme.of(
      tester.element(playlistFilter),
    ).colorScheme.primaryContainer;
    final capsule = find.descendant(
      of: playlistFilter,
      matching: find.byWidgetPredicate(
        (widget) => widget is Material && widget.color == selectedColor,
      ),
    );
    expect(tester.getSize(capsule).width, 50);
    final playlist = find.text('通勤歌单');
    final route = ModalRoute.of(tester.element(playlist));
    await tester.tap(playlist);
    await tester.pumpAndSettle();
    expect(ModalRoute.of(tester.element(find.text('真实歌曲'))), same(route));
    expect(find.text('播放全部'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.binding.setSurfaceSize(const Size(320, 844));
    await tester.pumpAndSettle();
    await selectMediaType('播客');
    expect(find.text('最新节目'), findsOneWidget);
    await tester.tap(find.byTooltip('订阅'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField).last,
      'https://example.com/rss',
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, '订阅'),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests, contains('GET /podcasts/9/episodes'));
    expect(find.text('播客测试节目'), findsOneWidget);
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '播客测试节目')).onTap,
      isNotNull,
    );
  });
  testWidgets('宽窗口使用侧边导航栏，窄窗口使用底部导航栏', (tester) async {
    final app = CroonApp(
      apiFactory: (uri) => CroonApi(
        uri,
        client: MockClient((request) async {
          final payload = switch (request.url.path) {
            '/session' => {
              'token': 'access',
              'member': {'id': 1, 'handle': 'reader'},
            },
            _ => <String, Object>{},
          };
          return http.Response(jsonEncode(payload), 200);
        }),
      ),
    );
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 800);
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'example.com');
    await tester.enterText(find.byType(TextField).at(2), 'reader');
    await tester.enterText(find.byType(TextField).at(3), 'pwd');
    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.text('沐声'), findsOneWidget);
    expect(find.widgetWithText(ListTile, '媒体库'), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    // 底部页签保持紧凑，避免在屏幕下沿浪费空间。
    final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(bar.height, 58);
    expect(bar.labelPadding, const EdgeInsets.only(top: 2));
  });

  testWidgets('桌面小窗切换后进度条仍有 Overlay', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    const manager = MethodChannel('window_manager');
    const native = MethodChannel('croon/desktop_window');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var size = const Size(1100, 720);
    messenger.setMockMethodCallHandler(native, (_) async => null);
    messenger.setMockMethodCallHandler(manager, (call) async {
      if (call.method == 'setBounds') {
        size = Size(
          call.arguments['width'] as double? ?? size.width,
          call.arguments['height'] as double? ?? size.height,
        );
      }
      return call.method == 'getBounds'
          ? {'x': 0.0, 'y': 0.0, 'width': size.width, 'height': size.height}
          : null;
    });
    final window = DesktopWindow.instance;
    addTearDown(() async {
      await window.setMode(DesktopWindowMode.normal);
      messenger.setMockMethodCallHandler(manager, null);
      messenger.setMockMethodCallHandler(native, null);
      debugDefaultTargetPlatformOverride = null;
      await tester.binding.setSurfaceSize(null);
    });
    await tester.binding.setSurfaceSize(size);
    await tester.pumpWidget(
      CroonApp(
        apiFactory: (uri) => CroonApi(
          uri,
          client: MockClient(
            (request) async => http.Response(
              jsonEncode(
                request.url.path == '/session'
                    ? {
                        'token': 'token',
                        'member': {'id': 1, 'handle': 'reader'},
                      }
                    : <String, Object>{},
              ),
              200,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'example.com');
    await tester.enterText(find.byType(TextField).at(2), 'reader');
    await tester.enterText(find.byType(TextField).at(3), 'pwd');
    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();

    for (final mode in [
      DesktopWindowMode.mini,
      DesktopWindowMode.micro,
      DesktopWindowMode.mini,
      DesktopWindowMode.normal,
    ]) {
      await tester.runAsync(() => window.setMode(mode));
      await tester.binding.setSurfaceSize(size);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      if (mode == DesktopWindowMode.mini) {
        expect(find.byType(Slider), findsOneWidget);
        expect(Overlay.maybeOf(tester.element(find.byType(Slider))), isNotNull);
      }
    }

    expect(find.byType(ClientShell), findsOneWidget);
    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('桌面窗口'));
    await tester.pumpAndSettle();
    final small = tester.getCenter(find.text('小窗模式'));
    final tiny = tester.getCenter(find.text('小小窗模式'));
    expect(small.dy, closeTo(tiny.dy, 1));
    expect(small.dx, lessThan(tiny.dx));
    expect(find.text('每次询问'), findsOneWidget);
    await tester.binding.setSurfaceSize(DesktopWindow.normalMinimum);
    await tester.pumpAndSettle();
    final closing = window.close();
    await tester.pumpAndSettle();
    expect(find.text('关闭 沐声'), findsOneWidget);
    final dialog = find.byType(Dialog);
    expect(
      find.descendant(of: dialog, matching: find.byType(BackdropFilter)),
      findsOneWidget,
    );
    final cancel = tester.getCenter(find.text('取消'));
    final minimize = tester.getCenter(find.text('最小化'));
    final exit = tester.getCenter(find.text('退出'));
    expect(cancel.dy, closeTo(minimize.dy, 1));
    expect(minimize.dy, closeTo(exit.dy, 1));
    expect(cancel.dx, lessThan(minimize.dx));
    expect(minimize.dx, lessThan(exit.dx));
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await closing;
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('保存多个服务器并可切换到指定账号的离线缓存', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final restoredHosts = <String>[];
    final app = CroonApp(
      apiFactory: (uri) => CroonApi(
        uri,
        client: MockClient((request) async {
          if (request.url.path == '/session/restore') {
            restoredHosts.add(uri.host);
          }
          final payload = switch (request.url.path) {
            '/session' || '/session/restore' => {
              'token': 'access',
              'remember_token': 'device',
              'member': {'id': 1, 'handle': uri.host},
            },
            _ => <String, Object>{},
          };
          return http.Response(jsonEncode(payload), 200);
        }),
      ),
    );

    Future<void> signIn(String host) async {
      await tester.enterText(find.byType(TextField).at(0), host);
      await tester.enterText(find.byType(TextField).at(2), host);
      await tester.enterText(find.byType(TextField).at(3), 'password');
      await tester.tap(find.text('登录'));
      await tester.pumpAndSettle();
    }

    Future<void> openAccountPage() async {
      await tester.tap(find.text('设置').last);
      await tester.pumpAndSettle();
      final button = find.text('切换账号');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    await signIn('first.example');
    await openAccountPage();
    await tester.tap(find.text('添加服务器'));
    await tester.pumpAndSettle();
    await signIn('second.example');
    await openAccountPage();
    final first = find.widgetWithText(ListTile, 'first.example');
    expect(first, findsOneWidget);
    expect(find.text('second.example'), findsOneWidget);
    await tester.tap(find.text('离线登录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('first.example').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('离线缓存'), findsOneWidget);
    expect(restoredHosts, isEmpty);
    // Offline keeps only the library and settings tabs.
    expect(find.byType(NavigationDestination), findsNWidgets(2));
    expect(find.text('主页'), findsNothing);
    await tester.tap(find.text('设置').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('缓存管理'), findsNothing);
    // 「切换账号」在「更多设置」分组里，离线模式下要先滚到底部。
    final settingsScroll = find.byType(ListView).last;
    await tester.dragUntilVisible(
      find.text('切换账号'),
      settingsScroll,
      const Offset(0, -120),
    );
    // 离线库里有常驻的加载指示器，不能用 pumpAndSettle。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.tap(find.text('切换账号'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.tap(find.text('first.example'));
    await tester.pumpAndSettle();
    expect(find.textContaining('欢迎回来'), findsOneWidget);
    expect(restoredHosts, ['first.example']);
  });
  test('收藏列表按服务端分页读取', () async {
    final offsets = <String>[];
    final api = CroonApi(
      Uri.parse('https://example.com'),
      client: MockClient((request) async {
        final offset = request.url.queryParameters['offset']!;
        offsets.add(offset);
        final item = int.parse(offset) + 1;
        return http.Response(
          jsonEncode({
            'works': [
              {'id': item},
            ],
            'total': 3,
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    api.token = 'token';
    final rows = await api.listAll('/favorites', 'works', pageSize: 1);
    expect(rows.map((row) => row['id']), [1, 2, 3]);
    expect(offsets, ['0', '1', '2']);
    api.close();
  });

  test('音频鉴权地址在原生端不包含令牌', () {
    final api = CroonApi(Uri.parse('https://example.com/base'));
    api.token = 'secret';
    expect(
      api.audioUri(5).toString(),
      'https://example.com/base/tracks/5/audio',
    );
    expect(api.authorization['Authorization'], 'Bearer secret');
    api.close();
  });
}
