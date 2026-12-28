import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/art.dart';
import 'package:ghosten_player/pages_tv/living/cinema.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/tv_icons.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _up = LogicalKeyboardKey.arrowUp;
const _down = LogicalKeyboardKey.arrowDown;
const _left = LogicalKeyboardKey.arrowLeft;
const _right = LogicalKeyboardKey.arrowRight;
const _ok = LogicalKeyboardKey.select;
const _menu = LogicalKeyboardKey.contextMenu;
const _back = LogicalKeyboardKey.escape;

class _Library extends LivingLibrary {
  _Library(super.prefs);
  @override
  List<Work> shelfWorks = [];
  final favoritesSet = <String>{};
  @override
  bool saved(Work item) => favoritesSet.contains(item.id);
  @override
  Work? resolve(Work item) => shelfWorks.where((w) => w.id == item.id).firstOrNull;
  void changed() => notifyListeners();
}

Work _example(int i, {bool series = false}) =>
    Work.result(VodTitle('测试电影$i', [VodEpisode('第 1 集', 'file-$i')], id: 'id$i', category: series ? '剧集' : '电影'));

Future<_Library> _setup(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(960, 540);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  return _Library(await SharedPreferences.getInstance());
}

Future<void> _press(WidgetTester tester, List<LogicalKeyboardKey> keys) async {
  for (final key in keys) {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }
}

