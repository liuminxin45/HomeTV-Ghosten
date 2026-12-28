import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

VodSource _site(
  String id, {
  String name = '甄嬛传',
  String aliases = '',
  int year = 2011,
  String category = '国产剧',
  List<String> episodes = const ['第01集', '第02集'],
  int routes = 1,
}) {
  return VodSource.parse(
    jsonEncode({
      'name': '站点$id',
      'list': [
        {
          'vod_id': 23,
          'vod_name': name,
          'vod_year': year,
          'vod_sub': aliases,
          'type_name': category,
          'vod_play_from': [for (var i = 1; i <= routes; i++) '服务器$i'].join(r'$$$'),
          'vod_play_url': [
            for (var i = 1; i <= routes; i++)
              [for (final label in episodes) '$label\$https://$id.example.org/$i/$label.m3u8'].join('#'),
          ].join(r'$$$'),
        },
      ],
    }),
    address: 'https://$id.example.org/provide/vod',
    id: id,
  );
}

void main() {
  test('one 76-episode show across 3 differently named sites, including old records without aliases', () {
    final a = _site('a', episodes: [for (var i = 1; i <= 76; i++) '第$i集']).titles.single;
    final b = _site('b', name: '后宫·甄嬛传', episodes: [for (var i = 1; i <= 76; i++) 'EP$i']).titles.single;
    final c = _site('c', name: '後宮：甄嬛傳【高清】', episodes: [for (var i = 1; i <= 76; i++) '$i']).titles.single;
    b.episodes[12]
      ..position = 12300
      ..duration = 40000;
    b
      ..last = 12
      ..updatedAt = 21;
    for (final order in [
      [a, b, c],
      [c, b, a],
      [a, c, b],
    ]) {
      final result = VodBox.merge(order).single;
      expect(result.episodes.length, 76);
      expect(result.episodes.every((e) => e.routes.length == 3), isTrue);
      expect(result.origins, {'a': 'a:23', 'b': 'b:23', 'c': 'c:23'});
      expect(result.episodes[12].position, 12300);
      expect(result.episodes[12].routes[result.episodes[12].route].sourceId, 'b');
      expect(result.episodes[1].routes.map((r) => r.sourceName).toSet(), {'站点a', '站点b', '站点c'});
      expect(VodBox.matchesName(result, '甄嬛传'), isTrue);
      expect(VodBox.sameWork(result, a), isTrue);
      expect(VodBox.sameWork(a, c), isTrue);
      expect(VodBox.matchesName(a, '后宫·甄嬛传'), isTrue);
      final saved = VodTitle.fromJson(jsonDecode(jsonEncode(result)) as Map<String, dynamic>);
      expect(saved.origins, result.origins);
      expect(saved.aliases, result.aliases);
      expect(saved.episodes.first.routes.last.sourceId, result.episodes.first.routes.last.sourceId);
      expect(saved.episodes.first.routes.first.sourceName, result.episodes.first.routes.first.sourceName);
    }
  });

  test('explicit alternate titles join earlier independent names, version boundaries remain strict', () {
    final a = _site('a', name: '浮生录').titles.single;
    final b = _site('b', name: 'City Dreams').titles.single;
    final c = _site('c', name: '城市梦', aliases: '浮生录 / City Dreams, 暂无').titles.single;
    final result = VodBox.merge([a, b, c]).single;
    expect(result.episodes.first.routes.length, 3);
    expect(VodBox.sameWork(a, result), isTrue);
    expect(VodBox.sameWork(b, result), isTrue);
    expect(VodBox.matchesName(a, '城市梦'), isFalse);
    expect(VodBox.matchesName(result, 'Ｃｉｔｙ dreams'), isTrue);
    expect(VodBox.matchesName(result, '城市梦'), isTrue);
    final neighbors = [
      _site('d', name: '城市梦', year: 2021),
      _site('e', name: '城市梦', episodes: ['正片'], category: '电影'),
      _site('f', name: '城市梦第二季', aliases: '城市梦'),
      _site('g', name: '城市梦第一季', aliases: '城市梦'),
      _site('h', name: '城市梦前传', aliases: '暂无'),
      _site('j', name: '另一个故事·城市梦', aliases: '暂无'),
    ].map((s) => s.titles.single);
    for (final neighbor in neighbors) {
      expect(VodBox.sameWork(result, neighbor), isFalse);
    }
    expect(VodBox.merge([result, ...neighbors]), hasLength(7));
    expect(
      VodBox.sameWork(result, _site('movie', name: '城市梦', category: '剧情片', episodes: ['上', '下']).titles.single),
      isFalse,
    );
  });

  test('late identical work keeps all episodes and every distinct station and server, including lock', () {
    final a = _site('a', routes: 2).titles.single;
    final b = _site('b', name: '后宫·甄嬛传', episodes: ['2', '3'], routes: 3).titles.single;
    final titles = [a, b, for (var i = 0; i < 15; i++) _site('n$i').titles.single];
    a
      ..updatedAt = 91
      ..favorite = true;
    b
      ..updatedAt = 91
      ..last = 0;
    b.episodes.first
      ..route = 2
      ..pinned = true;
    final merged = VodBox.merge(titles).single;
    expect(merged.favorite, isTrue);
    expect(merged.episodes.map((ep) => ep.routes.length), [17, 20, 3]);
    expect(merged.episodes[1].url, b.episodes.first.url);
    expect(merged.episodes[1].pinned, isTrue);
    expect(merged.episodes.first.pinned, isFalse);
    expect(merged.episodes[1].routes[merged.episodes[1].route].sourceId, 'b');
    final next = VodBox.merge([merged, ...titles.skip(1)]).single;
    expect(next.episodes.map((ep) => ep.routes.length), [17, 20, 3]);
    expect(next.episodes[1].pinned, isTrue);
  });

  test('search continues collecting routes from slow stations after 240 items, exact aliases rank first', () async {
    final sites = [for (var i = 0; i < 6; i++) _site('s$i', name: '别处')];
    final pending = Completer<void>();
    final snapshots = <VodBoxResults>[];
    final engine = VodBoxSearch(
      read: (uri) async {
        final id = uri.host.split('.').first;
        if (id == 's5') await pending.future;
        return jsonEncode({
          'list': [
            for (var j = 0; j < 60; j++)
              {
                'vod_id': j + 1000,
                'vod_name': '其他$id-$j',
                'vod_year': 2011,
                'vod_play_url': '正片\$https://$id.example.org/$j.mp4',
              },
            {
              'vod_id': 1,
              'vod_name': id == 's5' ? '梦之城' : '城市之梦',
              'vod_sub': '城市之梦',
              'vod_year': 2011,
              'vod_play_url': '正片\$https://$id.example.org/hit.mp4',
            },
          ],
        });
      },
    );
    await engine.search(sites, '城市之梦').forEach((event) {
      snapshots.add(event);
      if (!pending.isCompleted && event.completed >= 5) pending.complete();
    });
    final result = snapshots.last;
    expect(result.failed, 0);
    expect(result.titles.first.episodes.single.routes.length, 6);
    expect(result.titles.first.episodes.single.routes.map((r) => r.sourceName).toSet(), {
      for (var i = 0; i < 6; i++) '站点s$i',
    });
    expect(result.titles.where((t) => VodBox.matchesName(t, '城市之梦')), hasLength(1));
  });
}
