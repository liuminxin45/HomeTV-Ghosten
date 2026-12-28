import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/art.dart';
import 'package:ghosten_player/pages_tv/living/cinema.dart';
import 'package:ghosten_player/pages_tv/living/cinema_hero.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/release_visuals.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _left = LogicalKeyboardKey.arrowLeft;
const _right = LogicalKeyboardKey.arrowRight;
const _up = LogicalKeyboardKey.arrowUp;
const _down = LogicalKeyboardKey.arrowDown;
const _name = '田野之上与漫长夏日之后的星空特别篇第一季';

class _WallLibrary extends LivingLibrary {
  _WallLibrary(super.prefs);
  @override
  final shelfWorks = [
    for (int i = 0; i < 28; i++)
      Work.result(
        VodTitle(
          i == 0 ? _name : '影片$i',
          [VodEpisode('第 1 集', 'local-$i')],
          id: 'item-$i',
          category: i < 14 ? '剧集' : '电影',
          year: '2023',
          poster: i == 1 ? releaseVisuals['甄嬛传']!['poster'] : null,
        ),
      ),
  ];
  @override
  bool saved(Work item) => item.id == shelfWorks.first.id;
}

Future<void> _mount(WidgetTester tester, {bool reduce = false}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(960, 540);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({'living.ui.motion': !reduce});
  final lib = _WallLibrary(await SharedPreferences.getInstance());
  final focus = FocusNode();
  addTearDown(focus.dispose);
  addTearDown(lib.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Material(
        child: CinemaWall(
          library: lib,
          focusNode: focus,
          active: true,
          onHeader: () {},
          onManage: () {},
          onSearch: () {},
          onOpen: (_) {},
        ),
      ),
    ),
  );
  focus.requestFocus();
  await tester.pumpAndSettle();
}

Future<void> _step(WidgetTester tester, List<LogicalKeyboardKey> keys) async {
  for (final key in keys) {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }
}

Finder _cover(int i) => find.byKey(ValueKey('cover-subscription:item-$i'));
bool _focused(WidgetTester tester, int i) =>
    tester.widget<Semantics>(find.byKey(ValueKey('cinema-subscription:item-$i'))).properties.focused ?? false;

void main() {
  testWidgets('four wide columns, six equal posters, partial next row and an uncut full title', (tester) async {
    await _mount(tester);
    expect(tester.getSize(_cover(0)).aspectRatio, closeTo(16 / 9, .0001));
    expect(find.byType(CinemaHero), findsNWidgets(8));
    expect(tester.widget<WideTileArt>(find.byType(WideTileArt)).showFallbackTitle, isTrue);
    expect(tester.widget<Image>(find.byType(Image)).fit, BoxFit.contain);
    await _step(tester, [_up, _right, _down]);
    expect(tester.getSize(_cover(0)).aspectRatio, closeTo(2 / 3, .0001));
    expect(find.byType(CinemaHero), findsNWidgets(12));
    expect(tester.getBottomLeft(_cover(6)).dy, greaterThan(540));
    final name = tester.widget<Text>(find.text(_name));
    expect(name.maxLines, isNull);
    expect(name.overflow, isNull);
    expect(tester.getBottomLeft(find.text(_name)).dy, lessThan(tester.getTopLeft(_cover(6)).dy));
    await _step(tester, [_down]);
    expect(_focused(tester, 6), isTrue);
    expect(tester.getBottomLeft(_cover(6)).dy, lessThan(490));
    await _step(tester, [_down, _right]);
    expect(_focused(tester, 13), isTrue);
    expect(tester.getBottomLeft(_cover(13)).dy, lessThan(490));
    await _step(tester, [_up, _up, _up, _right, _down]);
    expect(tester.getSize(_cover(14)).aspectRatio, closeTo(2 / 3, .0001));
    expect(find.text('2023'), findsOneWidget);
    await _step(tester, [_up, _right, _down]);
    expect(tester.getSize(_cover(0)).aspectRatio, closeTo(16 / 9, .0001));
    expect(find.byType(CinemaHero), findsOneWidget);
  });

  testWidgets('rapid direction reversals keep one focused poster, no stale tickers', (tester) async {
    await _mount(tester);
    await _step(tester, [_up, _right, _down]);
    for (final key in [_down, _right, _right, _down, _up, _left, _up, _down]) {
      await tester.sendKeyEvent(key);
      await tester.pump(const Duration(milliseconds: 38));
    }
    await tester.pumpAndSettle();
    expect(_focused(tester, 6), isTrue);
    expect(tester.widgetList<CinemaHero>(find.byType(CinemaHero)).where((hero) => hero.enabled), hasLength(1));
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduce motion reveals the selected lower row immediately', (tester) async {
    await _mount(tester, reduce: true);
    await _step(tester, [_up, _right, _down]);
    await tester.sendKeyEvent(_down);
    await tester.pump();
    expect(_focused(tester, 6), isTrue);
    expect(tester.getBottomLeft(_cover(6)).dy, lessThan(490));
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });
}
