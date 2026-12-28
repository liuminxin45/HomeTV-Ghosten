import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/cloud.dart';
import 'package:ghosten_player/pages_tv/living/cloud_catalog.dart';
import 'package:ghosten_player/pages_tv/living/cloud_dav.dart';
import 'package:ghosten_player/pages_tv/living/cloud_library.dart';
import 'package:ghosten_player/pages_tv/living/cloud_wall.dart';

const _files = [
  CloudEntry('动漫/星球/Season 02/星球.S02E01.WEB-DL.mkv'),
  CloudEntry('动漫/星球/Season 01/星球.S01E10.mkv'),
  CloudEntry('动漫/星球/Season 01/02.mkv'),
  CloudEntry('动漫/星球/Season 01/02.srt'),
  CloudEntry('动漫/星球/Season 01/星球.S01E01.mkv'),
  CloudEntry('动漫/星球/tvshow.nfo'),
  CloudEntry('动漫/星球/Poster.JPG'),
  CloudEntry('剧集/海港第二季第十二集.mkv'),
  CloudEntry('剧集/海港第二季第六集.mkv'),
  CloudEntry('电影/春.1080p.BluRay.mp4'),
  CloudEntry('电影/春.1080p.BluRay-poster.png'),
  CloudEntry('电影/春.1080p.BluRay.nfo'),
  CloudEntry('另存/春.1080p.BluRay.mp4'),
  CloudEntry('音乐/春.m4a'),
];

class _Fake implements CloudTransport {
  final checked = <String>[];
  @override
  Future<void> check(String path) async => checked.add(path);
  @override
  void close() {}
  @override
  Future<List<CloudEntry>> list(String directory) async => [];
}

