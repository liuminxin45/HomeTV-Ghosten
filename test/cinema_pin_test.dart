import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/household.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const vault = MethodChannel('living/vault');
  const ok = LogicalKeyboardKey.select;
  const menu = LogicalKeyboardKey.contextMenu;
  const right = LogicalKeyboardKey.arrowRight;
  const left = LogicalKeyboardKey.arrowLeft;
  const back = LogicalKeyboardKey.escape;
  const one = LogicalKeyboardKey.digit1;
  const two = LogicalKeyboardKey.digit2;
  const three = LogicalKeyboardKey.digit3;
  final memory = <String, String>{};
  late GlobalKey<NavigatorState> nav;
  late LivingLibrary library;
  late SharedPreferences prefs;

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key, [int count = 1]) async {
    for (var i = 0; i < count; i++) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }
  }

  Future<void> open(WidgetTester tester) async {
    unawaited(nav.currentState!.push<bool>(MaterialPageRoute<bool>(builder: (_) => HouseholdPage(library: library))));
    await tester.pumpAndSettle();
  }

  Future<void> setup(WidgetTester tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    library = LivingLibrary(prefs);
    await library.switchMember('小雨');
    nav = GlobalKey<NavigatorState>();
    final messenger = tester.binding.defaultBinaryMessenger;
    memory.clear();
    messenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return memory[call.arguments];
      if (call.method == 'write') {
        final args = call.arguments as Map<Object?, Object?>;
        memory[args['key']! as String] = args['value']! as String;
      } else if (call.method == 'delete') {
        memory.remove(call.arguments);
      } else {
        fail('Unexpected vault operation');
      }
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
  }

  testWidgets('remote setup confirms twice, stays in vault and protects re-entry including cold starts', (
    tester,
  ) async {
    await setup(tester);
    await open(tester);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, right, 2);
    await press(tester, ok);
    expect(find.text('设置 4 位成员 PIN'), findsOneWidget);
    await press(tester, one, 4);
    expect(find.text('再次输入成员 PIN'), findsOneWidget);
    await press(tester, two, 4);
    expect(find.textContaining('两次输入不一致'), findsOneWidget);
    expect(memory, isEmpty);
    await press(tester, one, 8);
    expect(library.protected('小雨'), isTrue);
    expect(library.member, '小雨');
    expect(memory.values.single, '1111');
    expect(prefs.getKeys().map(prefs.get), isNot(contains('1111')));
    expect(LivingLibrary(prefs).member, '家庭');
    await tester.tap(find.text('家庭'));
    await tester.pumpAndSettle();
    await open(tester);
    expect(find.text('管理成员 PIN'), findsNothing);
    await press(tester, right);
    await press(tester, ok);
    await press(tester, two, 4);
    expect(find.textContaining('PIN 不正确'), findsOneWidget);
    expect(library.member, '家庭');
    await press(tester, back);
    await press(tester, ok);
    await press(tester, one, 4);
    expect(library.member, '小雨');
    expect(LivingLibrary(prefs).member, '家庭');
  });

  testWidgets('editing and disabling the current PIN require prior verification', (tester) async {
    await setup(tester);
    await library.setPin('小雨', '1111');
    await open(tester);
    await press(tester, menu);
    await press(tester, ok);
    await press(tester, one, 4);
    await press(tester, two, 8);
    expect(await library.readPin('小雨'), '2222');
    await press(tester, menu);
    await press(tester, right);
    await press(tester, ok);
    await press(tester, one, 4);
    expect(library.protected('小雨'), isTrue);
    expect(await library.readPin('小雨'), '2222');
    await press(tester, two, 4);
    expect(library.protected('小雨'), isFalse);
    expect(memory, isEmpty);
    expect(find.text('设置成员 PIN'), findsOneWidget);
  });

  testWidgets('leaving kids requires both PINs and inaccessible member vault fails closed', (tester) async {
    await setup(tester);
    await library.setPin('小雨', '1111');
    memory['living.household.pin.v1'] = '3333';
    await library.switchMember('儿童');
    await open(tester);
    expect(find.text('设置成员 PIN'), findsNothing);
    await press(tester, left);
    await press(tester, ok);
    expect(find.text('退出儿童模式'), findsOneWidget);
    await press(tester, three, 4);
    expect(find.text('验证成员 PIN'), findsOneWidget);
    await press(tester, three, 4);
    expect(library.kids, isTrue);
    await press(tester, back);
    memory.removeWhere((_, v) => v == '1111');
    await press(tester, ok);
    await press(tester, three, 4);
    expect(find.textContaining('安全存储'), findsOneWidget);
    expect(library.kids, isTrue);
    expect(library.protected('小雨'), isTrue);
  });
}
