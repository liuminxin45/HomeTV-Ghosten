import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/agent_search.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/media_search.dart';
import 'package:ghosten_player/pages_tv/living/search.dart';
import 'package:ghosten_player/pages_tv/living/search_provider.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

const id = 's_0123456789abcdef0123456789abcdef';
const hint = {
  'title': '甄嬛传',
  'type': 'series',
  'year': 2011,
  'aliases': ['后宫甄嬛传', 'Empresses in the Palace', 'https://private.invalid'],
  'summary': '宫廷剧',
};

VodTitle show(String source, String name, {String year = '2011'}) => VodTitle(
  name,
  [
    for (final n in [1, 2]) VodEpisode('第$n集', 'https://$source.example.org/$n.m3u8', sourceId: source),
  ],
  category: '剧集',
  year: year,
  id: '$source:1',
  origins: {source: '$source:1'},
  aliases: const ['甄嬛传'],
);

class _Source implements SearchProvider<VodTitle> {
  _Source(this.requests);
  final List<String> requests;

  @override
  Stream<SearchBatch<VodTitle>> search(String query, {required int page}) async* {
    requests.add(query);
    yield SearchBatch([if (query == '后宫甄嬛传') show('a', '甄嬛传'), if (query == '甄嬛传') show('b', '后宫·甄嬛传')]);
  }

  @override
  void cancel() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('one query, id-only polls, validated hints, no path, link or file name', () async {
    for (final q in ['D:/private', 'foo.mkv', 'foo.xyz', '来自：分享', 'https://pan.quark.cn', 'token abc', '12345678']) {
      expect(canLookUpTitle(q), isFalse, reason: q);
    }
    final calls = <String>[];
    final result = await pollTitles('ZHZ', () => true, (path, data) async {
      calls.add(path);
      expect(data, path == 'search' ? {'query': 'ZHZ'} : {'id': id});
      return {
        'id': id,
        'status': calls.length < 3 ? 'pending' : 'done',
        'items': [
          hint,
          hint,
          {...hint, 'title': '/private'},
        ],
      };
    }, interval: Duration.zero);
    expect(calls, ['search', 'search/poll', 'search/poll']);
    expect(result.single.title, '甄嬛传');
    expect(result.single.aliases, ['后宫甄嬛传', 'Empresses in the Palace']);
  });
  test('a response belonging to another job is discarded, and timeout cancels just once', () async {
    final paths = <String>[];
    Future<Map<String, dynamic>> post(String path, Map<String, dynamic> payload) async {
      paths.add(path);
      if (path == 'search/poll') {
        return {
          'id': 'wrong',
          'status': 'done',
          'items': [hint],
        };
      }
      return {'id': id, 'status': 'pending'};
    }

    await expectLater(pollTitles('ZHZ', () => true, post, interval: Duration.zero), throwsFormatException);
    expect(paths, ['search', 'search/poll', 'search/cancel']);
    paths.clear();
    await expectLater(
      pollTitles('ZHZ', () => true, post, timeout: const Duration(milliseconds: 15)),
      throwsA(isA<TimeoutException>()),
    );
    expect(paths, ['search', 'search/cancel']);
    paths.clear();
    expect(await pollTitles('/private/share', () => true, post), isEmpty);
    expect(paths, isEmpty);
  });

  test('cancel stale job without a second model submission', () async {
    var active = true;
    final calls = <String>[];
    final result = await pollTitles('甄嬛传', () => active, (path, data) async {
      calls.add(path);
      active = false;
      return {'id': id, 'status': 'pending'};
    }, interval: Duration.zero);
    expect(calls, ['search', 'search/cancel']);
    expect(result, isEmpty);
  });
  test('same-name remakes and cuts do not absorb the original through shared aliases', () {
    final list = VodBox.merge([
      show('a', '甄嬛传'),
      show('b', '後宮·甄嬛傳'),
      show('c', '甄嬛传[無刪減]'),
      show('d', '甄嬛传 导演剪辑版'),
      show('e', '甄嬛传', year: '2013'),
    ]);
    expect(list, hasLength(4));
    expect(list.expand((t) => t.episodes.first.routes), hasLength(5));
  });
  test('a confirmed work only matches full names, editions and dated, credible aliases', () {
    final chosen = ConfirmedWork('甄嬛传', ['后宫', '后宫甄嬛传', 'Empresses in the Palace'], 2011, true);
    VodTitle entry(String name, {String year = '', String category = '剧集', List<String> aliases = const []}) =>
        VodTitle(
          name,
          [VodEpisode('第1集', 'https://a.example.org/1')],
          year: year,
          category: category,
          aliases: aliases,
        );

    for (final name in [
      '甄嬛传',
      '电视剧：後宮·甄嬛傳（2011）',
      '【国产剧】甄嬛传 [4K]',
      'Empresses in the Palace',
      '後宮甄嬛傳 導演剪輯版',
      '甄嬛传 1080P 国语版',
      '甄嬛传（无删减版）',
    ]) {
      expect(chosen.accepts(entry(name)), isTrue, reason: name);
    }
    for (final title in [
      entry('后宫'),
      entry('后宫的争斗'),
      entry('甄嬛传说'),
      entry('甄嬛传 第二季'),
      entry('甄嬛传 [2024]'),
      entry('甄嬛传', year: '2021'),
      entry('甄嬛传', category: '电影'),
      entry('后宫解说', year: '2011', aliases: ['甄嬛传']),
      entry('相同别名年份未知', aliases: ['甄嬛传']),
      entry('藏海传', year: '2025', aliases: ['甄嬛传']),
    ]) {
      expect(chosen.accepts(title), isFalse, reason: title.name);
    }
    expect(chosen.accepts(entry('The Legend of Zhen Huan', year: '2011', aliases: ['后宫·甄嬛传'])), isTrue);
    final cut = ConfirmedWork('甄嬛传 导演剪辑版', ['甄嬛传'], 2011, true);
    expect(cut.accepts(entry('甄嬛传')), isFalse);
    expect(cut.accepts(entry('甄嬛传 导演剪辑版')), isTrue);
    expect(ConfirmedWork('Blade Runner', [], 1982, false).acceptsFilm('Blade Runner 2049', '', 0), isFalse);
  });