Future<void> _hold(WidgetTester tester) async {
  await tester.sendKeyDownEvent(_ok);
  await tester.pump(const Duration(milliseconds: 570));
  await tester.sendKeyUpEvent(_ok);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('wall restores by work, navigates 4 x 2 rows and filters on focus', (tester) async {
    final lib = await _setup(tester);
    lib.shelfWorks = [for (var i = 0; i < 17; i++) _example(i, series: i == 6)];
    final focus = FocusNode();
    addTearDown(focus.dispose);
    final events = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: CinemaWall(
            library: lib,
            focusNode: focus,
            active: true,
            onHeader: () => events.add('header'),
            onOpen: (item) => events.add(item.title),
            onHold: (item) => events.add('hold ${item.title}'),
            onManage: () => events.add('manage'),
            onSearch: () => events.add('search'),
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pumpAndSettle();
    expect(find.text('影视库'), findsOneWidget);
    expect(find.text('全部影片'), findsOneWidget);
    expect(find.text('管理片库'), findsNothing);
    await _press(tester, [_up]);
    expect(find.text('管理片库'), findsOneWidget);
    expect(find.text('收藏'), findsOneWidget);
    await _press(tester, [_down]);
    // Moving focus before a held Select completes cancels both tap and menu.
    await tester.sendKeyDownEvent(_ok);
    await tester.pump(const Duration(milliseconds: 100));
    await _press(tester, [_right]);
    await tester.pump(const Duration(milliseconds: 550));
    await tester.sendKeyUpEvent(_ok);
    await tester.pumpAndSettle();
    expect(events, isEmpty);
    await _press(tester, [_left, _ok, _right, _down, _down, _ok]);
    expect(events, ['测试电影0', '测试电影9']);
    lib.shelfWorks = [_example(100), ...lib.shelfWorks];
    lib.changed();
    await tester.pumpAndSettle();
    await _hold(tester);
    expect(events.last, 'hold 测试电影9');
    await _press(tester, [_left, _ok, _menu, _back]);
    expect(events.sublist(3), ['测试电影8', 'manage', 'header']);
    await _press(tester, [_up, _up, _up, _right, _down, _ok]);
    expect(events.last, '测试电影6');
    await _press(tester, [_up, _right, _right]);
    expect(find.text('还没有收藏'), findsOneWidget);
    await _press(tester, [_down, _right, _ok, _left, _ok, _up, _right, _ok, _up]);
    expect(events.sublist(7), ['search', 'manage', 'manage', 'header']);
  });

  testWidgets('episodes navigate seasons, gaps and segments, long OK chooses one version', (tester) async {
    final lib = await _setup(tester);
    final item = Work.result(
      VodTitle(
        '测试长剧',
        [
          for (var i = 1; i <= 32; i++)
            VodEpisode('第 1 季 第 $i 集', 'video-$i', position: i == 2 ? 19000 : 0, duration: 90000),
          VodEpisode(
            '第 2 季 第 1 集',
            's2e1',
            primary: '1080p',
            sourceName: '来源 A',
            alternatives: [const VodRoute('4K', 's2e1b', sourceName: '来源 B')],
          ),
          VodEpisode('第 2 季 第 3 集', 's2e3'),
        ],
        last: 1,
        id: 'series',
        category: '剧集',
      ),
    );
    lib.shelfWorks = [item];
    final plays = <(int, int?)>[];
    int? restarted;
    var searched = false;
    await tester.pumpWidget(
      MaterialApp(
        home: CinemaDetail(
          library: lib,
          item: item,
          onPlay: (episode, route) async {
            plays.add((episode, route));
          },
          onFavorite: () async {},
          onRestart: (episode) async {
            restarted = episode;
          },
          onSearch: () {
            searched = true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('继续播放 · 第 2 集'), findsOneWidget);
    expect(find.text('从头播放'), findsNothing);
    await _press(tester, [_ok, _right, _right, _right, _right, _right, _ok]);
    expect(find.text('从头播放'), findsOneWidget);
    expect(find.textContaining('选择集数区间'), findsOneWidget);
    await _press(tester, [_ok]);
    expect(plays, [(1, null)]);
    expect(restarted, 1);
    await _press(tester, [_menu, _down, _ok, _ok]);
    expect(plays.last, (24, null));
    await _press(tester, [_up, _up, _up, _right, _right, _ok, _down, _ok]);
    expect(find.textContaining('第 2 集暂缺'), findsOneWidget);
    await _hold(tester);
    expect(find.text('自动选择'), findsOneWidget);
    expect(find.textContaining('来源'), findsNothing);
    expect(find.textContaining('4K'), findsOneWidget);
    await _press(tester, [_down, _down, _ok]);
    expect(plays, [(1, null), (24, null), (32, 1)]);
    final episode = item.online!.episodes[32];
    episode
      ..pinned = true
      ..route = 1;
    await _press(tester, [_ok]);
    expect(plays.last, (32, 1));
    await _hold(tester);
    await _press(tester, [_up, _up, _ok]);
    expect(plays.last, (32, null));
    expect(episode.pinned, isTrue);
    await _press(tester, [_menu, _back, _right, _ok]);
    expect(plays.last, (33, null));
    await _press(tester, [_up, _right, _right, _right, _right, _right, _ok]);
    expect(find.text('搜索'), findsOneWidget);
    await _press(tester, [_ok]);
    expect(searched, isTrue);
  });

  testWidgets('movies have no grid, favorite toggles immediately, single episode series keeps grid', (tester) async {
    final lib = await _setup(tester);
    var item = _example(0);
    int? played;
    Future<void> mount() async {
      await tester.pumpWidget(
        MaterialApp(
          home: CinemaDetail(
            library: lib,
            item: item,
            onPlay: (episode, route) async {
              played = episode;
            },
            onFavorite: () async {
              lib.favoritesSet.add(item.id);
              lib.changed();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await mount();
    expect(find.text('选集'), findsNothing);
    await _press(tester, [_ok, _right]);
    final target = find.byWidgetPredicate((w) => w is ActionPill && w.focused);
    expect(tester.widget<ActionPill>(target).label, '收藏');
    final before = tester.getSize(target);
    await _press(tester, [_ok]);
    expect(played, 0);
    expect(tester.widget<ActionPill>(target).label, '已收藏');
    expect(tester.getSize(target), before);
    expect(find.descendant(of: target, matching: find.byIcon(TvIcons.bookmark_rounded)), findsOneWidget);
    item = _example(1, series: true);
    await mount();
    expect(find.text('选集'), findsWidgets);
    expect(find.text('1'), findsOneWidget);
  });
}
