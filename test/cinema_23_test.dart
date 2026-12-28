import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema.dart';
import 'package:ghosten_player/pages_tv/living/cinema_hero.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/motion.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Library extends LivingLibrary {
  _Library(super.prefs);
  @override
  final List<Work> shelfWorks = [
    for (int i = 0; i < 22; i++)
      Work.result(
        VodTitle(
          '长安旧事第${i + 1}部',
          [for (int ep = 1; ep <= 32; ep++) VodEpisode('第 1 季 第 $ep 集', 'video-$i-$ep')],
          id: 'title-$i',
          category: '剧集',
        ),
      ),
  ];
  @override
  Work? resolve(Work item) => shelfWorks.where((w) => w.id == item.id).firstOrNull;
  void prepend() {
    shelfWorks.insert(0, shelfWorks.removeLast());
    notifyListeners();
  }
}

const _ok = LogicalKeyboardKey.select;
const _left = LogicalKeyboardKey.arrowLeft;
const _right = LogicalKeyboardKey.arrowRight;
const _down = LogicalKeyboardKey.arrowDown;
const _up = LogicalKeyboardKey.arrowUp;
const _back = LogicalKeyboardKey.escape;

Future<void> _keys(WidgetTester tester, List<LogicalKeyboardKey> keys) async {
  for (final key in keys) {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }
}

Future<_Library> _mount(WidgetTester tester, {bool reduce = false}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(960, 540);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({'living.ui.motion': !reduce});
  final library = _Library(await SharedPreferences.getInstance());
  final focus = FocusNode();
  final sidebar = ValueNotifier(false);
  addTearDown(focus.dispose);
  addTearDown(sidebar.dispose);
  addTearDown(library.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Material(
        child: Builder(
          builder:
              (context) => ValueListenableBuilder<bool>(
                valueListenable: sidebar,
                builder:
                    (_, open, _) => Stack(
                      fit: StackFit.expand,
                      children: [
                        Offstage(
                          child: CinemaHero(
                            item: library.shelfWorks.first,
                            enabled: false,
                            child: const SizedBox.shrink(),
                          ),
                        ),
                        CinemaWall(
                          library: library,
                          focusNode: focus,
                          active: !open,
                          onHeader: () => sidebar.value = true,
                          onOpen:
                              (item) => Navigator.of(context).push(
                                TvPageRoute<void>(
                                  transitionDuration: const Duration(milliseconds: 260),
                                  reverseTransitionDuration: const Duration(milliseconds: 220),
                                  transitionsBuilder: (_, _, _, child) => child,
                                  pageBuilder:
                                      (_, _, _) => CinemaDetail(
                                        library: library,
                                        item: item,
                                        onPlay: (_, _) async {},
                                        onFavorite: () async {},
                                      ),
                                ),
                              ),
                          onSearch: () {},
                          onManage: () {},
                          onHold: (_) {},
                        ),
                        if (open)
                          Center(
                            child: TextButton(
                              onPressed: () {
                                sidebar.value = false;
                                focus.requestFocus();
                              },
                              child: const Text('入口'),
                            ),
                          ),
                      ],
                    ),
              ),
        ),
      ),
    ),
  );
  focus.requestFocus();
  await tester.pumpAndSettle();
  return library;
}

void main() {
  final flight = find.byKey(const ValueKey('cinema-art-flight'));

  testWidgets('poster travels to detail and back, leaving no ghost or stale focus', (tester) async {
    await _mount(tester);
    for (final key in [_ok, _back]) {
      await tester.sendKeyEvent(key);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 55));
      expect(flight, findsOneWidget);
      expect(tester.getSize(flight).width, inExclusiveRange(204, 960));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(flight, findsNothing);
    }
    expect(find.text('长安旧事第1部'), findsOneWidget);
    await _keys(tester, [_right, _ok]);
    expect(find.byType(CinemaDetail), findsOneWidget);
    expect(find.text('长安旧事第2部'), findsOneWidget);
  });
  testWidgets('reduced motion disables hero even with an animated parent route', (tester) async {
    await _mount(tester, reduce: true);
    await tester.sendKeyEvent(_ok);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(flight, findsNothing);
    await tester.pumpAndSettle();
    expect(find.byType(CinemaDetail), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('left edge opens sidebar, category supports six columns and restores by identity', (tester) async {
    final library = await _mount(tester);
    expect(find.byType(CinemaHero), findsNWidgets(8));
    await _keys(tester, [_up, _right, _down]);
    expect(find.byType(CinemaHero), findsNWidgets(12));
    await _keys(tester, [_down, _left]);
    expect(find.text('入口'), findsOneWidget);
    library.prepend();
    await tester.pumpAndSettle();
    await tester.tap(find.text('入口'));
    await tester.pumpAndSettle();
    await _keys(tester, [_ok]);
    expect(find.text('长安旧事第7部'), findsOneWidget);
    await _keys(tester, [_back, _up, _up, _up]);
    expect(find.text('入口'), findsOneWidget);
  });
}