  test('only a confirmed TVBox title removes the 20 token-only matches and remake before merging', () async {
    final report = await VodBox.searchSubscription(
      '{"sites":[{"name":"甲","type":1,"api":"https://one.example.org/provide/vod","searchable":1}]}',
      read: (_) => throw StateError('unexpected request'),
    );
    final names = ['甄嬛传', '后宫·甄嬛传', '甄嬛传（导演剪辑版）', '甄嬛传', for (var i = 1; i <= 20; i++) '后宫奇遇记$i'];
    final engine = VodBoxSearch(
      read:
          (_) async => jsonEncode({
            'list': [
              for (final (i, name) in names.indexed)
                {
                  'vod_id': i + 1,
                  'vod_name': name,
                  'type_name': i > 3 ? '短剧' : '国产剧',
                  'vod_year': i == 3 ? '2024' : '2011',
                  'vod_play_from': 'abcm3u8',
                  'vod_play_url':
                      '第01集'
                      r'$https://media.example.org/'
                      '$i.m3u8',
                },
            ],
          }),
    );
    final narrow =
        await engine
            .search(report.sources, '甄嬛传', titles: ['后宫甄嬛传'], confirmed: ConfirmedWork('甄嬛传', ['后宫甄嬛传'], 2011, true))
            .last;
    expect(narrow.titles, hasLength(2));
    expect(narrow.titles.expand((t) => t.episodes.first.routes), hasLength(3));
    final normal = await engine.search(report.sources, 'ZHZ').last;
    expect(normal.titles.where((t) => t.name.startsWith('后宫奇遇记')), hasLength(20));
    expect(normal.titles.where((t) => t.year == '2024'), hasLength(1));
  });

  test('selected titles are looked up in real adapters only and preserve alternatives', () async {
    SharedPreferences.setMockInitialValues({});
    final library = LivingLibrary(await SharedPreferences.getInstance());
    addTearDown(library.dispose);
    final requests = <String>[];
    final engine = MediaSearch(providers: [() => _Source(requests)]);
    final suggestion = TitleHint.parse(hint)!;
    final empty = const MediaSearch().search(library, '甄嬛传', hint: suggestion);
    expect(empty.items, isEmpty);
    final search = engine.search(library, '甄嬛传', hint: suggestion);
    await search.next(() {});
    expect(requests, unorderedEquals(['甄嬛传', ...suggestion.aliases]));
    expect(search.items.single.online!.episodes.first.routes, hasLength(2));
    await library.switchMember('儿童');
    expect(engine.search(library, '甄嬛传', hint: suggestion).enabled, isFalse);
  });
  testWidgets('a late result cannot take focus or send aliases after leaving the lookup', (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'living.profile': '爸爸'});
    final library = LivingLibrary(await SharedPreferences.getInstance());
    addTearDown(library.dispose);
    final requests = <String>[];
    final pending = Completer<List<TitleHint>>();
    late bool Function() current;
    final engine = MediaSearch(
      providers: [() => _Source(requests)],
      paired: (_) async => true,
      movies: (q, owner, active, stage) {
        current = active;
        return pending.future;
      },
    );
    await tester.pumpWidget(MaterialApp(home: SearchPage(library: library, engine: engine, onOpen: (_) {})));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.pumpAndSettle();
    await tester.longPress(find.text('搜索').last);
    await tester.pumpAndSettle();
    expect(current(), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(current(), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
    pending.complete([TitleHint.parse(hint)!]);
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    expect(find.text('查找片名'), findsNothing);
    expect(find.text('ZH'), findsOneWidget);
  });

  testWidgets('D-pad hold finds names once and only the confirmed title starts external adapters', (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'living.profile': '爸爸'});
    final library = LivingLibrary(await SharedPreferences.getInstance());
    addTearDown(library.dispose);
    final calls = <String>[], requests = <String>[];
    final engine = MediaSearch(
      providers: [() => _Source(requests)],
      paired: (_) async => true,
      movies: (q, owner, active, stage) async {
        calls.add(q['query'] as String);
        return [TitleHint.parse(hint)!];
      },
    );
    await tester.pumpWidget(MaterialApp(home: SearchPage(library: library, engine: engine, onOpen: (_) {})));
    await tester.pumpAndSettle();
    for (final key in [
      LogicalKeyboardKey.keyZ,
      LogicalKeyboardKey.keyH,
      LogicalKeyboardKey.keyZ,
      ...List.filled(7, LogicalKeyboardKey.arrowDown),
      ...List.filled(2, LogicalKeyboardKey.arrowRight),
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }
    expect(calls, isEmpty);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 650));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(calls, ['ZHZ']);
    expect(requests, isEmpty);
    expect(find.text('查找片名'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(calls, ['ZHZ']);
    expect(requests, hasLength(3));
    expect(find.text('查找片名'), findsNothing);
  });
}
