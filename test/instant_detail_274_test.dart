import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Shelf extends LivingLibrary {
  _Shelf(super.prefs, this.title);
  Work title;
  Future<void>? pending;
  @override
  Future<void>? pendingSearch(Work item) => pending;

  @override
  Work resolve(Work item) => title;

  void publish(Work next) {
    title = next;
    notifyListeners();
  }
}

Work _episodes(String id, List<int> order) => Work.result(
  VodTitle(
    '甄嬛传',
    [for (final i in order) VodEpisode('第$i集', 'https://example.org/$i.mp4')],
    id: '$id:1',
    year: '2011',
    category: '剧集',
  ),
);

void main() {
  testWidgets('Removing the held episode cannot silently play the new first episode', (t) async {
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final item = _episodes('one', [1, 3]);
    final library = _Shelf(await SharedPreferences.getInstance(), item);
    addTearDown(library.dispose);
    final played = <int>[];
    await t.pumpWidget(
      MaterialApp(
        home: CinemaDetail(
          library: library,
          item: item,
          onFavorite: () async {},
          onPlay: (index, _) async => played.add(index),
        ),
      ),
    );
    await t.pumpAndSettle();
    for (final key in [LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowRight]) {
      await t.sendKeyEvent(key);
      await t.pumpAndSettle();
    }
    await t.sendKeyDownEvent(LogicalKeyboardKey.select);
    library.publish(_episodes('two', [1, 2]));
    await t.pump();
    await t.sendKeyUpEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    expect(played, isEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    expect(played, [0]);
  });

  testWidgets('Back cancels a pending episode. Retry is immediate and the first late reply is inert', (t) async {
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final item = _episodes('one', [1, 2]);
    final library = _Shelf(await SharedPreferences.getInstance(), item);
    addTearDown(library.dispose);
    final request = Completer<void>();
    library.pending = request.future;
    final played = <int>[];
    await t.pumpWidget(
      MaterialApp(
        home: CinemaDetail(
          library: library,
          item: item,
          onFavorite: () async {},
          onPlay: (index, _) async => played.add(index),
        ),
      ),
    );
    await t.pumpAndSettle();
    Future<void> press(LogicalKeyboardKey key) async {
      await t.sendKeyEvent(key);
      await t.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.select);
    expect(played, isEmpty);
    await press(LogicalKeyboardKey.escape);
    library.pending = null;
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.select);
    expect(played, hasLength(1));
    request.complete();
    await t.pumpAndSettle();
    expect(played, hasLength(1));
  });

  testWidgets('A late primary station inserts E02 while OK is down on E03; keep focus and send the new index', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1920, 1080);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final first = _episodes('a', [1, 3]);
    final library = _Shelf(await SharedPreferences.getInstance(), first);
    addTearDown(library.dispose);
    final played = <(String, int, String)>[];
    late Work snapshot;
    await tester.pumpWidget(
      MaterialApp(
        home: CinemaDetail(
          library: library,
          item: first,
          onSnapshot: (item) => snapshot = item,
          onFavorite: () async {},
          onPlay: (index, route) async {
            final title = snapshot.online!;
            played.add((title.id, index, title.episodes[index].name));
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final key in [LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowRight]) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    library.publish(_episodes('b', [1, 2, 3]));
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(played, [('b:1', 2, '第3集')]);
    expect(find.text('第 2 集'), findsOneWidget);
  });
}
