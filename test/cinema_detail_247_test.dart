import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

const up = LogicalKeyboardKey.arrowUp;
const down = LogicalKeyboardKey.arrowDown;
const right = LogicalKeyboardKey.arrowRight;
const enter = LogicalKeyboardKey.select;
const back = LogicalKeyboardKey.escape;
const menu = LogicalKeyboardKey.contextMenu;

class _Library extends LivingLibrary {
  _Library(super.prefs, this.shelfWorks);
  @override
  final List<Work> shelfWorks;
  @override
  Work? resolve(Work item) => shelfWorks.where((w) => w.id == item.id).firstOrNull;
}

void main() {
  late List<int> plays;
  late List<String> opened;
  Future<void> mount(WidgetTester tester, List<Work> works) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1920, 1080);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final library = _Library(await SharedPreferences.getInstance(), works);
    addTearDown(library.dispose);
    plays = [];
    opened = [];
    await tester.pumpWidget(
      MaterialApp(
        home: CinemaDetail(
          library: library,
          item: works.first,
          onFavorite: () async {},
          onPlay: (episode, _) async {
            plays.add(episode);
          },
          onRelated: (work) => opened.add(work.id),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> keys(WidgetTester tester, List<LogicalKeyboardKey> steps) async {
    for (final key in steps) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  }

  testWidgets('A long synopsis opens directly and scrolls to the last line without triggering play', (tester) async {
    final text = '第一幕揭开了谜底。' * 130 + '最后一幕。';
    final movie = Work.result(
      VodTitle('一部电影', [VodEpisode('正片', 'film')], id: 'film', category: '电影', description: text),
    );
    await mount(tester, [movie]);
    expect(find.text('展开简介'), findsOneWidget);
    await keys(tester, [up, enter]);
    final scroll = find.ancestor(of: find.text(text), matching: find.byType(SingleChildScrollView));
    expect(scroll, findsOneWidget);
    final pos = tester.widget<SingleChildScrollView>(scroll).controller!.position;
    expect(pos.maxScrollExtent, greaterThan(0));
    await keys(tester, [for (var i = 0; i < 16; i++) down]);
    expect(pos.pixels, pos.maxScrollExtent);
    await keys(tester, [back, down]);
    expect(plays, isEmpty);
    await keys(tester, [enter]);
    expect(plays, [0]);
  });

  testWidgets('The seventeenth actor and beyond can be inspected with the remote', (tester) async {
    final movie = Work.result(
      VodTitle(
        '演员测试',
        [VodEpisode('正片', 'film')],
        id: 'film',
        category: '电影',
        info: {
          'actors': [for (var i = 1; i <= 42; i++) '演员$i', '演员9', '未知'].join(' / '),
          'character.演员42': '末位角色',
        },
      ),
    );
    expect(movie.castNames, hasLength(42));
    await mount(tester, [movie]);
    expect(find.text('展开简介'), findsNothing);
    await keys(tester, [down, down, for (var i = 1; i < 42; i++) right]);
    expect(find.textContaining('饰 末位角色'), findsOneWidget);
    await keys(tester, [enter]);
    expect(find.textContaining('饰  末位角色'), findsOneWidget);
    await keys(tester, [back]);
    expect(plays, isEmpty);
  });

  testWidgets('Horizontal episode strip, numeric jump, real trailers and cast matches use original IDs', (
    tester,
  ) async {
    final show = Work.result(
      VodTitle(
        '测试剧集',
        [for (int i = 1; i <= 76; i++) VodEpisode('第 $i 集', 'video-$i'), VodEpisode('官方预告片', 'real-preview')],
        id: 'show',
        category: '剧集',
        description: '一段足够长的剧情简介。' * 110,
        info: const {
          'actors': '甲演员 / 乙演员 / 丙演员 / 丁演员 / 戊演员 / 己演员 / 庚演员',
          'episode.1.2': '真实集名',
          'summary.1.2': '真实简介',
          'ratingSource': '360资源',
          'rating': '3.0',
        },
      ),
    );
    final other = Work.result(
      VodTitle('另一部电影', [VodEpisode('正片', 'other')], id: 'another', category: '电影', info: const {'actors': '乙演员'}),
    );
    await mount(tester, [show, other]);
    expect(find.text('选集'), findsOneWidget);
    expect(find.text('全部剧集'), findsNothing);
    expect(find.textContaining('未观看'), findsNothing);
    expect(find.text('24'), findsNothing);
    expect(find.textContaining('360资源'), findsNothing);
    expect(find.text('演员阵容'), findsNothing);
    await keys(tester, [down, right, enter]);
    expect(plays, [1]);
    expect(find.textContaining('真实集名'), findsOneWidget);
    expect(find.textContaining('真实简介'), findsOneWidget);
    await keys(tester, [menu, down, down, enter]);
    expect(find.text('60'), findsOneWidget);
    await keys(tester, [for (int i = 0; i < 11; i++) right, enter]);
    expect(plays, [1, 59]);
    await keys(tester, [back, down]);
    expect(find.text('演员阵容'), findsOneWidget);
    expect(find.text('相关作品'), findsOneWidget);
    await keys(tester, [enter, down, up, back, right, enter]);
    expect(plays, [1, 59, 76]);
    await keys(tester, [right, enter, enter, down, right, enter, enter]);
    expect(opened, [other.id, other.id]);
    await keys(tester, [back, back, enter]);
    expect(plays.last, 59);
  });

  testWidgets('A film without episode, cast or related data does not create fabricated actions', (tester) async {
    final movie = Work.result(
      VodTitle('独立电影', [VodEpisode('正片', 'movie')], id: 'film', category: '电影', description: '精简介绍。'),
    );
    await mount(tester, [movie]);
    await keys(tester, [down]);
    for (final absent in ['演员阵容', '相关作品', '预告片', '全部剧集']) {
      expect(find.text(absent), findsNothing);
    }
    await keys(tester, [enter, back, back, enter]);
    expect(plays, [0]);
  });
}
