import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema.dart';
import 'package:ghosten_player/pages_tv/living/episode_inventory.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

VodTitle series(List<String> names, {String title = '测试剧', int? total, int? updated, String? poster, int? resume}) =>
    VodTitle(
      title,
      [
        for (final (i, name) in names.indexed)
          VodEpisode(
            name,
            'local-$i',
            duration: 120000,
            position: resume == i ? 14000 : 0,
            alternatives: const [VodRoute('备用', 'backup')],
          ),
      ],
      id: title,
      category: '剧集',
      poster: poster,
      last: resume ?? 0,
      info: {if (total != null) 'episodeTotal': '$total', if (updated != null) 'episodeUpdated': '$updated'},
    );
List<String> labels(int n) => List.generate(n, (i) => '第 ${i + 1} 集');

class _Library extends LivingLibrary {
  _Library(super.prefs);
  @override
  List<Work> shelfWorks = [];
  @override
  bool saved(Work item) => false;
  @override
  Work? resolve(Work item) => shelfWorks.where((w) => w.id == item.id).firstOrNull;
  void refresh() => notifyListeners();
}

Future<_Library> _setup(WidgetTester tester) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(1920, 1080);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  return _Library(await SharedPreferences.getInstance());
}

void main() {
  test('picker distinguishes candidates by source and public title, without exposing provider identifiers', () {
    final candidate = VodTitle(
      'Bloody Smart',
      [],
      id: 'catalog.tvmaze.1234',
      year: '2026',
      info: {'catalog': 'TVmaze'},
    );
    expect(metadataChoiceLabel(candidate, 0), 'TVmaze · Bloody Smart · 2026');
  });
  test('deduplicate versions and distinguish progress, released titles and complete titles', () {
    final complete = series([...labels(76), '预告', '第 3 集', '第 4 集花絮'], total: 76, updated: 76, resume: 1);
    final count = EpisodeInventory.fromTitle(complete);
    expect(count.complete, isTrue);
    expect(count.recorded, 76);
    expect(count.cardLabel(complete), '全 76 集 · 看到第 2 集');
    expect(count.gapLabel(1), isNull);
    final ongoing = series(labels(11), total: 24, updated: 11);
    final ongoingCount = EpisodeInventory.fromTitle(ongoing);
    expect(ongoingCount.complete, isFalse);
    expect(ongoingCount.cardLabel(ongoing), '更新至 11 集 · 共 24 集');
    expect(ongoingCount.collectionLabel, '已收录 11 集');
    expect(ongoingCount.gapLabel(1), isNull);
    final short = series(['EP01']);
    expect(EpisodeInventory.fromTitle(short).cardLabel(short), '已收录 1 集');
    final unnamed = series(['终章', '预告', '特别收录'], total: 3);
    expect(EpisodeInventory.fromTitle(unnamed).cardLabel(unnamed), '已收录 2 条');
    final film = VodTitle('电影', [VodEpisode('正片', 'dummy')], category: '电影');
    expect(EpisodeInventory.fromTitle(film).cardLabel(film), isEmpty);
  });
  test('head and middle gaps, released tail, stale counts and seasons are handled independently', () {
    final t = series(['S01E05', 'S01E02', 'EP3', 'S01E05', '第 4 集预告'], total: 10, updated: 7);
    final count = EpisodeInventory.fromTitle(t);
    expect(count.recorded, 3);
    expect(count.cardLabel(t), '已收录 3 / 10 集');
    expect(count.gapLabel(1), '第 1、4、6–7 集暂缺');
    expect(EpisodeInventory.fromTitle(t, {'episodeTotal': '3'}).total, isNull);
    expect(EpisodeInventory.fromTitle(t, {'episodeUpdated': '3'}).updated, isNull);
    expect(EpisodeInventory.fromTitle(t, {'episodeTotal': '10'}).gapLabel(1), '第 1、4 集暂缺');
    final many = series(['S01E01', 'S02E01', 'S02E03', '第 2 季 第 3 集'], total: 3, updated: 3);
    final seasons = EpisodeInventory.fromTitle(many);
    expect(seasons.total, isNull);
    expect(seasons.complete, isFalse);
    expect(seasons.recorded, 3);
    expect(seasons.gapLabel(1), isNull);
    expect(seasons.gapLabel(2), '第 2 集暂缺');
  });
  test('new episode notifications never count duplicate variants or trailers', () {
    final title =
        series(['第 1 集', 'EP1', '第 2 集', '第 3 集预告'], total: 2, updated: 2)
          ..favorite = true
          ..seenEpisodes = 1;
    expect(EpisodeInventory.fromTitle(title).cardLabel(title), '全 2 集 · 新增 1 集');
  });
  testWidgets('portrait and landscape retain counts with and without covers after metadata arrives', (tester) async {
    final library = await _setup(tester);
    final focus = FocusNode();
    addTearDown(focus.dispose);
    library.shelfWorks = [
      Work.result(
        series(labels(76), title: '甄嬛传', total: 76, updated: 76, resume: 1, poster: 'assets/living/sintel.png'),
      ),
      Work.result(series(labels(11), title: '隐瞒之事', total: 24, updated: 11)),
      Work.result(series(labels(40), title: '金粉世家')),
      for (var i = 0; i < 12; i++) Work.result(series(['S99E1234', 'S99E1235'], title: '测试长篇作品名称第$i部扩展版', resume: 1)),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: CinemaWall(
            library: library,
            focusNode: focus,
            active: true,
            onHeader: () {},
            onManage: () {},
            onOpen: (_) {},
            onSearch: () {},
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pumpAndSettle();
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    Future<void> check() async {
      // The selected card owns the only secondary label. Moving focus
      // must restore each work's own inventory and clear its neighbour's.
      expect(find.text('第 2 集  ·  剩 2 分钟'), findsOneWidget);
      expect(find.text('更新至 11 集'), findsNothing);
      await press(LogicalKeyboardKey.arrowRight);
      expect(find.text('第 2 集  ·  剩 2 分钟'), findsNothing);
      expect(find.text('更新至 11 集'), findsOneWidget);
      await press(LogicalKeyboardKey.arrowRight);
      expect(find.text('已收录 40 集'), findsOneWidget);
      expect(find.text('更新至 11 集'), findsNothing);
    }

    await check();
    for (final key in [LogicalKeyboardKey.arrowUp, LogicalKeyboardKey.arrowRight, LogicalKeyboardKey.arrowDown]) {
      await press(key);
    }
    await check();
    library.shelfWorks[2] = Work.result(
      series(labels(40), title: '金粉世家', total: 40, poster: 'assets/living/sintel.png'),
    );
    library.refresh();
    await tester.pumpAndSettle();
    expect(find.text('全 40 集'), findsOneWidget);
    expect(find.text('已收录 40 集'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('details show provider counts and gaps without inventing episode positions for extras', (tester) async {
    final library = await _setup(tester);
    final work = Work.result(series(['EP01', '第 3 集', '预告'], total: 24, updated: 4));
    library.shelfWorks = [work];
    int? played;
    await tester.pumpWidget(
      MaterialApp(
        home: CinemaDetail(
          library: library,
          item: work,
          onPlay: (i, r) async {
            played = i;
          },
          onFavorite: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final part in ['已收录 2 集', '更新至 4 集 · 共 24 集', '第 2、4 集暂缺']) {
      expect(find.textContaining(part), findsOneWidget);
    }
    expect(find.text('预告'), findsOneWidget);
    for (final key in [LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowRight, LogicalKeyboardKey.select]) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }
    expect(played, 1);
    expect(tester.takeException(), isNull);
  });
}
