import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/hub.dart';
import 'package:ghosten_player/pages_tv/living/motion.dart';

void main() {
  testWidgets('Settings keeps a single target, secondary details, and child-safe controls', (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final selected = <int>[];
    Future<void> show(int index, {bool kids = false, bool active = true}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: LivingSettings(
              index: index,
              motion: false,
              active: active,
              kids: kids,
              network: false,
              onOpen: selected.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    final focus = find.byWidgetPredicate((w) => w is TvLift && w.focused);
    await show(0, active: false);
    expect(focus, findsNothing);
    expect(find.text('设置'), findsOneWidget);
    expect(find.byType(TvGlass), findsOneWidget);
    expect(find.text('界面动效'), findsNothing);
    for (int i = 0; i < settingItems.length; i++) {
      await show(i);
      expect(focus, findsOneWidget);
      expect(find.byIcon(settingItems[i].$1), findsOneWidget);
      expect(find.descendant(of: focus, matching: find.text(settingItems[i].$2)), findsOneWidget);
      expect(tester.widget<TvLift>(focus).motion, isFalse);
      await tester.tap(find.text(settingItems[i].$2));
      expect(selected.last, i);
    }
    await show(5);
    expect(find.textContaining('公开片单'), findsOneWidget);
    expect(find.descendant(of: focus, matching: find.text('已关闭')), findsOneWidget);
    await show(1, kids: true);
    expect(find.text('管理片库'), findsNothing);
    expect(find.text('联网搜索'), findsNothing);
    expect(find.text('个性化推荐'), findsNothing);
    expect(find.textContaining('退出儿童模式'), findsOneWidget);
  });
}
