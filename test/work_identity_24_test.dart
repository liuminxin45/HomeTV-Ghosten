import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema_catalog.dart';
import 'package:ghosten_player/pages_tv/living/public_catalog.dart';
import 'package:ghosten_player/pages_tv/living/quark_index.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/work_identity.dart';

const _mixed = '聰-C-明|#鎮';

IndexedVideo _file(String key, String title, int number, {String year = '2026', bool locked = false}) => IndexedVideo(
  key: key,
  name: '$number.mkv',
  folders: [title],
  naming: <String, dynamic>{'title': title, 'year': year, 'season': 1, 'episode': number, if (locked) 'locked': true},
);

void main() {
  test('film release labels only resolve confirmed titles, retaining different cuts and sequels', () {
    const labels = {
      'Avatar Fire and Ash': '阿凡达：火与烬',
      'Avatar Fire and Ash USA': '阿凡达：火与烬',
      '孤胆特工大叔韩语': '孤胆特工',
      '金福南杀人事件始末韩语': '金福南杀人事件始末',
      '姐姐韩国动作 HD': '姐姐',
      '蒙太奇': '蒙太奇',
      '熔炉 Silenced BD': '熔炉',
      '神之一手鬼手': '神之一手：鬼手篇',
      'Nameless Gangster Rules of the Time': '与犯罪的战争：坏家伙的全盛时代',
      '追击者 The Chaser BD': '追击者',
    };
    for (final row in labels.entries) {
      expect(cleanWorkTitle(row.key), row.value);
      expect(catalogName(row.key), catalogName(row.value));
    }
    for (final row
        in {'阿凡达 - Edition · Extended': '阿凡达', '阿凡达 - Edition': '阿凡达', '黄海157分钟版': '黄海', '朋友1': '朋友'}.entries) {
      expect(catalogName(row.key), catalogName(row.value));
      expect(cleanWorkTitle(row.key), isNot(row.value));
    }
    for (final title in ['家人韩语', '电影 HD', '朋友2', 'Avatar Fire and Ash 2030', '影片157分钟版']) {
      expect(cleanWorkTitle(title), title);
    }
    expect(knownWorkTitle('姐姐'), isNull);
    expect(knownWorkTitle('朋友'), isNull);
    expect(catalogName('朋友2'), isNot(catalogName('朋友')));
    expect(catalogName('神之一手鬼手'), isNot(catalogName('神之一手')));
    final projection = CinemaProjection(CinemaBook('家'))..build([], [
      for (final (i, title)
          in [
            '阿凡达 - Edition · Extended',
            '阿凡达',
            '黄海157分钟版',
            '黄海',
            'Avatar Fire and Ash USA (2025)',
            'Avatar Fire and Ash (2025)',
            'Avatar Fire and Ash (2031)',
          ].indexed)
        IndexedVideo(key: 'a$i', name: '$title.mkv', folders: const []),
    ]);
    expect(projection.titles, hasLength(6));
    expect(projection.titles.singleWhere((t) => t.year == '2025').episodes.single.routes, hasLength(2));
  });

  test('year-title-season needs independent corroboration and different seasons do not collapse episode numbers', () {
    final files = [
      for (int i = 1; i <= 3; i++)
        for (int variant = 0; variant < 6; variant++)
          IndexedVideo(
            key: 'q.$variant.$i',
            name: 'House.of.the.Dragon.S03E0$i.mkv',
            folders: const ['2026龙之家族3'],
            hintTitle: '2026龙之家族3',
          ),
      const IndexedVideo(key: 'a12', name: 'House of the Dragon S01E01.mp4', folders: ['龙之家族']),
      const IndexedVideo(key: 'a20', name: '權力的遊戲前傳龍族.S02E01.mp4', folders: []),
    ];
    final p = CinemaProjection(CinemaBook('家'))..build([], files);
    final t = p.titles.single;
    expect(t.name, '龙之家族');
    expect(t.year, '2026');
    expect(t.episodes.map((e) => e.routes.length), [1, 1, 6, 6, 6]);
    expect(t.episodes[2].name, '第 3 季 第 1 集');
    expect(knownWorkTitle('2026龙之家族3', season: 3), '龙之家族');
    expect(knownWorkTitle('2026龙之家族3', season: 2), isNull);
    expect(knownWorkTitle('2026龙之家族3'), isNull);
    expect(knownWorkTitle('2026普通影片3', season: 3), isNull);
    expect(cleanWorkTitle('龙之家族3'), '龙之家族3');
  });
  test('TV subscriptions can match the same names without erasing the year boundary', () {
    VodTitle source(String id, String title, String year) => VodTitle(
      title,
      [VodEpisode('第1集', 'https://$id.invalid/v1'), VodEpisode('第2集', 'https://$id.invalid/v2')],
      id: '$id:1',
      category: '电视剧',
      year: year,
    );
    final cn = source('a', '聰明鎮', '2026');
    final en = source('b', 'Bloody Smart', '2026');
    final old = source('c', '聪明镇', '2005');
    expect(VodBox.matchesName(cn, 'Bloody Smart'), isTrue);
    expect(VodBox.matchesName(en, '聪明镇'), isTrue);
    expect(VodBox.merge([cn, en, old]).map((t) => t.episodes.first.routes.length), [2, 1]);
  });
  test('clean aliases locally while keeping punctuation, remakes, sequels and unrelated initials distinct', () {
    for (final title in [_mixed, '聰明鎮', '聪Ｃ明镇', 'Ｂｌｏｏｄｙ．Ｓｍａｒｔ', '聪明镇', '聪-Ｃ-明｜＃镇']) {
      expect(cleanWorkTitle(title), '聪明镇', reason: title);
      expect(catalogName(title), '聪明镇', reason: title);
      expect(knownWorkTitle(title), '聪明镇', reason: title);
    }
    expect(cleanWorkTitle('沉|#默※的真相'), '沉默的真相');
    expect(cleanWorkTitle('长安Y雪'), '长安Y雪');
    expect(knownWorkTitle('Blood Smart'), isNull);
    expect(knownWorkTitle('聪明镇2'), isNull);
    expect(knownWorkTitle('聪明镇/蓝光'), isNull);
    expect(knownWorkTitle('聰明鎮前傳'), isNull);
    expect(knownWorkTitle('權力的遊戲前傳：龍族'), '龙之家族');
    expect(catalogName('Game.Of.Thrones'), '权力的游戏');
    expect(catalogName('隱瞞之事'), '隐瞒之事');
    expect(catalogName('金粉世家'), '金粉世家');
  });

  test('ten episodes with two versions survive in either order and both names are searchable', () {
    final files = <IndexedVideo>[
      for (int i = 1; i <= 10; i++) IndexedVideo(key: 'a.$i', name: '$i.mp4', folders: const ['$_mixed (2026)']),
      for (int i = 1; i <= 10; i++) _file('b.$i', 'Bloody Smart', i),
    ];
    for (final order in [files, files.reversed.toList()]) {
      final p = CinemaProjection(CinemaBook('家庭'))..build([], order);
      final t = p.titles.single;
      expect(t.name, '聪明镇');
      expect(t.year, '2026');
      expect(t.episodes, hasLength(10));
      for (final (i, ep) in t.episodes.indexed) {
        expect(ep.routes.map((r) => r.url), unorderedEquals(['private:a.${i + 1}', 'private:b.${i + 1}']));
      }
      for (final name in ['聪明镇', '聰明鎮', 'Bloody Smart', 'bloody']) {
        expect(VodBox.matchesName(t, name), isTrue, reason: name);
      }
      expect(CinemaProjection.originals(t), isEmpty);
    }
    expect(files.first.folders.single, '$_mixed (2026)');
  });

  test('the same title in different years cannot absorb unverified or manually labeled works', () {
    final p = CinemaProjection(CinemaBook('甲'))..build([], [
      _file('c', 'Bloody Smart', 1),
      _file('e', _mixed, 1, year: '2009'),
      _file('u', '聪明镇', 1, year: ''),
      _file('m', '我的私人命名', 1, locked: true),
      _file('l', '隱瞞之事', 1, locked: true),
    ]);
    expect(p.titles, hasLength(5));
    expect(p.titles.map((t) => t.name), containsAll(['我的私人命名', '隱瞞之事']));
    expect(p.titles.every((t) => t.episodes.single.routes.length == 1), isTrue);
  });

  test(
    'migrate two independent pre-upgrade rows without losing alternate resume, watch state or another remake',
    () async {
      final old = CinemaBook('甲');
      final cn = jsonEncode(['聪c明|#镇', true, '2026', '']);
      final en = jsonEncode(['bloodysmart', true, '2026', '']);
      final other = jsonEncode(['bloodysmart', true, '2009', '']);
      old.favorite(cn, true, 10);
      old.setSkip(en, 22, 99);
      old.mark(cn, (1, 1, ''), const Duration(seconds: 15), const Duration(minutes: 5), file: 'c1', stamp: 20);
      old.mark(cn, (1, 2, ''), const Duration(seconds: 26), const Duration(minutes: 5), file: 'c2', stamp: 21);
      old.mark(en, (1, 1, ''), const Duration(seconds: 70), const Duration(minutes: 5), file: 'e1', stamp: 40);
      old.favorite(other, true, 1);
      (old.rows[cn] as Map<String, dynamic>)['watch'] = <String, dynamic>{
        'follow': true,
        'known': [10001, 10002],
        'watched': <String, dynamic>{'[1,2,""]': true},
      };
      (old.rows[en] as Map<String, dynamic>)['watch'] = <String, dynamic>{
        'hidden': true,
        'known': [10001, 10003],
        'infoId': '',
      };
      final files = [
        for (var i = 1; i <= 32; i++) _file('c$i', _mixed, i),
        for (var i = 1; i <= 32; i++) _file('e$i', 'Bloody Smart', i),
      ];
      final p = await CinemaProjection.compose(old, [], files);
      final t = p.titles.single;
      expect(t.favorite, isTrue);
      expect(t.introSeconds, 22);
      expect(t.last, 0);
      expect(t.episodes[0].position, 70000);
      expect(t.episodes[1].position, 26000);
      expect(p.choices(t, 0).map((v) => v.inSeconds), [70, 15]);
      expect(t.episodes.first.url, 'private:e1');
      expect(p.book.rows.keys, unorderedEquals([p.idFor(t), other]));
      final watch = (p.book.rows[p.idFor(t)] as Map<String, dynamic>)['watch'] as Map;
      expect(watch['hidden'], isTrue);
      expect(watch['follow'], isTrue);
      expect(watch['known'], [10001, 10002, 10003]);
      expect(watch['infoId'], '');
      expect((watch['watched'] as Map)['[1,2,""]'], isTrue);
      final again = await CinemaProjection.compose(p.book, [], files);
      expect(again.choices(again.titles.single, 0).map((v) => v.inSeconds), [70, 15]);
      expect(again.book.dirty, isFalse);
    },
  );
}
