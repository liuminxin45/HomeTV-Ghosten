import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/apps.dart';
import 'package:ghosten_player/pages_tv/living/row_window.dart';
import 'package:ghosten_player/pages_tv/living/tv_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const launch = MethodChannel('living/launch');
  final opened = <Object?>[];
  final installed = <String>[];
  var available = true;

  Future<void> mount(WidgetTester tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: navigator, home: const Text('首页')));
    unawaited(navigator.currentState!.push<void>(MaterialPageRoute(builder: (_) => const TvAppsPage())));
    await tester.pumpAndSettle();
  }

  Future<void> setup(WidgetTester tester, int count) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    opened.clear();
    available = true;
    installed
      ..clear()
      ..addAll(List.generate(count, (i) => 'app$i'));
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(launch, (call) async {
      if (call.method == 'apps') {
        return [
          for (final id in installed) {'id': id, 'name': '电视$id', 'icon': Uint8List(0)},
        ];
      }
      if (call.method != 'open') throw MissingPluginException();
      opened.add(call.arguments);
      return available && installed.contains(call.arguments);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(launch, null));
    await mount(tester);
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  const select = LogicalKeyboardKey.select;
  const right = LogicalKeyboardKey.arrowRight;
  const left = LogicalKeyboardKey.arrowLeft;
  const up = LogicalKeyboardKey.arrowUp;
  const down = LogicalKeyboardKey.arrowDown;
  const back = LogicalKeyboardKey.escape;

  testWidgets('fixed rows scroll in paint, retarget during repeats and stop for reduced motion', (tester) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
    addTearDown(tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue);
    var builds = 0;
    Widget window(int first, {bool reduced = false}) => MediaQuery(
      data: MediaQueryData(disableAnimations: reduced),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topCenter,
          child: RowWindow(
            first: first,
            total: 10000,
            visible: 3,
            stride: 50,
            rowBuilder: (index) {
              builds++;
              return Text('row-$index');
            },
          ),
        ),
      ),
    );
    double top(int index) => tester.getTopLeft(find.text('row-$index')).dy;
    await tester.pumpWidget(window(0));
    expect(builds, 3);
    await tester.pumpWidget(window(1));
    final initial = builds;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(top(1), inExclusiveRange(0, 50));
    expect(builds, initial);
    final before = top(1);
    await tester.pumpWidget(window(2));
    expect(top(1), closeTo(before, .01));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 24));
    expect(top(1), lessThan(before));
    await tester.pumpWidget(window(1));
    await tester.pumpAndSettle();
    expect(top(1), 0);
    expect(find.byType(Text), findsNWidgets(3));
    await tester.pumpWidget(window(2));
    await tester.pumpWidget(window(2, reduced: true));
    expect(top(2), 0);
    await tester.pumpWidget(window(3, reduced: true));
    expect(top(3), 0);
    await tester.pumpWidget(window(9999));
    expect(top(9997), 0);
    expect(top(9999), 100);
    expect(find.byType(Text), findsNWidgets(3));
  });

  testWidgets('app wall keeps focus on the latest key while the rows are moving', (tester) async {
    await setup(tester, 53);
    await press(tester, down);
    await press(tester, down);
    final row = find.text('电视app12');
    final start = tester.getTopLeft(row).dy;
    await tester.sendKeyEvent(down);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.getTopLeft(row).dy, inExclusiveRange(start - 125, start));
    for (final key in [down, down, up, down, down, down, down, down, down]) {
      await tester.sendKeyEvent(key);
      await tester.pump(const Duration(milliseconds: 26));
    }
    await press(tester, select);
    expect(opened, ['app48']);
    expect(find.text('电视app52'), findsOneWidget);
    expect(find.text('电视app35'), findsNothing);
  });

  testWidgets('embedded app wall preserves the header and handles hold without launching', (tester) async {
    await setup(tester, 18);
    await tester.pumpWidget(const SizedBox());
    final panel = FocusNode();
    addTearDown(panel.dispose);
    var returned = 0;
    Widget page({required bool active}) => MaterialApp(
      home: PopScope(canPop: false, child: TvAppsPage(panelFocus: panel, onHeader: () => returned++, active: active)),
    );
    await tester.pumpWidget(page(active: false));
    await tester.pumpAndSettle();
    expect(panel.hasFocus, isFalse);
    expect(find.text('电视app17'), findsOneWidget);
    expect(tester.getTopLeft(find.text('电视应用')).dy, greaterThanOrEqualTo(98));
    await tester.pumpWidget(page(active: true));
    panel.requestFocus();
    await tester.pumpAndSettle();
    await press(tester, right);
    await tester.sendKeyDownEvent(select);
    await tester.pump(const Duration(milliseconds: 650));
    await tester.sendKeyUpEvent(select);
    await tester.pumpAndSettle();
    expect(find.text('置顶'), findsOneWidget);
    expect(find.text('移动'), findsOneWidget);
    expect(opened, isEmpty);
    for (final k in [back, back, up, up]) {
      await press(tester, k);
    }
    expect(returned, 1);
    await press(tester, select);
    expect(opened, ['app1']);
    await press(tester, back);
    expect(returned, 2);
  });

  testWidgets('remote can pin, move within a group and keep both changes across re-entry', (tester) async {
    await setup(tester, 5);
    for (final key in [right, up, select, select, select]) {
      await press(tester, key);
    }
    expect(find.byIcon(TvIcons.push_pin_rounded), findsOneWidget);
    expect(opened, isEmpty);
    for (final key in [right, right, select, right, select, left, select, back, back]) {
      await press(tester, key);
    }
    expect(find.text('首页'), findsOneWidget);
    await mount(tester);
    for (final key in [select, right, select, right, select]) {
      await press(tester, key);
    }
    expect(opened, ['app1', 'app2', 'app0']);
    await press(tester, back);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('menu toggles pin, back cancels a move and the last row stays reachable', (tester) async {
    await setup(tester, 20);
    for (final key in [LogicalKeyboardKey.contextMenu, select, select, select]) {
      await press(tester, key);
    }
    expect(find.byIcon(TvIcons.push_pin_rounded), findsNothing);
    for (final key in [select, right, select, right, back, back, select, right, right, down, down, down, select]) {
      await press(tester, key);
    }
    expect(opened, ['app0', 'app19']);
    expect(find.text('电视app19'), findsOneWidget);
    await press(tester, back);
  });

  testWidgets('uninstall while open, empty retry and returning from another app keep a valid focus', (tester) async {
    await setup(tester, 2);
    await press(tester, right);
    installed.removeLast();
    await press(tester, select);
    expect(find.textContaining('无法打开'), findsOneWidget);
    expect(find.text('电视app1'), findsNothing);
    await press(tester, select);
    expect(opened.last, 'app0');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    installed.clear();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('重新扫描'), findsOneWidget);
    installed.add('new');
    await press(tester, select);
    expect(find.text('电视new'), findsOneWidget);
    available = false;
    await press(tester, select);
    expect(opened.last, 'new');
    expect(find.textContaining('无法打开'), findsOneWidget);
    await press(tester, back);
  });
}
