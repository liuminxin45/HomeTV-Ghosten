import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/household.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const ok = LogicalKeyboardKey.select;
  const down = LogicalKeyboardKey.arrowDown;
  const left = LogicalKeyboardKey.arrowLeft;
  const right = LogicalKeyboardKey.arrowRight;
  const vault = MethodChannel('living/vault');
  late LivingLibrary library;
  late GlobalKey<NavigatorState> nav;
  String? pin;
  bool? changed;

  Future<void> open(WidgetTester tester) async {
    changed = null;
    unawaited(
      nav.currentState!
          .push<bool>(MaterialPageRoute<bool>(builder: (_) => HouseholdPage(library: library)))
          .then<void>((value) => changed = value),
    );
    await tester.pumpAndSettle();
  }

  Future<void> setup(WidgetTester tester, {bool vaultAvailable = true}) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    library = LivingLibrary(await SharedPreferences.getInstance());
    nav = GlobalKey<NavigatorState>();
    pin = null;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(vault, (call) async {
      if (!vaultAvailable) throw PlatformException(code: 'unavailable');
      if (call.method == 'read') {
        expect(call.arguments, 'living.household.pin.v1');
        return pin;
      }
      expect(call.method, 'write');
      final args = call.arguments as Map<Object?, Object?>;
      expect(args['key'], 'living.household.pin.v1');
      pin = args['value']! as String;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(vault, null));
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        shortcuts: {...WidgetsApp.defaultShortcuts, const SingleActivator(ok): const ActivateIntent()},
        home: const Text('我的'),
      ),
    );
    await open(tester);
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key, {int times = 1}) async {
    for (int i = 0; i < times; i++) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }
  }

  testWidgets('PIN creation, mismatch and wrong PIN cannot bypass either direction', (tester) async {
    await setup(tester);
    await press(tester, right);
    await press(tester, ok);
    expect(find.text('设置 4 位家长 PIN'), findsOneWidget);
    await press(tester, ok, times: 4);
    expect(find.text('再次输入家长 PIN'), findsOneWidget);
    expect(pin, isNull);
    await press(tester, right);
    await press(tester, ok, times: 4);
    expect(find.textContaining('两次输入不一致'), findsOneWidget);
    expect(library.kids, isFalse);
    await press(tester, ok, times: 8);
    expect(library.kids, isTrue);
    expect(pin, '2222');
    expect(changed, isTrue);
    expect((await SharedPreferences.getInstance()).getKeys(), {'living.profile'});
    await open(tester);
    expect(find.text('添加成员'), findsNothing);
    await press(tester, left);
    await press(tester, ok);
    expect(find.text('退出儿童模式'), findsOneWidget);
    await press(tester, ok, times: 4);
    expect(find.textContaining('PIN 不正确'), findsOneWidget);
    expect(library.kids, isTrue);
    await press(tester, LogicalKeyboardKey.digit2, times: 4);
    expect(library.kids, isFalse);
    expect(changed, isTrue);
    await open(tester);
    await press(tester, right);
    await press(tester, ok);
    expect(find.text('进入儿童模式'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(library.kids, isFalse);
    expect(find.text('家庭成员'), findsOneWidget);
  });

  testWidgets('Eight members fit, including long names, and the last row remains reachable', (tester) async {
    await setup(tester);
    await press(tester, LogicalKeyboardKey.escape);
    for (int i = 0; i < 6; i++) {
      await library.switchMember('一二三四五六七八九十家$i');
    }
    await library.switchMember('家庭');
    await open(tester);
    expect(find.text('添加成员'), findsNothing);
    expect(find.text('儿童模式'), findsOneWidget);
    expect(tester.getBottomLeft(find.text('儿童模式')).dy, lessThan(440));
    await press(tester, down);
    await press(tester, right, times: 2);
    await press(tester, ok);
    expect(library.member, '一二三四五六七八九十家5');
    expect(changed, isTrue);
  });

  testWidgets('A failed vault read does not change members', (tester) async {
    await setup(tester, vaultAvailable: false);
    await press(tester, right);
    await press(tester, ok);
    expect(find.textContaining('安全存储'), findsOneWidget);
    expect(library.kids, isFalse);
    expect(changed, isNull);
  });

  testWidgets('Adding a profile and clearing its history never erases another profile or favorites', (tester) async {
    await setup(tester);
    final movie = library.films.first;
    const position = Duration(seconds: 6);
    const length = Duration(seconds: 30);
    await library.record(movie, position, length);
    await press(tester, down);
    await press(tester, ok);
    await tester.enterText(find.byType(EditableText), '儿童');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.textContaining('已有人使用'), findsOneWidget);
    await tester.enterText(find.byType(EditableText), '小雨');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(library.member, '小雨');
    expect(changed, isTrue);
    expect(library.recent, isEmpty);
    await library.toggle(movie);
    await library.record(movie, position, length);
    await open(tester);
    await press(tester, down);
    await press(tester, right);
    await press(tester, ok);
    await press(tester, ok);
    expect(library.recent, [movie]);
    await press(tester, ok);
    await press(tester, right);
    await press(tester, ok);
    expect(library.recent, isEmpty);
    expect(library.position(movie), Duration.zero);
    expect(library.saved(movie), isTrue);
    await tester.tap(find.text('家庭'));
    await tester.pumpAndSettle();
    expect(changed, isTrue);
    expect(library.member, '家庭');
    expect(library.recent, [movie]);
    expect(library.position(movie), position);
  });
}
