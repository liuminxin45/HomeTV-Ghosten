import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema_catalog.dart';
import 'package:ghosten_player/pages_tv/living/quark_index.dart';
import 'package:ghosten_player/pages_tv/living/shelf_filter.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

IndexedVideo _file(int i, String title, {bool unknown = false, bool locked = false}) => IndexedVideo(
  key: 'q.slot.$i',
  name: 'file$i.mkv',
  folders: [title],
  naming: {'title': title, 'season': 0, 'episode': 0, if (unknown) 'unidentified': true, if (locked) 'locked': true},
);

void main() {
  test('standalone variety parts, codec and language labels, unresolved names', () {
    for (final name in [
      '2026-12-12 第10期上',
      '2026-12-13 第10期下纯享·嘉宾',
      '2026-12-14 第10期加更',
      '2026-12-15 第10期还有加更',
      '第十期 精编版',
      '20261212花絮',
    ]) {
      expect(shelfExclusion(name, unidentified: false), 'segment', reason: name);
    }
    for (final name in ['国内版', '国语+英语中英', 'Proxies', '【1080p】 WEB-DL H.265 AAC', '国语中字 4K HDR10']) {
      expect(shelfExclusion(name, unidentified: false), 'label', reason: name);
    }
    for (final name in ['', 'S01E02', '第八集', 'EP12', '2025']) {
      expect(shelfExclusion(name, unidentified: name == '2025'), 'unidentified', reason: name);
    }
  });
  test('keep actual show titles and numeric film titles without requiring posters', () {
    for (final name in ['兰香如故', '今天是太阳雨', '现在就出发', '1917', '2012', '第八号当铺', '国语课', '无名 4K', 'Proxies of War', '金粉世家']) {
      expect(shelfExclusion(name, unidentified: false), isNull, reason: name);
    }
  });
  test('hide the entire card but retain files, editions and manually locked works', () {
    final projection = CinemaProjection(CinemaBook('家庭'))..build([], [
      _file(1, 'Proxies'),
      _file(2, 'Proxies'),
      _file(3, '国内版'),
      _file(4, '2026-12-12 第10期上'),
      _file(5, '备用目录', unknown: true),
      _file(6, '英语版', locked: true),
      _file(7, '今天是太阳雨'),
      _file(8, '兰香如故'),
      _file(9, '合并作品', unknown: true),
      _file(10, '合并作品'),
    ]);
    expect(projection.titles.singleWhere((t) => t.name == 'Proxies').episodes.single.routes, hasLength(2));
    expect(
      {
        for (final t in projection.titles)
          if (projection.shelfExclusions.containsKey(t.id)) t.name: projection.shelfExclusions[t.id],
      },
      {'国内版': 'label', 'Proxies': 'label', '2026-12-12 第10期上': 'segment', '备用目录': 'unidentified'},
    );
    expect(
      projection.titles.where((t) => !projection.shelfExclusions.containsKey(t.id)).map((t) => t.name),
      unorderedEquals(['英语版', '今天是太阳雨', '兰香如故', '合并作品']),
    );
  });
  test('a private fallback cannot suppress a matching public title', () {
    final projection = CinemaProjection(CinemaBook('家庭'))..build(
      [
        VodTitle('公开作品', [VodEpisode('正片', 'https://example.org/video.mp4')], id: 'one', category: '电影'),
      ],
      [_file(1, '公开作品', unknown: true)],
    );
    expect(projection.titles, hasLength(1));
    expect(projection.shelfExclusions, isEmpty);
  });
}
