import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/cloud.dart';
import 'package:ghosten_player/pages_tv/living/cloud_dav.dart';
import 'package:ghosten_player/pages_tv/living/cloud_library.dart';
import 'package:ghosten_player/pages_tv/living/cloud_search.dart';
import 'package:ghosten_player/pages_tv/living/cloud_wall.dart';
import 'package:ghosten_player/pages_tv/living/search_provider.dart';

const _one = CloudEntry('剧集/星球/星球.S01E01.mkv');
const _two = CloudEntry('剧集/星球/星球.S01E02.mkv');
const _sub = CloudEntry('剧集/星球/星球.S01E02.srt');
const _next = CloudEntry('剧集/星球/星球.S02E01.mkv');
const _items = [
  _next,
  _two,
  _one,
  _sub,
  CloudEntry('电影/春.1080p.mp4'),
  CloudEntry('备份/春.1080p.mp4'),
  CloudEntry('音乐/春.m4a'),
  CloudEntry('电影/春.png'),
  CloudEntry('电影/'),
];

class _Transport implements CloudTransport {
  final checked = <String>[];
  @override
  Future<void> check(String path) async => checked.add(path);
  @override
  Future<List<CloudEntry>> list(String directory) => throw StateError('Search must not refresh the source');
  @override
  void close() {}
}

void main() {
  final account = CloudAccount('https://vault.example.org/private-root/', 'viewer', 'sample-secret');
  const total = Duration(minutes: 45);
  const start = Duration(minutes: 7);

  test('Cached cloud matches collapse each show and respect specific filename matches and watch state', () {
    final library = CloudLibrary(account, _items);
    final LocalSearchProvider<CloudEntry> search = CloudSearchProvider(library);
    expect(search.search('  '), isEmpty);
    expect(search.search('星球').single, _one);
    expect(search.search('x Q').single, _one);
    library.record(_two, start, total);
    expect(search.search('星球').single, _two);
    expect(search.search('S01E01').single, _one);
    expect(search.search('星球.S02E01.mkv').single, _next);
    library.record(_two, total, total);
    expect(search.search('星球').single, _next);
    expect(search.search('S01E02').single, _two);
    expect(search.search('srt'), isEmpty);
    expect(search.search('电影'), isEmpty);
  });

  test('Private hits keep separate copies and audio; no account, secret or remote URL leaves the library', () {
    final search = CloudSearchProvider(CloudLibrary(account, _items));
    final copies = search.titles('春');
    expect(copies.map((e) => e.title), ['春', '春', '春']);
    expect(copies.map((e) => e.caption), ['电影', '电影', '音乐']);
    expect(copies.map((e) => e.path).toSet(), hasLength(3));
    final show = search.titles('星球').single;
    expect(show.title, '星球');
    expect(show.caption, contains('3 集'));
    for (final hit in [...copies, show]) {
      final text = [hit.path, hit.caption, hit.title].join(' ');
      for (final sensitive in [account.user, account.password, account.root.host, 'private-root', 'https://']) {
        expect(text, isNot(contains(sensitive)));
      }
    }
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const vault = MethodChannel('living/vault');
  const player = MethodChannel('com.ghosten.player/player');
  String? snapshot;
  setUp(() {
    snapshot = null;
    messenger.setMockMethodCallHandler(vault, (call) async {
      final param = call.arguments;
      final key = call.method == 'write' ? (param as Map<Object?, Object?>)['key'] : param;
      expect(key, 'living.cloud.webdav.v1');
      if (call.method == 'write') snapshot = (param as Map<Object?, Object?>)['value']! as String;
      if (call.method == 'read') return snapshot;
      return null;
    });
    messenger.setMockMethodCallHandler(player, (call) async {
      if (call.method == 'init') throw PlatformException(code: 'unavailable');
      return call.method == 'canPip' ? false : null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(vault, null);
    messenger.setMockMethodCallHandler(player, null);
  });
  Future<void> open(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('搜索结果'))));
    final nav = Navigator.of(tester.element(find.text('搜索结果')));
    nav.push<void>(MaterialPageRoute<void>(builder: (_) => page));
    await tester.pumpAndSettle();
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  testWidgets('External search opens the selected detail, checks rights for playback, and returns directly to search', (
    tester,
  ) async {
    final lib = CloudLibrary(account, _items)..record(_two, start, total);
    await lib.save();
    final hit = CloudSearchProvider(lib).titles('星球').single;
    final remote = _Transport();
    await open(tester, CloudPage(initialPath: hit.path, open: (_) => remote));
    expect(find.text('继续播放'), findsOneWidget);
    expect(find.byType(CloudWall), findsNothing);
    expect(find.textContaining('第 2 集'), findsOneWidget);
    expect(remote.checked, isEmpty);
    await press(tester, LogicalKeyboardKey.select);
    final clip = tester.widget<ClipPlayer>(find.byType(ClipPlayer));
    expect(remote.checked, [_two.path]);
    expect(clip.asset, account.resolve(_two.path).toString());
    expect(clip.subtitleUrl, account.resolve(_sub.path).toString());
    expect(clip.headers, account.headers);
    expect(clip.start, start);
    clip.onProgress(const Duration(minutes: 9), total);
    await back(tester);
    expect((await CloudLibrary.read())!.position(_two), const Duration(minutes: 9));
    for (final key in [LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.select]) {
      await press(tester, key);
    }
    expect(find.text('选集'), findsOneWidget);
    await back(tester);
    expect(find.text('继续播放'), findsOneWidget);
    await back(tester);
    expect(find.text('搜索结果'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Stale, non-media or disconnected hits cannot open account setup, private files or an arbitrary URL', (
    tester,
  ) async {
    await CloudLibrary(account, _items).save();
    for (final path in ['https://unrelated.example.org/surprise.mp4', _sub.path, '电影/', 'missing.mp4', _two.path]) {
      if (path == _two.path) snapshot = null;
      await open(tester, CloudPage(initialPath: path, open: (_) => throw StateError('Must not contact the source')));
      expect(find.text('该结果已不可用'), findsOneWidget);
      expect(find.text('连接网盘'), findsNothing);
      expect(find.byType(CloudWall), findsNothing);
      await press(tester, LogicalKeyboardKey.select);
      expect(find.text('搜索结果'), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });
}
