import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

String _page(String host, String name, List<String> labels, {String year = '2026', String type = '电视剧'}) => jsonEncode({
  'list': [
    {
      'vod_id': 'show',
      'vod_name': name,
      'vod_year': year,
      'type_name': type,
      'vod_play_url': [for (final (i, label) in labels.indexed) '$label\$https://$host.example.org/$i.mp4'].join('#'),
    },
  ],
});

VodSource _site(String id, List<String> labels, {String name = '海岸', String type = '电视剧', String year = '2026'}) =>
    VodSource.parse(
      _page(id, name, labels, year: year, type: type),
      address: 'https://$id.example.org/provide/vod',
      id: id,
    );

void main() {
  test('a favourite keeps its watched episode, pinned route and new episodes in both response orders', () {
    final a = _site('a', ['第02集', '第03集'], name: '海岸 第二季');
    final b = _site('b', ['10', '03', '1', 'EP02'], name: '海岸 S02');
    final old =
        a.titles.single
          ..toggleFavorite()
          ..last = 1
          ..updatedAt = 123;
    old.episodes.last
      ..position = 3400
      ..duration = 8000
      ..pinned = true;
    for (final pair in [
      [old, b.titles.single],
      [b.titles.single, old],
    ]) {
      final merged = VodBox.merge(pair).single;
      expect(merged.episodes.map((e) => e.name), ['1', '第02集', '第03集', '10']);
      expect(merged.episodes.map((e) => e.routes.length), [1, 2, 2, 1]);
      expect(merged.last, 2);
      expect(merged.episodes[merged.resumeIndex].position, 3400);
      expect(merged.episodes[merged.resumeIndex].url, 'https://a.example.org/1.mp4');
      expect(merged.episodes[merged.resumeIndex].pinned, isTrue);
      expect(merged.favorite, isTrue);
      expect(merged.seenEpisodes, 2);
      expect(merged.hasUpdate, isTrue);
      expect(merged.id, old.id);
      merged.episodes.first.position = 88;
      expect(b.titles.single.episodes[2].position, 0);
      expect(old.episodes.last.routes.length, 1);
    }
  });

  test('a single released episode joins its series without mixing years, films or seasons', () {
    final titles = [
      _site('one', ['EP01'], name: '星海 第三季'),
      _site('more', ['1', '2', '11'], name: '星海 S03'),
      _site('two', ['1', '2'], name: '星海 第二季'),
      _site('earlier', ['1', '2'], name: '星海 第三季', year: '2024'),
      _site('film', ['正片'], name: '星海 第三季', type: '电影'),
    ];
    final merged = VodBox.merge(titles.expand((source) => source.titles));
    expect(merged, hasLength(4));
    expect(merged.first.episodes.map((e) => e.name), ['EP01', '2', '11']);
    expect(merged.first.episodes.first.routes, hasLength(2));
  });

  test('a newer playback on another site survives retaining the favourite as the owner', () {
    final a = _site('a', ['第1集', '第2集']);
    final b = _site('b', ['01', 'EP02', '03']);
    final owner =
        a.titles.single
          ..toggleFavorite()
          ..updatedAt = 111;
    owner.episodes.first
      ..position = 3000
      ..duration = 3000;
    final recent =
        b.titles.single
          ..updatedAt = 222
          ..last = 1;
    recent.episodes[1]
      ..position = 1700
      ..duration = 3000
      ..pinned = true;
    final merged = VodBox.merge([recent, owner]).single;
    VodBox.retain([a, b], merged);
    final saved = VodSource.fromJson(jsonDecode(jsonEncode(a)) as Map<String, dynamic>).titles.single;
    expect(saved.favorite, isTrue);
    expect(saved.newCount, 1);
    expect(saved.updatedAt, 222);
    expect(saved.last, 1);
    expect(saved.episodes.first.watched, isTrue);
    expect(saved.episodes[1].url, recent.episodes[1].url);
    expect(saved.episodes[1].pinned, isTrue);
    expect(saved.episodes[1].position, 1700);
  });

  test('season markers provided only in episode labels keep different seasons apart', () {
    final earlier = _site('a', ['S01E01', 'S01E02']);
    final later = _site('b', ['S02E01', 'S02E02']);
    expect(VodBox.merge([earlier.titles.single, later.titles.single]), hasLength(2));
  });

  test('exact remote hits rank first, aliases survive, and keyword and URL parameters are unchanged', () async {
    final site = _site('a', ['第1集']);
    final seen = <Uri>[];
    final search = VodBoxSearch(
      read: (uri) async {
        seen.add(uri);
        return jsonEncode({
          'list': [
            for (final (i, name) in ['Coastline', '走进海岸', '海岸线', '海岸'].indexed)
              {'vod_id': i, 'vod_name': name, 'vod_play_url': '正片\$https://media.example.org/$i.mp4'},
          ],
        });
      },
    );
    final snapshot = await search.search([site], '海岸').single;
    expect(seen.single.queryParameters, {'ac': 'detail', 'wd': '海岸', 'pg': '1'});
    expect(snapshot.titles.map((t) => t.name), ['海岸', '海岸线', '走进海岸', 'Coastline']);
  });
}
