import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/media_search.dart';
import 'package:ghosten_player/pages_tv/living/public_catalog.dart';
import 'package:ghosten_player/pages_tv/living/search.dart';
import 'package:ghosten_player/pages_tv/living/search_provider.dart';
import 'package:ghosten_player/pages_tv/living/search_titles.dart';
import 'package:ghosten_player/pages_tv/living/vod_discovery.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptyProvider implements SearchProvider<VodTitle> {
  final reads = <String>[];
  @override
  Stream<SearchBatch<VodTitle>> search(String query, {required int page}) {
    reads.add(query);
    return Stream.value(const SearchBatch([]));
  }

  @override
  void cancel() {}
}

Future<List<VodSource>> _sites(int count) async =>
    (await VodBox.searchSubscription(
      jsonEncode({
        'sites': [
          for (var i = 0; i < count; i++) {'type': 1, 'api': 'https://site$i.example.org/provide/vod'},
        ],
      }),
    )).sources;

String _page(Uri uri) {
  if (uri.queryParameters['wd'] != '现在就出发') return '{"list":[]}';
  final page = int.parse(uri.queryParameters['pg']!);
  return jsonEncode({
    'pagecount': 2,
    'list': [
      {
        'vod_id': page,
        'vod_name': '现在就出发 第$page季',
        'vod_year': '${2022 + page}',
        'vod_play_url': '第1期\$https://${uri.host}/$page.mp4',
      },
    ],
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('public titles cover series, variety, alternate pronunciations, and bounded collisions', () {
    final titles = decodePublicCatalog(File('assets/living/public_catalog.json.gz').readAsBytesSync()).titles;
    List<String> matches(String key) => matchSearchTitles((key: key, names: titles));
    expect(matches('xzjcf'), contains('现在就出发'));
    expect(matches('qyn'), contains('庆余年'));
    expect(matches('zhz'), contains('甄嬛传'));
    expect(matches('zhc'), contains('甄嬛传'));
    expect(matches('xz'), isEmpty);
    expect(matches('现在就出发'), isEmpty);
    expect(matches('2026'), isEmpty);
    expect(matchSearchTitles((key: 'xzjcf', names: ['现在就出发 第三季', '现在就出发 第4季'])), ['现在就出发']);
    expect(matchSearchTitles((key: 'aaa', names: ['啊啊啊', '阿阿阿', '安安安', '暗暗暗'])), hasLength(2));
  });

  test('global query keeps literal spelling, pages each spelling separately and pools all stations', () async {
    SharedPreferences.setMockInitialValues({});
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    addTearDown(lib.dispose);
    final sites = await _sites(4);
    int active = 0, maximum = 0, lookups = 0;
    final reads = <Uri>[];
    final provider = TvBoxProvider(
      sites,
      resolve: (key) async {
        lookups++;
        expect(key, 'XZJCF');
        return ['现在就出发'];
      },
      client: VodBoxSearch(
        read: (uri) async {
          reads.add(uri);
          if (++active > maximum) maximum = active;
          await Future<void>.delayed(const Duration(milliseconds: 3));
          active--;
          return _page(uri);
        },
      ),
    );
    final engine = MediaSearch(providers: [() => provider]);
    final job = engine.search(lib, 'XZJCF');
    addTearDown(job.close);
    expect(job.items, isEmpty);
    await job.next(() {});
    expect(lookups, 1);
    expect(reads, hasLength(8));
    expect(maximum, 3);
    expect(job.total, 4);
    expect(job.failed, 0);
    expect(job.items.single.online!.origins, hasLength(4));
    expect(job.more, isTrue);
    await job.next(() {});
    expect(lookups, 1);
    expect(reads, hasLength(12));
    expect(reads.skip(8).map((uri) => uri.queryParameters['wd']), everyElement('现在就出发'));
    expect(job.items, hasLength(2));
    expect(job.more, isFalse);
    expect(sites.expand((s) => s.titles), isEmpty);
  });

  test('late dictionary replies are ignored and missing assets still allow literal search', () async {
    final sites = await _sites(1);
    final reads = <Uri>[];
    final titles = Completer<List<String>>();
    final client = VodBoxSearch(
      read: (uri) async {
        reads.add(uri);
        return _page(uri);
      },
    );
    final provider = TvBoxProvider(sites, client: client, resolve: (_) => titles.future);
    final done = provider.search('XZJCF', page: 1).toList();
    await Future<void>.delayed(Duration.zero);
    provider.cancel();
    titles.complete(['现在就出发']);
    expect(await done, isEmpty);
    expect(reads, isEmpty);
    final literal = TvBoxProvider(sites, client: client, resolve: (_) async => throw const FormatException());
    await literal.search('ABC', page: 1).last;
    expect(reads.single.queryParameters['wd'], 'ABC');
  });

  testWidgets('keyboard labels local misses and only submits on an explicit search', (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'living.profile': '爸爸'});
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    addTearDown(lib.dispose);
    final provider = _EmptyProvider();
    final engine = MediaSearch(providers: [() => provider]);
    await tester.pumpWidget(MaterialApp(home: SearchPage(library: lib, engine: engine, onOpen: (_) {})));
    await tester.pumpAndSettle();
    for (final key in [
      LogicalKeyboardKey.keyX,
      LogicalKeyboardKey.keyZ,
      LogicalKeyboardKey.keyJ,
      LogicalKeyboardKey.keyC,
      LogicalKeyboardKey.keyF,
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }
    expect(find.text('本机没有匹配的作品'), findsOneWidget);
    expect(find.textContaining('选择键盘下方'), findsOneWidget);
    expect(provider.reads, isEmpty);
    await tester.tap(find.text('搜索').last);
    await tester.pumpAndSettle();
    expect(provider.reads, ['XZJCF']);
    expect(find.text('没有匹配的作品'), findsOneWidget);
    expect(find.textContaining('已搜索'), findsNothing);
    expect(find.text('本机没有匹配的作品'), findsNothing);
  });
}