void main() {
  final account = CloudAccount('https://cloud.example/影视/', 'user', 'example');
  const total = Duration(minutes: 30);
  test('Groups seasons and sorts episode numbers without coalescing movies from separate directories', () {
    final lib = CloudLibrary(account, _files);
    final catalog = lib.catalog;
    expect(catalog.all, hasLength(4));
    final anime = catalog.byPath[_files[0].path]!;
    expect(anime.category, '动漫');
    expect(anime.name, '星球');
    expect(anime.parts.map((e) => (e.season, e.number)), [(1, 1), (1, 2), (1, 10), (2, 1)]);
    expect(anime.cover, _files[6].path);
    expect(anime.nfo, _files[5].path);
    final series = catalog.byPath[_files[7].path]!;
    expect(series.name, '海港');
    expect(series.category, '电视剧');
    expect(series.parts.first.label, '第 2 季  ·  第 6 集');
    expect(series.parts.last.number, 12);
    final film = catalog.byPath[_files[9].path]!;
    expect(film.category, '电影');
    expect(film.name, '春');
    expect(film.cover, _files[10].path);
    expect(film.nfo, _files[11].path);
    expect(catalog.byPath[_files[12].path]!.nfo, isNull);
    expect(lib.folder('电影/'), [_files[9]]);
    expect(lib.folder('音乐/'), [_files[13]]);
    expect(lib.search('星球'), hasLength(4));
    expect(lib.search('XQ'), hasLength(4));
  });

  test('Continue, completion, arrivals, and refresh all use scoped file identity', () {
    final lib = CloudLibrary(account, _files);
    lib.record(_files[4], const Duration(seconds: 25), total);
    final anime = lib.catalog.byPath[_files[0].path]!;
    expect(lib.resume(anime, lib.lastPlayed[anime]), _files[4]);
    lib.record(_files[4], total, total);
    expect(lib.resume(anime, lib.lastPlayed[anime]), _files[2]);
    lib.record(_files[0], total, total);
    expect(lib.resume(anime, lib.lastPlayed[anime]), isNull);
    const newFile = CloudEntry('电影/A.mp4');
    final updated = lib.refreshed(account, [newFile, ..._files.reversed]);
    expect(updated.catalog.newest.first.name, 'A');
    expect(updated.refreshed(account, [..._files, newFile]).catalog.newest.first.name, 'A');
    expect(lib.refreshed(account.at('其他/'), _files).lastPlayed, isEmpty);
  });

  test('NFO reads real local fields only and rejects invalid or unsafe markup', () {
    CloudInfo parse(String text) => CloudInfo.parse(utf8.encode(text));
    final item = parse(
      '<movie><title>春</title><year>2019</year><plot>风  吹</plot> '
      '<ratings><rating max="5"><value>4</value></rating></ratings></movie>',
    );
    expect((item.title, item.year, item.plot, item.rating), ('春', '2019', '风 吹', '8.0'));
    expect(parse('<movie><rating>13</rating></movie>').rating, isEmpty);
    expect(parse('<!DOCTYPE movie><movie><title>无</title></movie>').title, isEmpty);
    expect(parse('<bad>').plot, isEmpty);
    expect(CloudInfo.parse(List.filled(131073, 65)).title, isEmpty);
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('living/vault');
  const player = MethodChannel('com.ghosten.player/player');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Future<_Fake> mount(WidgetTester tester, CloudLibrary lib) async {
    String? encoded;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'read') return encoded;
      if (call.method == 'write') encoded = (call.arguments as Map<Object?, Object?>)['value']! as String;
      return null;
    });
    messenger.setMockMethodCallHandler(player, (call) async {
      if (call.method == 'init') throw PlatformException(code: 'unavailable');
      return call.method == 'canPip' ? false : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(player, null);
      tester.view.reset();
    });
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    final fake = _Fake();
    await lib.save();
    await tester.pumpWidget(MaterialApp(home: CloudPage(open: (_) => fake)));
    await tester.pumpAndSettle();
    return fake;
  }

  const ok = LogicalKeyboardKey.select;
  const left = LogicalKeyboardKey.arrowLeft;
  const right = LogicalKeyboardKey.arrowRight;
  const down = LogicalKeyboardKey.arrowDown;
  Future<void> press(WidgetTester tester, List<LogicalKeyboardKey> keys) async {
    for (final key in keys) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }
  }

  testWidgets('Cloud wall responds to direction changes directly, clamps partial rows and restores focus', (
    tester,
  ) async {
    await mount(tester, CloudLibrary(account, [for (var i = 0; i < 13; i++) CloudEntry('影片$i.mp4')]));
    CloudWall wall() => tester.widget<CloudWall>(find.byType(CloudWall));
    expect(wall().selected, 0);
    await press(tester, [right, right, right, down, down]);
    expect(wall().selected, 12);
    await press(tester, [right, ok]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(wall().selected, 12);
    await press(tester, [left, left, left, down]);
    expect(find.text('暂无可续看的影片'), findsOneWidget);
    await press(tester, [down]);
    expect(wall().items.length, 13);
    expect(wall().focused, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Resume a grouped show, select an episode and recheck playback rights on every automatic or manual change',
    (tester) async {
      final lib = CloudLibrary(account, _files);
      lib.record(_files[4], const Duration(minutes: 3), total);
      final fake = await mount(tester, lib);
      await press(tester, [left, down, right, ok]);
      expect(find.text('继续播放'), findsOneWidget);
      await press(tester, [down, down, ok, down, ok]);
      ClipPlayer clip() => tester.widget<ClipPlayer>(find.byType(ClipPlayer));
      expect(clip().subtitleUrl, account.resolve(_files[3].path).toString());
      expect(fake.checked, [_files[2].path]);
      clip().onProgress(total, total);
      clip().onEnded!();
      await tester.pumpAndSettle();
      expect(fake.checked.last, _files[1].path);
      clip().onChannel!(-1);
      await tester.pumpAndSettle();
      expect(fake.checked.last, _files[2].path);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await press(tester, [down, down, down, ok]);
      expect((await CloudLibrary.read())!.autoplay, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
