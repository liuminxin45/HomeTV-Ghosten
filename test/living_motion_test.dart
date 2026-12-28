import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/motion.dart';
import 'package:ghosten_player/pages_tv/living/row_window.dart';

void main() {
  testWidgets('TV routes keep intermediate frames on push and pop when Android transitions are off', (tester) async {
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    double progress = 0;
    TvPageRoute<void> route(Duration duration) => TvPageRoute<void>(
      transitionDuration: duration,
      reverseTransitionDuration: duration,
      pageBuilder: (_, _, _) => const SizedBox(),
      transitionsBuilder: (_, animation, _, child) {
        progress = animation.value;
        return child;
      },
    );
    navigator.push(route(const Duration(milliseconds: 200)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(progress, closeTo(.5, .01));
    await tester.pumpAndSettle();
    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(progress, closeTo(.5, .01));
    await tester.pumpAndSettle();
    navigator.push(route(Duration.zero));
    await tester.pump();
    expect(progress, 1);
    await tester.pumpAndSettle();
  });

  testWidgets('TV motion preserves intermediate frames with Android transitions off, app switch still wins', (
    tester,
  ) async {
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    double pos = 0;
    Future<void> move(double end, {bool reduce = false}) async {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(disableAnimations: reduce),
          child: TvTween(
            value: end,
            curve: Curves.linear,
            duration: const Duration(milliseconds: 200),
            builder: (_, value, _) {
              pos = value;
              return const SizedBox();
            },
          ),
        ),
      );
      await tester.pump();
    }

    await move(0);
    await move(1);
    await tester.pump(const Duration(milliseconds: 100));
    expect(pos, closeTo(.5, .01));
    await move(0);
    await tester.pump(const Duration(milliseconds: 50));
    expect(pos, closeTo(.375, .01));
    await move(1, reduce: true);
    expect(pos, 1);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('horizontal rail moves through intermediate positions and reverses without waiting', (tester) async {
    Future<void> show(int first) async {
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(),
          child: Center(
            child: SizedBox(
              height: 80,
              child: RowWindow(
                axis: Axis.horizontal,
                first: first,
                total: 10,
                visible: 5,
                stride: 100,
                spacing: 10,
                bleed: 8,
                rowBuilder: (i) => SizedBox(key: ValueKey('rail-$i')),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    double x() => tester.getTopLeft(find.byKey(const ValueKey('rail-3'))).dx;
    await show(0);
    final initial = x();
    await show(1);
    await tester.pump(const Duration(milliseconds: 45));
    expect(x(), inExclusiveRange(initial - 100, initial));
    await show(0);
    await tester.pumpAndSettle();
    expect(x(), initial);
    expect(find.byKey(const ValueKey('rail-5')), findsNothing);
  });
}
