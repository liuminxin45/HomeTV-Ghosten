import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/naming_index.dart';
import 'package:ghosten_player/pages_tv/living/search.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Fixtures extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      key.startsWith('assets/living/') ? ByteData.sublistView(File(key).readAsBytesSync()) : rootBundle.load(key);
}

void main() {
  const ok = LogicalKeyboardKey.select;
  const right = LogicalKeyboardKey.arrowRight;
  const down = LogicalKeyboardKey.arrowDown;

  Future<void> open(WidgetTester tester, {bool kids = false}) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final library = LivingLibrary(await SharedPreferences.getInstance());
    if (kids) await library.switchMember('儿童');
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      DefaultAssetBundle(bundle: _Fixtures(), child: MaterialApp(navigatorKey: nav, home: const Text('顶栏'))),
    );
    unawaited(
      nav.currentState!.push<void>(
        MaterialPageRoute<void>(
          builder:
              (ctx) => SearchPage(
                library: library,
                onOpen:
                    (work) => unawaited(
                      Navigator.push<void>(
                        ctx,
                        MaterialPageRoute<void>(builder: (_) => Material(child: Text('详情：${work.title}'))),
                      ),
                    ),
              ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  testWidgets('Embedded search defers focus, promotes recent titles, handles hold and returns to the sidebar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final library = LivingLibrary(await SharedPreferences.getInstance());
    final recent = library.music.last;
    await library.record(recent, const Duration(seconds: 2), const Duration(seconds: 10));
    final focus = FocusNode();
    addTearDown(focus.dispose);
    int exits = 0;
    Work? opened;
    Work? held;
    Future<void> mount({required bool active}) async {
      await tester.pumpWidget(
        DefaultAssetBundle(
          bundle: _Fixtures(),
          child: MaterialApp(
            home: PopScope(
              canPop: false,
              child: SearchPage(
                library: library,
                panelFocus: focus,
                active: active,
                onHeader: () => exits++,
                onOpen: (work) => opened = work,
                onHold: (work) => held = work,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await mount(active: false);
    expect(focus.hasFocus, isFalse);
    expect(find.text('最近播放与精选'), findsOneWidget);
    expect(tester.getTopLeft(find.text('搜索')).dy, inInclusiveRange(54, 72));
    await tester.binding.handlePopRoute();
    expect(exits, 0);
    await mount(active: true);
    focus.requestFocus();
    await tester.pump();
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(exits, 1);
    await press(tester, right);
    await press(tester, right);
    await press(tester, right);
    await tester.sendKeyDownEvent(ok);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.sendKeyUpEvent(ok);
    expect(held, recent);
    expect(opened, isNull);
    await press(tester, ok);
    expect(opened, recent);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(exits, 1);
    await tester.binding.handlePopRoute();
    expect(exits, 2);
  });

  testWidgets('select presses cancel during focus travel and enter a letter only on release', (tester) async {
    await open(tester);
    await press(tester, down);
    await tester.sendKeyDownEvent(ok);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(right);
    await tester.sendKeyUpEvent(ok);
    await tester.pumpAndSettle();
    expect(find.text('结果'), findsOneWidget);
    await tester.sendKeyDownEvent(ok);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('结果'), findsOneWidget);
    await tester.sendKeyUpEvent(ok);
    await tester.pumpAndSettle();
    expect(find.text('B'), findsNWidgets(2));
    expect(find.text('结果'), findsNothing);
  });

  testWidgets('The final result can be reached from a short last row', (tester) async {
    await open(tester);
    await tester.tap(find.text('结果'));
    await tester.pumpAndSettle();
    await press(tester, right);
    await press(tester, right);
    for (int i = 0; i < 4; i++) {
      await press(tester, down);
    }
    await press(tester, ok);
    expect(find.text('详情：雨后'), findsOneWidget);
  });

  testWidgets('search results glide one row and clear stale tiles on a new query', (tester) async {
    await open(tester);
    await tester.tap(find.text('结果'));
    await tester.pumpAndSettle();
    await press(tester, down);
    await press(tester, down);
    final row = find.byKey(const ValueKey('search-hit-tearsofsteel'));
    final start = tester.getTopLeft(row).dy;
    await tester.sendKeyEvent(down);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.getTopLeft(row).dy, inExclusiveRange(start - 125, start));
    await press(tester, LogicalKeyboardKey.keyX);
    await press(tester, LogicalKeyboardKey.keyT);
    await press(tester, LogicalKeyboardKey.keyE);
    expect(find.text('辛特尔'), findsOneWidget);
    expect(find.text('雨后'), findsNothing);
  });

  testWidgets('Child search hides music, adult suggestions and non-child titles', (tester) async {
    await open(tester, kids: true);
    expect(find.text('大雄兔'), findsOneWidget);
    expect(find.text('晨雾'), findsNothing);
    expect(find.textContaining('辛特尔'), findsNothing);
    await press(tester, LogicalKeyboardKey.keyX);
    await press(tester, LogicalKeyboardKey.keyT);
    await press(tester, LogicalKeyboardKey.keyE);
    expect(find.textContaining('没有匹配'), findsOneWidget);
  });

  testWidgets('Remote keyboard, music results, details, focus and nested back', (tester) async {
    await open(tester);
    expect(find.text('晨雾'), findsOneWidget);
    await press(tester, down);
    await press(tester, right);
    await press(tester, right);
    await press(tester, ok);
    expect(find.text('电荷'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.keyW);
    expect(find.text('晨雾'), findsOneWidget);
    expect(find.text('电荷'), findsNothing);
    for (int i = 0; i < 4; i++) {
      await press(tester, right);
    }
    await press(tester, ok);
    expect(find.text('详情：晨雾'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await press(tester, ok);
    expect(find.text('详情：晨雾'), findsOneWidget);
    for (int i = 0; i < 3; i++) {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
    expect(find.text('顶栏'), findsOneWidget);
  });

  testWidgets('Unpaired voice preserves the previous query and keyboard search stays usable', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(NamingIndex.storage, (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(NamingIndex.storage, null));
    await open(tester);
    await press(tester, ok);
    await tester.enterText(find.byType(EditableText), 'XTE');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('辛特尔'), findsOneWidget);
    expect(find.text('晨雾'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await press(tester, right);
    await press(tester, ok);
    expect(find.textContaining('请先配对家庭电脑'), findsOneWidget);
    expect(find.text('辛特尔'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.arrowLeft);
    await press(tester, ok);
    await tester.enterText(find.byType(EditableText), '雨后');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await press(tester, ok);
    expect(find.text('详情：雨后'), findsOneWidget);
  });
}
