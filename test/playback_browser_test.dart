import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/playback_browser.dart';

void main() {
  late bool active;
  late Future<PlaybackChoice?> result;
  const dialog = ValueKey('playback-browser');
  Future<void> show(WidgetTester t, PlaybackList list, {bool reduced = false}) async {
    t.view.devicePixelRatio = 2;
    t.view.physicalSize = const Size(1920, 1080);
    addTearDown(t.view.reset);
    active = true;
    await t.pumpWidget(
      MaterialApp(
        builder:
            (context, child) =>
                MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: reduced), child: child!),
        home: const Material(child: Text('player')),
      ),
    );
    result = showPlaybackBrowser(t.element(find.text('player')), list, valid: () => active);
    await t.pumpAndSettle();
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await t.pumpAndSettle();
  }

  final full = PlaybackList(0, List.generate(76, (i) => '第${i + 1}集'));
  testWidgets('No items or expired current index must never open a dialog', (t) async {
    await show(t, const PlaybackList(-1, []));
    expect(await result, isNull);
    expect(find.byKey(dialog), findsNothing);
  });
  testWidgets('Season boundary, episode gaps and extras keep the exact original index', (t) async {
    await show(t, const PlaybackList(0, ['S01E01', 'S01E03', 'S02E01', 'S02E12', '幕后花絮']), reduced: true);
    await press(t, LogicalKeyboardKey.arrowUp);
    await press(t, LogicalKeyboardKey.arrowRight);
    await press(t, LogicalKeyboardKey.arrowDown);
    await press(t, LogicalKeyboardKey.select);
    expect((await result)?.index, 2);
  });
  testWidgets('Channel and page keys skip a full group, the last partial row never wraps', (t) async {
    await show(t, full);
    for (var i = 0; i < 9; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await t.pump(const Duration(milliseconds: 16));
    }
    for (var i = 0; i < 8; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump(const Duration(milliseconds: 18));
    }
    await t.pumpAndSettle();
    await press(t, LogicalKeyboardKey.select);
    expect((await result)?.index, 75);
  });
  testWidgets('A held direction may repeat while selection never starts playback until confirmed', (t) async {
    await show(t, full);
    const key = LogicalKeyboardKey.arrowRight;
    await t.sendKeyDownEvent(key);
    for (var i = 0; i < 20; i++) {
      await t.sendKeyRepeatEvent(key);
      await t.pump(const Duration(milliseconds: 32));
    }
    await t.sendKeyUpEvent(key);
    await t.pumpAndSettle();
    expect(find.byKey(dialog), findsOneWidget);
    await press(t, LogicalKeyboardKey.select);
    expect((await result)?.index, 21);
  });
  testWidgets('Owner revocation while holding a key discards the highlighted item', (t) async {
    await show(t, full);
    await t.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    active = false;
    await t.pump(const Duration(milliseconds: 600));
    await t.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(await result, isNull);
    expect(find.byKey(dialog), findsNothing);
    expect(find.text('player'), findsOneWidget);
  });
  testWidgets('Leaving the foreground dismisses the browser without changing the stream', (t) async {
    await show(t, full);
    await press(t, LogicalKeyboardKey.arrowRight);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pumpAndSettle();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(await result, isNull);
    expect(find.byKey(dialog), findsNothing);
  });
  testWidgets('Extremely long names and repeated labels cannot change the highlighted source index', (t) async {
    await show(t, PlaybackList(1, ['番外' * 90, '同名', '同名', '']));
    await press(t, LogicalKeyboardKey.arrowRight);
    await press(t, LogicalKeyboardKey.select);
    expect((await result)?.index, 2);
  });
}
