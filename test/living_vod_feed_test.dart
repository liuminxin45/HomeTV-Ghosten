import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/vod.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _address = 'https://example.org/cinema.json';
const _json = '''
{"name":"试映厅","titles":[
  {"id":"alpha","name":"云端","category":"纪录片","year":2026,"rating":8.4,"url":"https://example.org/a.mp4","alternatives":[{"name":"镜像","url":"https://example.org/mirror.mp4"}]},
  {"id":"series","name":"星空","episodes":[
    {"name":"夜空","url":"https://example.org/s1.mp4","subtitle":"https://example.org/sub.srt"},
    {"name":"流星","url":"https://example.org/s2.mp4"}
  ]}
]}
''';
VodSource feed([String id = 'origin']) => VodSource.parse(_json, address: _address, id: id);

void main() {
  const vault = MethodChannel('living/vault');
  const player = MethodChannel('com.ghosten.player/player');
  final memory = <String, String>{};
  final calls = <MethodCall>[];

  Future<void> setup(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    memory.clear();
    calls.clear();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return memory[call.arguments];
      if (call.method == 'delete') {
        memory.remove(call.arguments);
      } else {
        final args = call.arguments as Map<Object?, Object?>;
        memory[args['key']! as String] = args['value']! as String;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(player, (call) async {
      calls.add(call);
      return call.method == 'canPip' ? false : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(vault, null);
      messenger.setMockMethodCallHandler(player, null);
    });
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> open(WidgetTester tester, String name, {String? id, bool play = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        shortcuts: {
          ...WidgetsApp.defaultShortcuts,
          const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
        },
        theme: ThemeData.dark(),
        home: VodPage(member: name, initialId: id, playNow: play),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pump();
    await tester.pump();
    await tester.pump();
  }

  const ok = LogicalKeyboardKey.select;
  const right = LogicalKeyboardKey.arrowRight;
  const left = LogicalKeyboardKey.arrowLeft;
  const down = LogicalKeyboardKey.arrowDown;
  const up = LogicalKeyboardKey.arrowUp;

  test('bundled cinema offers films, backup routes and full episodes', () async {
    const asset = 'assets/living/cinema.json';
    final source = VodSource.parse(await File(asset).readAsString(), address: asset, id: 'cinema');
    expect(source.bundled, isTrue);
    expect(source.titles.any((item) => item.series), isTrue);
    expect(source.titles.any((item) => item.episodes.first.routes.length > 1), isTrue);
    expect(source.titles.map((item) => item.id), everyElement(startsWith('cinema:')));
  });

  test('subscription schema, scoped IDs, private URLs and safe media', () {
    final source = feed();
    final film = source.titles.first;
    expect(film.id, 'origin:alpha');
    expect(film.year, '2026');
    expect(film.rating, '8.4');
    expect(film.category, '纪录片');
    expect(film.episodes.single.routes.length, 2);
    expect(source.titles.last.episodes.first.subtitle, 'https://example.org/sub.srt');
    expect(feed('second').titles.first.id, isNot(film.id));
    for (final bad in [
      'http://example.org/feed',
      'https://user:password@example.org/file',
      'https://localhost/file',
      'https://127.0.0.1/file',
      'https://example.org/file?token=test',
    ]) {
      expect(() => parseVodSourceAddress(bad), throwsFormatException);
    }
    for (final bad in [
      '{"sites":[{"api":"csp_runner"}]}',
      '<html></html>',
      _json.replaceAll('https://', 'file:///'),
      _json.replaceFirst('"series"', '"alpha"'),
    ]) {
      expect(() => VodSource.parse(bad, address: _address, id: 'test'), throwsFormatException);
    }
  });

  test('CMS detail JSON matches alternate routes by episode name and rejects non-direct links', () {
    final result = VodSource.parse(
      jsonEncode({
        'pagecount': '3',
        'list': [
          {
            'vod_id': 15,
            'vod_name': '群山',
            'type_name': '旅行',
            'vod_play_from': r'原画$$$备用',
            'vod_play_url':
                r'上$https://example.org/a.m3u8#下$https://example.org/b.mp4$$$下$https://example.org/last.mp4#上$javascript:void(0)',
          },
        ],
      }),
      address: _address,
      id: 'cms',
    );
    expect(result.hasNext, isTrue);
    expect(result.titles.single.episodes.first.routes.length, 1);
    final episode = result.titles.single.episodes.last;
    expect(episode.routes.last.name, '备用');
    expect(episode.routes.last.url, 'https://example.org/last.mp4');
  });

  test('replacing signed media URLs preserves per-source progress, favorites and selected route', () {
    final origin = feed();
    origin.titles.first.favorite = true;
    origin.titles.first.episodes.first.route = 1;
    origin.titles.last.last = 1;
    origin.titles.last.updatedAt = 55;
    origin.titles.last.episodes.last.position = 8500;
    final fresh = VodSource.parse(_json.replaceAll('.mp4', '.mp4?version=2'), address: _address, id: 'origin')
      ..restore(origin);
    expect(fresh.titles.last.updatedAt, 55);
    expect(fresh.titles.last.episodes.last.position, 8500);
    expect(fresh.titles.first.favorite, isTrue);
    expect(fresh.titles.first.episodes.first.url, 'https://example.org/mirror.mp4?version=2');
    final other = feed('unrelated')..restore(origin);
    expect(other.titles.first.favorite, isFalse);
    expect(other.titles.last.updatedAt, 0);
  });

  testWidgets('member public projection cannot read private entries or overwrite them', (tester) async {
    await setup(tester);
    final library = VodLibrary('家庭');
    library.titles.add(parseVod('私人链接 https://example.org/private.mp4'));
    await library.save();
    library.sources.add(feed());
    library.online.last.episodes.first.position = 3400;
    library.online.last.updatedAt = 9;
    await library.saveSources();
    expect((await VodLibrary.publicTitles('家庭')).map((t) => t.name), ['云端', '星空']);
    expect(await VodLibrary.publicTitles('访客'), isEmpty);
    await VodLibrary.togglePublicFavorite('家庭', 'origin:alpha');
    await VodLibrary.clearPublicHistory('家庭');
    await library.loadSources();
    expect(library.online.first.favorite, isTrue);
    expect(library.online.last.episodes.first.position, 0);
    expect(library.online.last.updatedAt, 0);
    await library.load();
    expect(library.titles.single.name, '私人链接');
  });

  testWidgets('choose a route by remote, resume it, filter, search by initials and remove subscription', (
    tester,
  ) async {
    await setup(tester);
    final library = VodLibrary('家庭')..sources.add(feed());
    await library.saveSources();
    await open(tester, '家庭');
    Future<void> keys(List<LogicalKeyboardKey> sequence) async {
      for (final k in sequence) {
        await press(tester, k);
        await tester.pumpAndSettle();
      }
    }

    expect(find.text('内容源'), findsOneWidget);
    await keys([right, right, down, ok]);
    await library.loadSources();
    expect(library.online.first.episodes.first.route, 1);
    await press(tester, ok);
    expect(tester.widget<ClipPlayer>(find.byType(ClipPlayer)).asset, 'https://example.org/mirror.mp4');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await keys([left, up, left, left, ok, down, down, down, ok]);
    expect(find.text('星空'), findsNothing);
    await keys([up, left, ok]);
    await tester.enterText(find.byType(TextField), 'xk');
    await keys([down, ok]);
    expect(find.text('星空'), findsWidgets);
    expect(find.text('云端'), findsNothing);
    await keys([up, ok, down, down, ok, down, down, ok, down, ok]);
    expect(await VodLibrary.publicTitles('家庭'), isEmpty);
  });

  testWidgets('home continuation starts the next episode after completion', (tester) async {
    await setup(tester);
    final library = VodLibrary('家庭')..sources.add(feed());
    library.online.last.episodes.first
      ..position = 90000
      ..duration = 90000;
    await library.saveSources();
    await open(tester, '家庭', id: 'origin:series', play: true);
    expect(tester.widget<ClipPlayer>(find.byType(ClipPlayer)).asset, 'https://example.org/s2.mp4');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets('TVBox search picker saves only checked sites and never imports their homepage', (tester) async {
    await setup(tester);
    final library = VodLibrary('家庭')..sources.add(await VodSource.cinema());
    await library.saveSources();
    await open(tester, '家庭');
    Future<void> key(LogicalKeyboardKey code) async {
      await press(tester, code);
      await tester.pumpAndSettle();
    }

    await key(LogicalKeyboardKey.contextMenu);
    await key(ok);
    expect(find.text('选择站点'), findsOneWidget);
    await tester.enterText(
      find.byType(TextField),
      '{"sites":[{"name":"甲站","type":1,"api":"https://one.example.org/provide/vod"},{"name":"乙站","type":1,"api":"https://two.example.org/provide/vod"}]}',
    );
    await key(down);
    await key(ok);
    expect(find.textContaining('one.example.org'), findsOneWidget);
    await key(down);
    await key(ok);
    expect(find.text('确认订阅 1 个搜索站'), findsOneWidget);
    await key(left);
    await key(ok);
    await library.loadSources();
    expect(library.sources.where((s) => s.searchOnly).single.origin, 'two.example.org');
    expect(library.sources.last.titles, isEmpty);
    await key(ok);
    expect(find.text('搜索片名'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
