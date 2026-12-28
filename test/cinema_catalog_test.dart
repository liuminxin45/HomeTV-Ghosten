import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema_catalog.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/media_search.dart';
import 'package:ghosten_player/pages_tv/living/quark_index.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

IndexedVideo file(
  String k,
  String name, {
  List<String> folders = const [],
  int seconds = 0,
  bool available = true,
  String overrideTitle = '',
}) => IndexedVideo(
  key: k,
  name: name,
  folders: folders,
  available: available,
  overrideTitle: overrideTitle,
  position: Duration(seconds: seconds),
  total: Duration(seconds: seconds > 0 ? 3600 : 0),
  rank: 0,
);

VodTitle site(String id, String name) => VodTitle(
  name,
  [
    for (final i in [3, 8, 11])
      VodEpisode(
        '第$i集',
        'https://$id.example/$i',
        sourceId: id,
        alternatives: [VodRoute('B', 'https://$id.example/$i-b', sourceId: id)],
      ),
  ],
  id: '$id:12',
  year: '2011',
  category: '电视剧',
  origins: {id: '$id:12'},
);

void main() {
  test('a stale selection follows the same work, season, episode and locked route only', () {
    final old = site('foo', '测试剧集');
    final refreshed = site('foo', '测试剧集');
    refreshed.episodes.insert(1, VodEpisode('第4集', 'https://foo.example/4', sourceId: 'foo'));
    final candidates = refreshed.episodes[2].routes;
    candidates.insert(0, candidates.removeLast());
    expect(CinemaProjection.remap(old, refreshed, 1, 1), (episode: 2, route: 0));
    expect(CinemaProjection.remap(old, refreshed, 1, null), (episode: 2, route: null));
    expect(CinemaProjection.remap(old, site('foo', '测试剧集 导演版'), 1, 1), isNull);
    expect(CinemaProjection.remap(old, site('foo', '测试剧集 第2季'), 1, 1), isNull);
    candidates.removeAt(0);
    expect(CinemaProjection.remap(old, refreshed, 1, 1), isNull);
    refreshed.episodes.removeAt(2);
    expect(CinemaProjection.remap(old, refreshed, 1, null), isNull);
    expect(CinemaProjection.remap(old, refreshed, -1, null), isNull);
    expect(CinemaProjection.remap(old, refreshed, 1, 44), isNull);
  });

  test('a fresh projection cannot reinterpret old slot positions after insertion and deletion', () {
    CinemaProjection snapshot(List<int> numbers) => CinemaProjection(CinemaBook('remap'))..build([], [
      for (final number in numbers) file('q.slot.$number', '第$number集.mp4', folders: ['甄嬛传']),
    ]);
    final old = snapshot([1, 3]).titles.single;
    final changed = snapshot([1, 2, 3]);
    final now = changed.titles.single;
    expect(changed.episodeFor(old, 1), (1, 3, ''));
    expect(changed.episodeFor(now, 1), (1, 2, ''));
    expect(CinemaProjection.remap(old, now, 1, 0), (episode: 2, route: 0));
    final shorter = snapshot([1, 2]);
    expect(shorter.episodeFor(now, 2), (1, 3, ''));
    expect(CinemaProjection.remap(now, shorter.titles.single, 2, 0), isNull);
  });

  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const vault = MethodChannel('living/vault');
  final data = <String, String>{};
  setUp(() {
    data.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return data[call.arguments];
      if (call.method == 'write') {
        final args = call.arguments as Map;
        data[args['key'] as String] = args['value'] as String;
      }
      return null;
    });
  });
  test('large catalogue keeps verified bindings and migration state across an isolate', () async {
    final files = [for (int i = 1; i <= 76; i++) file('a.$i', '甄嬛传 S01E$i.mp4', seconds: i == 1 ? 11 : 0)];
    final combined = await CinemaProjection.compose(CinemaBook('甲'), [], files);
    expect(combined.titles.single.episodes.length, 76);
    expect(combined.privateFiles['private:a.1'], same(files.first));
    expect(combined.titles.single.episodes.first.position, 11000);
    expect(CinemaProjection.originals(combined.titles.single), isEmpty);
  });
  tearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, null));
  test(
    'two accounts and three stations keep all eight candidates for episode 8; selecting never exports a private route',
    () {
      final a = [for (var i = 1; i <= 8; i++) file('a.$i', '后宫·甄嬛传.S01E$i.1080p.mkv')];
      final b = [
        for (var i = 8; i <= 12; i++) file('b.$i', '第 $i 集.mp4', folders: ['甄嬛传', '第一季']),
      ];
      final sources = [site('x', '甄嬛传'), site('y', '後宮·甄嬛傳'), site('z', '甄嬛传')];
      final book = CinemaBook('甲');
      final local = CinemaProjection(book)..build([], [...a, ...b, a.first]);
      final work = MediaSearch.merge([Work.result(local.titles.single), ...sources.map(Work.result)], book).single;
      final t = work.online!;
      expect(t.episodes, hasLength(12));
      expect(t.episodes[7].routes, hasLength(8));
      expect(t.episodes[8].url, 'private:b.9');
      expect(jsonEncode(CinemaProjection.originals(t)), isNot(contains('private:')));
      expect(
        sources.expand((t) => t.episodes).expand((e) => e.routes).any((r) => r.url.startsWith('private:')),
        isFalse,
      );
    },
  );
  test(
    'selected season, file parsing, cold start, legacy conflict, later short resume wins, another member and revoked sources',
    () async {
      final a = [
        for (int i = 1; i <= 10; i++)
          file(
            'a.$i',
            'Game.of.Thrones.S01E${i.toString().padLeft(2, '0')}.2160p.UHD.BluRay.HDR.x265.mkv',
            folders: ['权力的游戏 (2011) 蓝光重编码版', '第1季 2160p UHD'],
            seconds: i == 1 ? 11 : 0,
          ),
      ];
      final b = file('b.1', '权力的游戏.S01E01.mkv', seconds: 56);
      final book = CinemaBook('甲');
      var p = CinemaProjection(book)..build([], a);
      expect(p.titles.single.name, '权力的游戏');
      expect(p.titles.single.year, '2011');
      expect(p.titles.single.episodes, hasLength(10));
      expect(p.titles.single.episodes.first.resume.inSeconds, 11);
      await book.save();
      final fresh = CinemaBook('甲');
      await fresh.load();
      p = CinemaProjection(fresh)..build([], [...a, b]);
      final t = p.titles.single;
      expect(p.choices(t, 0).map((d) => d.inSeconds), [11, 56]);
      fresh.favorite(p.idFor(t), true, 10);
      fresh.mark(
        p.idFor(t),
        p.episodeFor(t, 0),
        const Duration(seconds: 4),
        const Duration(hours: 1),
        file: a.first.key,
      );
      await fresh.save();
      p = CinemaProjection(fresh)..build([], [b]);
      expect(p.titles.single.episodes.single.resume.inSeconds, 4);
      expect(p.titles.single.favorite, isTrue);
      expect(p.choices(p.titles.single, 0), isEmpty);
      expect((CinemaProjection(fresh)..build([], [])).titles, isEmpty);
      final other = CinemaBook('乙');
      await other.load();
      expect(other.rows, isEmpty);
    },
  );
  test('per-series skip survives reload, new episodes, source replacement and clearing history', () async {
    final book = CinemaBook('甲');
    final local = [file('a.1', '甄嬛传.S01E01.mkv'), file('a.8', '甄嬛传.S01E08.mkv')];
    final before = await CinemaProjection.compose(book, [site('x', '甄嬛传')], local);
    final title = before.titles.single;
    final key = before.idFor(title);
    expect(title.episodes[2].routes, hasLength(3));
    book.setSkip(key, 87, 125);
    book.mark(key, before.episodeFor(title, 2), const Duration(seconds: 30), const Duration(hours: 1), file: 'a.8');
    await book.save();

    final fresh = CinemaBook('甲');
    await fresh.load();
    final updated = await CinemaProjection.compose(
      fresh,
      [site('y', '后宫·甄嬛传')],
      [...local, file('b.12', '甄嬛传.S01E12.mp4'), file('b.21', '甄嬛传.S02E01.mp4')],
    );
    final next = updated.titles.single;
    expect(updated.idFor(next), key);
    expect((next.introSeconds, next.endingSeconds), (87, 125));
    expect(next.episodes[0].url, 'private:a.1');
    expect(next.episodes[1].url, 'https://y.example/3');
    expect(next.episodes[2].url, 'private:a.8');
    expect([for (final i in next.episodes.indexed) next.startFor(i.$1).inSeconds], [87, 87, 30, 87, 87, 87]);

    fresh.clearHistory();
    await fresh.save();
    final restart = CinemaBook('甲');
    await restart.load();
    final publicOnly = (await CinemaProjection.compose(restart, [site('z', '甄嬛传')], [])).titles.single;
    expect((publicOnly.introSeconds, publicOnly.endingSeconds), (87, 125));
    expect(publicOnly.startFor(1).inSeconds, 87);
    final privateOnly = (await CinemaProjection.compose(restart, [], local)).titles.single;
    expect((privateOnly.introSeconds, privateOnly.endingSeconds), (87, 125));
    expect(privateOnly.startFor(1).inSeconds, 87);
  });

  test('skip settings are scoped to member and work, can be bounded and explicitly disabled', () async {
    Future<CinemaProjection> read(String member) async {
      final book = CinemaBook(member);
      await book.load();
      return CinemaProjection.compose(book, [site('x', '甄嬛传'), site('y', '另一部剧')], []);
    }

    VodTitle drama(CinemaProjection p) => p.titles.singleWhere((t) => t.name == '甄嬛传');
    (int, int) skip(VodTitle t) => (t.introSeconds, t.endingSeconds);
    final a = await read('甲');
    a.book.setSkip(a.idFor(drama(a)), 91, 72);
    await a.book.save();
    final b = await read('乙');
    expect(skip(drama(b)), (0, 0));
    b.book.setSkip(b.idFor(drama(b)), -10, 555);
    await b.book.save();
    expect(skip(drama(await read('乙'))), (0, 300));
    final again = await read('甲');
    expect(skip(drama(again)), (91, 72));
    expect(skip(again.titles.singleWhere((t) => t.name == '另一部剧')), (0, 0));
    again.book.setSkip(again.idFor(drama(again)), 0, 0);
    await again.book.save();
    expect(skip(drama(await read('甲'))), (0, 0));
    expect(skip(drama(await read('乙'))), (0, 300));
  });

  test('local candidates carry resolution, audio, codec and dynamic range from file and folder metadata', () {
    final p = CinemaProjection(CinemaBook('甲'))..build(
      [site('x', '甄嬛传')],
      [
        file('a', '甄嬛传.S01E08.2160p.国语.REMUX.x265.DoVi.HDR.mkv'),
        file('b', '甄嬛传.S01E08.1080p.AV1.mkv', folders: ['粤语 HDR']),
        file('c', '甄嬛传.S01E08.4320p.原声.H.265.mkv'),
        file('d', '甄嬛传.S01E08.mp4'),
      ],
    );
    final routes = p.titles.single.episodes[1].routes;
    expect(
      {
        for (final r in routes)
          if (p.privateFiles.containsKey(r.url)) r.url: r.name,
      },
      {
        'private:a': '4K · 国语 · REMUX · HEVC · Dolby Vision',
        'private:b': '1080P · 粤语 · AV1 · HDR',
        'private:c': '8K · 原声 · HEVC',
        'private:d': '默认',
      },
    );
  });

  test('seasons, remakes, movie, extra and alternate cut do not share slots', () {
    final p = CinemaProjection(CinemaBook('甲'))..build([], [
      file('a', '示例 (2001).mkv'),
      file('b', '示例 (2002).mp4'),
      file('c', '示例 (2002) 导演剪辑版.mkv'),
      file('d', '示例 (2002) 第一季第1集.mkv'),
      file('e', '02.mkv', folders: ['示例 (2002)', '第二季']),
      file('f', '示例 预告.mkv'),
      file('g', '示例 (2002) EP03.mp4'),
    ]);
    expect(p.titles, hasLength(4));
    final series = p.titles.singleWhere((t) => t.series);
    expect(series.episodes.map((e) => e.name), ['第 1 季 第 1 集', '第 1 季 第 3 集', '第 2 季 第 2 集']);
    expect(p.privateFiles, hasLength(6));
  });
  test('manual correction retains the same file bookmark without changing an unrelated work', () {
    final book = CinemaBook('甲');
    final p = CinemaProjection(book)..build([], [file('a', '旧剧名 S01E01.mp4', seconds: 5)]);
    final t = p.titles.single;
    book.mark(p.idFor(t), p.episodeFor(t, 0), const Duration(seconds: 15), const Duration(hours: 1), file: 'a');
    final next = CinemaProjection(book)..build([], [file('a', '旧剧名 S01E01.mp4', overrideTitle: '更正剧名')]);
    expect(next.titles.single.name, '更正剧名');
    expect(next.titles.single.episodes.first.resume.inSeconds, 15);
  });
}
