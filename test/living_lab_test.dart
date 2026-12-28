import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_lab.dart' show labLibrary;
import 'package:ghosten_player/main_living.dart';
import 'package:ghosten_player/pages_tv/living/cinema.dart';
import 'package:ghosten_player/pages_tv/living/lab_input.dart';
import 'package:ghosten_player/pages_tv/living/sidebar.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Lab uses clean state and sends navigation only to the rendered widget tree', (t) async {
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({'living.profile': '儿童', 'private': true});
    final original = await SharedPreferences.getInstance();
    final library = await labLibrary();
    expect(library.kids, isFalse);
    expect(library.networkSearch, isFalse);
    expect((await SharedPreferences.getInstance()).containsKey('private'), isFalse);
    await t.pumpWidget(LivingApp(library: library));
    await t.pumpAndSettle();
    LivingSidebar nav() => t.widget<LivingSidebar>(find.byType(LivingSidebar));
    Future<void> step(int code) async {
      expect(LabInput.press(code), isTrue);
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(HardwareKeyboard.instance.physicalKeysPressed, isEmpty);
      expect(t.takeException(), isNull);
    }

    expect(nav().focused, isFalse);
    expect(CinemaWall.canInspectDetails(), isFalse);
    for (final code in [0, 3, 24, 25, 26, 82, 85, 164, 219]) {
      expect(LabInput.press(code), isFalse);
    }
    await step(21);
    expect(nav().focused, isTrue);
    await step(22);
    expect(nav().focused, isFalse);
    for (final code in [21, 20, 22]) {
      await step(code);
    }
    expect(CinemaWall.canInspectDetails(), isTrue);
    await step(19);
    expect(CinemaWall.canInspectDetails(), isFalse);
    for (final code in [22, 22, 20]) {
      await step(code);
    }
    expect(CinemaWall.canInspectDetails(), isTrue);
    await step(23);
    expect(find.byType(CinemaDetail), findsOneWidget);
    expect(CinemaWall.canInspectDetails(), isFalse);
    await step(4);
    await t.pumpAndSettle();
    expect(find.byType(CinemaDetail), findsNothing);
    expect(CinemaWall.canInspectDetails(), isTrue);
    await t.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
    expect(LabInput.press(21), isFalse);
    await t.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    expect(original.getBool('private'), isTrue);
    await t.pumpWidget(const SizedBox.shrink());
    library.dispose();
  });
}
