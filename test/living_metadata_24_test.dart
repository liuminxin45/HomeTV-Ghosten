import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema_metadata.dart';
import 'package:ghosten_player/pages_tv/living/episode_inventory.dart';
import 'package:ghosten_player/pages_tv/living/naming_index.dart' show Data;
import 'package:ghosten_player/pages_tv/living/series_images.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

VodTitle show(String title, String year, int n) =>
    VodTitle(title, List.generate(n, (i) => VodEpisode('第 ${i + 1} 集', 'private:$i')), year: year, category: '剧集');
Data result(String title, int n) => {
  'code': 0,
  'data': {
    'longData': {
      'rows': [
        for (var i = 0; i < n; i++)
          {
            'cat_id': '2',
            'titleTxt': title,
            'en_id': 'right$i',
            'year': '${2026 - i}',
            'cover': 'https://p.ssl.qhimg.com/test.jpg',
          },
      ],
    },
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messages = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('living/vault');
  setUp(() {
    messages.setMockMethodCallHandler(channel, (call) async => null);
    messages.setMockMessageHandler('flutter/assets', (message) async {
      final key = utf8.decode(message!.buffer.asUint8List(message.offsetInBytes, message.lengthInBytes));
      if (key.startsWith('assets/living/')) return ByteData.sublistView(await File(key).readAsBytes());
      return null;
    });
  });
  tearDown(() {
    messages.setMockMessageHandler('flutter/assets', null);
    messages.setMockMethodCallHandler(channel, null);
  });
  test('offline release cards use correct editions, alias, exact images and separate episode counts', () async {
    final m = CinemaMetadata('家庭');
    await m.load();
    for (final (name, year, n, total) in [
      ('聪明镇', '2026', 10, 10),
      ('Bloody Smart', '2026', 10, 10),
      ('金粉世家', '2003', 40, 40),
      ('甄嬛传', '2011', 76, 76),
      ('隐瞒之事', '', 11, 24),
      ('风生水起', '2026', 24, 24),
      ('新聊斋', '2026', 10, 40),
    ]) {
      final t = show(name, year, n);
      final card = m.match(t);
      expect(card, isNotNull, reason: name);
      expect(card!.poster, isNotEmpty);
      final inventory = EpisodeInventory.fromTitle(t, card.info);
      expect(inventory.total, total, reason: name);
      expect(inventory.complete, n == total);
      if (name == '隐瞒之事') {
        expect(inventory.updated, 11);
        expect(inventory.gapLabel(1), isNull);
      }
      if (name == '聪明镇' || name == 'Bloody Smart') {
        expect(seriesImages[card.poster], isNotNull);
        expect(card.name, '聪明镇');
      }
    }
    for (final image in seriesImages.values) {
      expect(File(image).lengthSync(), greaterThan(1024));
    }
    expect(m.match(show('金粉世家', '2017', 30)), isNull);
    expect(m.match(show('隐瞒之事', '2026', 25)), isNull);
  });
  test('require complete per-season evidence before using a series-wide total', () async {
    final m = CinemaMetadata('家庭');
    await m.load();
    for (final (name, year, sizes) in [
      ('名姝', '2017', [8, 8, 8]),
      ('权力的游戏', '2011', [10, 10, 10, 10, 10, 10, 7, 6]),
    ]) {
      final eps = [
        for (final (i, n) in sizes.indexed)
          for (int j = 1; j <= n; j++) VodEpisode('第 ${i + 1} 季 第 $j 集', 'private:$i.$j'),
      ];
      final full = VodTitle(name, eps, year: year, category: '剧集');
      final card = m.match(full)!;
      expect(card.poster, isNotEmpty);
      final all = EpisodeInventory.fromTitle(full, card.info);
      expect(all.complete, isTrue);
      expect(all.total, eps.length);
      final some = EpisodeInventory.fromTitle(
        VodTitle(name, eps.take(eps.length - 1).toList(), category: '剧集'),
        card.info,
      );
      expect(some.complete, isFalse);
      expect(some.gapLabel(sizes.length), contains('${sizes.last}'));
      final single = EpisodeInventory.fromTitle(VodTitle(name, eps.take(3).toList(), category: '剧集'), card.info);
      expect(single.total, isNull);
    }
  });
  test('release movies and posters are bound to exact offline source records', () async {
    final m = CinemaMetadata('家庭');
    await m.load();
    final source = jsonDecode(File('assets/living/public_movies.json').readAsStringSync()) as Data;
    for (final row in (source['movies'] as List).whereType<Data>()) {
      final title = VodTitle(
        row['title'] as String,
        [VodEpisode('正片', 'private:1')],
        year: row['year'] as String,
        category: '电影',
      );
      final card = m.match(title);
      expect(card, isNotNull, reason: title.name);
      expect(CinemaMetadata.external(card!), isTrue);
      expect(card.info['catalog'], 'IMDb');
      expect(seriesImages[card.poster], 'assets/living/movie-${row['id']}.jpg');
    }
    expect(CinemaMetadata.picture('https://m.media-amazon.com/images/M/MV5other@._V1_.jpg'), isNull);
    expect(m.match(VodTitle('姐姐', [VodEpisode('正片', 'private:2')], year: '2021', category: '电影')), isNull);
  });
  test('A longer synopsis and whole credits require the same catalogue record', () async {
    final names = [for (int i = 0; i < 61; i++) '演员$i'];
    final synopsis = '繁华散尽，有些事情才刚刚开始。' * 50;
    for (final id in ['right0', 'wrong']) {
      final m = CinemaMetadata(
        '家庭',
        fetch: (u) async {
          if (u.path == '/index') {
            final data = result('云上城', 1);
            final group = (data['data'] as Data)['longData'] as Data;
            ((group['rows'] as List).first as Data).addAll(<String, String>{'description': '短版', 'actList': '演员0'});
            return data;
          }
          return {
            'data': {
              'ent_id': id,
              'title': '云上城',
              'pubdate': '2026',
              'actor': names,
              'description': synopsis,
              'total': 24,
              'upinfo': 12,
            },
          };
        },
      );
      await m.update({(title: '云上城', year: '2026', series: true): true}, lookup: true, active: () => true);
      final card = m.match(show('云上城', '2026', 11))!;
      expect(card.description, id == 'right0' ? synopsis : '短版');
      expect(card.info['actors'], id == 'right0' ? names.join(' / ') : '演员0');
    }
  });
  test('an individual request error does not block details for other titles', () async {
    final m = CinemaMetadata(
      '家庭',
      fetch: (u) async {
        if (u.path != '/index') {
          return {
            'data': {'title': '云上城', 'total': 24, 'upinfo': 12},
          };
        }
        if (u.queryParameters['kw'] == '月下城') throw const FormatException();
        return result('云上城', 1);
      },
    );
    await m.update(
      {(title: '月下城', year: '2026', series: true): true, (title: '云上城', year: '2026', series: true): true},
      lookup: true,
      active: () => true,
    );
    expect(m.match(show('月下城', '2026', 1)), isNull);
    final hit = m.match(show('云上城', '2026', 11))!;
    expect(hit.info['episodeTotal'], '24');
    expect(hit.info['episodeUpdated'], '12');
  });
  test('an ambiguous title remains unresolved with both candidates', () async {
    final m = CinemaMetadata('家庭', fetch: (u) async => result('云上城', 2));
    await m.update({(title: '云上城', year: '', series: true): true}, lookup: true, active: () => true);
    final t = show('云上城', '', 11);
    expect(m.match(t), isNull);
    expect(m.alternatives(t), hasLength(2));
  });
}
