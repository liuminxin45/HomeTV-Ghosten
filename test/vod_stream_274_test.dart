import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/agent_search.dart';
import 'package:ghosten_player/pages_tv/living/search_titles.dart';
import 'package:ghosten_player/pages_tv/living/vod_discovery.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

Future<List<VodSource>> _sites(int count) async =>
    (await VodBox.searchSubscription(
      jsonEncode({
        'sites': [
          for (var i = 0; i < count; i++) {'type': 1, 'api': 'https://site$i.example.org/provide/vod'},
        ],
      }),
    )).sources;

Map<String, Object> _row(int id, {bool playable = true}) => {
  'vod_id': id,
  'vod_name': '节目$id',
  if (playable) 'vod_play_url': '第1集\$https://media.example.org/$id.mp4',
};

String _page(List<Map<String, Object>> rows, {int pages = 1}) => jsonEncode({'pagecount': pages, 'list': rows});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Quark warms public TVBox spellings, never just raw resolved initials', () async {
    for (final pair in {'ZHZ': '甄嬛传', 'zhc': '甄嬛传', 'XZJCF': '现在就出发', '甄嬛传': '甄嬛传'}.entries) {
      final sent = <String>[];
      await warmPublicSpellings(pair.key, () => true, (name) async => sent.add(name));
      expect(sent, contains(pair.value));
      expect(sent, hasLength(lessThanOrEqualTo(2)));
      if (pair.key != pair.value) expect(sent, isNot(contains(pair.key)));
    }
  });

  test('Quark cancels late dictionary results and rechecks permission between requests', () async {
    var active = true;
    final pending = Completer<List<String>>();
    final sent = <String>[];
    final warm = warmPublicSpellings(
      'ZHZ',
      () => active,
      (name) async => sent.add(name),
      resolve: (_) => pending.future,
    );
    active = false;
    pending.complete(['甄嬛传']);
    await warm;
    expect(sent, isEmpty);
    active = true;
    await warmPublicSpellings('ZHZ', () => active, (name) async {
      sent.add(name);
      active = false;
    }, resolve: (_) async => ['https://example.org', '甄嬛传', '同名剧']);
    expect(sent, ['甄嬛传']);
  });

  test('prewarming retains public title collisions and alternate readings', () async {
    await Future.wait([warmSearchTitles(), warmSearchTitles()]);
    expect(await searchTitles('ZHZ'), contains('甄嬛传'));
    expect(await searchTitles('zhc'), contains('甄嬛传'));
    expect(await searchTitles('XZJCF'), contains('现在就出发'));
    expect(await searchTitles('zh'), isEmpty);
    expect(await searchTitles('甄嬛传'), isEmpty);
  });

  testWidgets('literal hit overlaps cold dictionary, late spellings use the same three slots', (tester) async {
    final sites = await _sites(4);
    final names = Completer<List<String>>();
    final reads = <(String, String)>[];
    var active = 0, peak = 0;
    final provider = TvBoxProvider(
      sites,
      resolve: (_) => names.future,
      client: VodBoxSearch(
        read: (uri) async {
          reads.add((uri.host, uri.queryParameters['wd']!));
          if (++active > peak) peak = active;
          await Future<void>.delayed(const Duration(milliseconds: 2));
          active--;
          return _page([_row(1)]);
        },
      ),
    );
    final snapshots = <List<VodTitle>>[];
    var done = -1;
    final stream = provider.search('ZHZ', page: 1).forEach((batch) {
      snapshots.add(batch.items);
      done = batch.completed;
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(names.isCompleted, isFalse);
    expect(snapshots.first.single.name, '节目1');
    expect(done, 0);
    expect(reads, [('site0.example.org', 'ZHZ')]);
    names.complete(['甄嬛传', '藏海传']);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await stream;
    expect(peak, 3);
    expect(done, 4);
    expect(
      reads,
      unorderedEquals([
        for (final s in sites)
          for (final term in ['ZHZ', '甄嬛传', '藏海传']) (s.origin, term),
      ]),
    );
    expect(snapshots.last.single.origins, hasLength(4));
  });

  testWidgets('cancellation between literal and expansion drops all late work', (tester) async {
    final sites = await _sites(3);
    final names = Completer<List<String>>();
    final pending = Completer<String>();
    var calls = 0;
    final provider = TvBoxProvider(
      sites,
      resolve: (_) => names.future,
      client: VodBoxSearch(
        read: (uri) {
          calls++;
          return pending.future;
        },
      ),
    );
    final stream = provider.search('ZHZ', page: 1).toList();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(calls, 1);
    provider.cancel();
    names.complete(['甄嬛传']);
    pending.complete(_page([_row(1)]));
    await tester.pump();
    expect(await stream, isEmpty);
    expect(calls, 1);
  });

  testWidgets('first playable hit bypasses throttling after an empty first site', (tester) async {
    final sites = await _sites(3);
    final answers = List.generate(3, (_) => Completer<String>());
    var next = 0;
    final client = VodBoxSearch(read: (_) => answers[next++].future);
    final batches = <VodBoxResults>[];
    final stream = client.search(sites, '节目').forEach(batches.add);
    await tester.pump();
    answers[0].complete(_page([]));
    await tester.pump();
    expect(batches.single.titles, isEmpty);
    answers[1].complete(_page([_row(1)]));
    await tester.pump();
    expect(batches.last.titles.single.name, '节目1');
    expect(batches.last.completed, 2);
    answers[2].complete(_page([_row(2)]));
    await tester.pump();
    await stream;
    expect(batches.last.titles, hasLength(2));
    expect(batches.last.completed, 3);
  });

  testWidgets('mixed list emits before detail timeout and keeps pagination', (tester) async {
    final sites = await _sites(1);
    final details = Completer<String>();
    final client = VodBoxSearch(
      siteTimeout: const Duration(milliseconds: 400),
      read: (uri) async {
        if (uri.queryParameters.containsKey('ids')) return details.future;
        if (uri.queryParameters['pg'] == '2') return _page([_row(3)]);
        return _page([_row(1), _row(2, playable: false)], pages: 2);
      },
    );
    final batches = <VodBoxResults>[];
    final stream = client.search(sites, '节目').forEach(batches.add);
    await tester.pump();
    expect(batches.single.titles.single.name, '节目1');
    expect(batches.single.completed, 0);
    expect(batches.single.hasNext, isTrue);
    await tester.pump(const Duration(milliseconds: 405));
    await stream;
    expect(batches.last.failed, 0);
    expect(batches.last.completed, 1);
    final next = client.search(sites, '节目', page: 2).last;
    details.complete(_page([_row(2)]));
    await tester.pump();
    expect((await next).titles.single.name, '节目3');
    expect(batches.last.titles.single.name, '节目1');
  });

  testWidgets('single-ID fallback emits partial details and stays within three requests', (tester) async {
    final sites = await _sites(3);
    final slow = Completer<void>();
    var active = 0, peak = 0;
    final client = VodBoxSearch(
      read: (uri) async {
        if (++active > peak) peak = active;
        try {
          final ids = uri.queryParameters['ids'];
          if (ids == null) return _page([for (var id = 1; id <= 3; id++) _row(id, playable: false)]);
          if (ids.contains(',')) return _page([_row(1)]);
          await slow.future;
          return _page([_row(int.parse(ids))]);
        } finally {
          active--;
        }
      },
    );
    final batches = <VodBoxResults>[];
    final stream = client.search(sites, '节目').forEach(batches.add);
    await tester.pump();
    expect(batches.first.titles.single.name, '节目1');
    expect(active, 3);
    slow.complete();
    await tester.pump();
    await stream;
    expect(peak, 3);
    expect(batches.last.failed, 0);
    expect(batches.last.completed, 3);
    expect(batches.last.titles.map((t) => t.name), unorderedEquals(['节目1', '节目2', '节目3']));
    expect(batches.last.titles.map((t) => t.origins), everyElement(hasLength(3)));
  });
}
