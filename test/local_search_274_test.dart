import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/media_search.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

VodSource _source(int start, int count, {bool renamed = false}) => VodSource.parse(
  jsonEncode({
    'name': '测试片单',
    'titles': [
      for (var i = start; i < start + count; i++)
        {
          'id': 'id$i',
          'name': switch (i) {
            0 => renamed ? '冬日小镇' : '后宫·甄嬛传',
            1 => '现在就出发',
            2 => '远行故事',
            3 => '藏海传',
            _ => '星际旅程第$i章',
          },
          'year': '2025',
          'aliases': [if (i == 2) '山 水之行' else 'Film $i'],
          'description': i == 2 ? '蓝海 晨雾' : '在银河系远端探访未知的世界，第 $i 次航行。',
          'actors': i == 2 ? '陆 青' : '钱一、孙二',
          'director': '张三',
          'episodes': [
            for (int j = 1; j <= 4; j++)
              {'name': i == 2 && j == 2 ? '落 日' : '第 $j 集', 'url': 'https://example.org/$i/$j.mp4'},
          ],
        },
    ],
  }),
  address: 'https://example.org/$start.json',
  id: 'local$start',
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const vault = MethodChannel('living/vault');
  late LivingLibrary library;
  late VodLibrary store;
  setUp(() async {
    final memory = <String, String>{};
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return memory[call.arguments];
      if (call.method == 'write') {
        final args = call.arguments as Map;
        memory[args['key']! as String] = args['value']! as String;
      }
      if (call.method == 'delete') memory.remove(call.arguments);
      return null;
    });
    SharedPreferences.setMockInitialValues({});
    library = LivingLibrary(await SharedPreferences.getInstance());
    store = VodLibrary(library.member);
  });
  tearDown(() {
    library.dispose();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, null);
  });

  test('keystrokes search 1200 works without submitting any external request', () async {
    store.sources.addAll([_source(0, 600), _source(600, 600)]);
    await store.saveSources();
    await library.refreshPublic();
    expect(library.agentWorks.length, greaterThanOrEqualTo(1100));
    debugPrint('projected works=${library.agentWorks.length}');
    final engine = MediaSearch(providers: [() => throw StateError('unexpected network search')]);
    const keys = ['ZHZ', 'XZJCF', '甄嬛传', '山水之行', 'SSZX', '蓝海晨雾', '落日', '陆青', 'Z', 'ZH', '不匹配的词'];
    final times = <int>[];
    for (var round = 0; round < 7; round++) {
      for (final query in keys) {
        final watch = Stopwatch()..start();
        final session = engine.search(library, query, localOnly: true);
        watch.stop();
        times.add(watch.elapsedMicroseconds);
        expect(session.enabled, isFalse);
        final names = session.items.map((work) => work.title);
        switch (query) {
          case 'ZHZ':
            expect(names, containsAll(['后宫·甄嬛传', '藏海传']));
          case 'XZJCF':
            expect(names, contains('现在就出发'));
          case '甄嬛传':
            expect(names, contains('后宫·甄嬛传'));
          case '不匹配的词':
            expect(names, isEmpty);
          case 'Z' || 'ZH':
            expect(names, contains('后宫·甄嬛传'));
          default:
            expect(names, contains('远行故事'), reason: query);
        }
        session.close();
      }
    }
    final sorted = [...times]..sort();
    debugPrint(
      'local query us, cold=${times.first}, firstRound=${times.take(keys.length).toList()}, p95=${sorted[(sorted.length * .95).ceil() - 1]}, max=${sorted.last}',
    );
    if (const bool.fromEnvironment('LOCAL_SEARCH_TIMING')) {
      expect(sorted.last, lessThan(100000));
    }
  });

  test('local search follows catalogue replacement and member changes', () async {
    store.sources.add(_source(0, 4));
    await store.saveSources();
    await library.refreshPublic();
    expect(library.search('甄嬛传'), isNotEmpty);
    expect(library.search('蓝海晨雾'), isNotEmpty);
    expect(library.search('晨雾陆青'), isEmpty);
    expect(library.search('故事山水'), isEmpty);
    expect(library.search('后宫·甄嬛傳'), isNotEmpty);
    expect(library.search('  z H z '), isNotEmpty);
    expect(library.search('ｆｉｌｍ０'), isNotEmpty);
    expect(library.search('陆青\u0000'), isEmpty);
    store.sources
      ..clear()
      ..add(_source(0, 1, renamed: true));
    await store.saveSources();
    await library.refreshPublic();
    expect(library.search('甄嬛传'), isEmpty);
    expect(library.search('蓝海晨雾'), isEmpty);
    expect(library.search('冬日小镇'), isNotEmpty);
    await library.switchMember('儿童');
    expect(library.search('冬日小镇'), isEmpty);
    expect(library.search('DRXZ'), isEmpty);
  });
}
