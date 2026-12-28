import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/release_visuals.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

void main() {
  Work film(String name) => Work.result(
    VodTitle(
      name,
      [VodEpisode('正片', 'https://example.org/a.mp4')],
      poster: 'https://example.org/poster.jpg',
      info: const {'ratingSource': '360资源', 'rating': '3.0'},
    ),
  );
  test('separate cuts and ratings retain their playback identities without leaking into the label', () {
    expect(film('黄海157分钟版').displayTitle, '黄海');
    final wide = Work.result(VodTitle('辛特尔', [VodEpisode('正片', 'local')], poster: 'assets/living/sintel.png'));
    expect(wide.landscape, 'assets/living/sintel.png');
    expect(wide.posterArt, isEmpty);
    final extended = film('阿凡达 - Edition · Extended');
    expect(extended.displayTitle, '阿凡达');
    expect(extended.edition, contains('Extended'));
    expect(extended.ratingLabel, isEmpty);
    expect(extended.backdrop, isEmpty);
    expect(extended.landscape, isEmpty);
    expect(extended.posterArt, isNotEmpty);
    expect(extended.online!.episodes.single.routes.single.url, endsWith('a.mp4'));
    expect(film('无名的作品199分钟版').displayTitle, '无名的作品199分钟版');
  });
  test('display has one source of truth for available episodes, holes and catalogue release numbers', () {
    Work series(List<int> numbers, int count) => Work.result(
      VodTitle(
        '连续剧',
        [for (final n in numbers) VodEpisode('第 $n 集', 'https://example.org/$n.mp4')],
        category: '剧集',
        info: {'episodeTotal': '24', 'episodeUpdated': '$count'},
      ),
    );
    expect(series([1, 2, 3], 3).episodeLabel, '更新至 3 集');
    expect(series([1, 3], 3).episodeLabel, '已收录 2 / 24 集');
    expect(series([1, 2, 3], 4).episodeLabel, '已收录 3 / 24 集');
    expect(series(List.generate(24, (n) => n + 1), 24).episodeLabel, '全 24 集');
  });
  test('Bundled cast and character metadata remain independent of available photos', () {
    for (final (name, n, actor, role) in [
      ('甄嬛传', 51, '孙俪', 'Zhen Huan'),
      ('权力的游戏', 42, 'Peter Dinklage', 'Tyrion Lannister'),
    ]) {
      final r = releaseVisuals[name]!;
      final work = Work.result(
        VodTitle(name, [VodEpisode('第1集', 'one'), VodEpisode('第2集', 'two')], category: '剧集', year: r['year']!, info: r),
      );
      expect(work.castNames.length, greaterThanOrEqualTo(n), reason: name);
      expect(work.characterFor(actor), role);
    }
  });
  test('signed role assets resolve locally or have a public HTTPS origin', () {
    expect(releaseVisuals['甄嬛传']!['actor.孙俪'], isNotNull);
    expect(releaseVisuals['权力的游戏']!['clearLogo'], isNotNull);
    expect(releaseVisuals['龙之家族']!['still.1.1'], isNotNull);
    for (final row in releaseVisuals.values) {
      for (final e in row.entries) {
        if (!e.key.startsWith('still.') &&
            !e.key.startsWith('actor.') &&
            !['landscape', 'hero', 'clearLogo', 'poster'].contains(e.key)) {
          continue;
        }
        if (e.value.startsWith('assets/living/')) {
          expect(File(e.value).lengthSync(), greaterThan(0));
        } else {
          final url = Uri.parse(e.value);
          expect(url.scheme, 'https');
          expect(url.userInfo, isEmpty);
          expect(url.hasQuery, isFalse);
        }
      }
    }
  });
}
