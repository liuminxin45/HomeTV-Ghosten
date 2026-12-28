import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/motion.dart';
import 'package:ghosten_player/pages_tv/living/row_window.dart';

void main() {
  testWidgets('interruption carries position and velocity; reversal brakes and lands without overshoot', (
    tester,
  ) async {
    final controller = AnimationController.unbounded(vsync: tester);
    addTearDown(controller.dispose);
    final positions = <double>[];
    controller.addListener(() => positions.add(controller.value));
    void aim(double from, double target) {
      final x = controller.value;
      final v = controller.velocity;
      TvMotion.glide(controller, target, previous: from, duration: const Duration(milliseconds: 180));
      expect(controller.value, closeTo(x, .0001));
      if (v != 0) expect(controller.velocity, closeTo(v, .001));
    }

    aim(0, 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 42));
    expect(controller.velocity, greaterThan(0));
    aim(1, 2);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 37));
    final point = controller.value;
    aim(2, 0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 19));
    expect(controller.velocity, lessThan(0));
    expect(controller.value, lessThanOrEqualTo(point * 1.061));
    await tester.pump(const Duration(milliseconds: 170));
    expect(positions.every((v) => v >= 0 && v <= 2), isTrue);
    expect(controller.value, 0);
    expect(controller.isAnimating, isFalse);
  });

  testWidgets('batched rail steps animate in paint, changes out of range snap and never map absent rows', (
    tester,
  ) async {
    final rows = <int>[];
    Future<void> show(int first, int total, {bool motion = true}) async {
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(),
          child: Align(
            alignment: Alignment.topLeft,
            child: RowWindow(
              first: first,
              visible: 3,
              total: total,
              stride: 50,
              motion: motion,
              rowBuilder: (i) {
                expect(i, inInclusiveRange(0, total - 1));
                rows.add(i);
                return SizedBox(key: ValueKey('row-$i'));
              },
            ),
          ),
        ),
      );
    }

    double y(int i) => tester.getTopLeft(find.byKey(ValueKey('row-$i'))).dy;
    await show(0, 600);
    await show(3, 600);
    await tester.pump();
    final count = rows.length;
    await tester.pump(const Duration(milliseconds: 40));
    expect(y(3), inExclusiveRange(0, 150));
    expect(rows.length, count);
    await show(4, 600);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 25));
    await show(4, 3);
    expect(y(0), 0);
    await show(458, 600);
    expect(y(458), 0);
    expect(tester.hasRunningAnimations, isFalse);
    await show(456, 600, motion: false);
    expect(y(456), 0);
    await show(0, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('card leans along key travel only in motion, settles flat and recoils from a press', (tester) async {
    Future<void> show(bool focused, {bool pressed = false, bool reduce = false}) async {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(disableAnimations: reduce),
          child: Center(
            child: TvLift(focused: focused, pressed: pressed, child: const SizedBox(width: 180, height: 100)),
          ),
        ),
      );
      await tester.pump();
    }

    Matrix4 matrix() =>
        tester.widget<Transform>(find.descendant(of: find.byType(TvLift), matching: find.byType(Transform))).transform;
    void move(LogicalKeyboardKey logical, PhysicalKeyboardKey physical) {
      TvMotion.input(KeyDownEvent(physicalKey: physical, logicalKey: logical, timeStamp: Duration.zero));
      TvMotion.input(KeyUpEvent(physicalKey: physical, logicalKey: logical, timeStamp: Duration.zero));
    }

    addTearDown(() => move(LogicalKeyboardKey.enter, PhysicalKeyboardKey.enter));
    await show(false);
    move(LogicalKeyboardKey.arrowRight, PhysicalKeyboardKey.arrowRight);
    await show(true);
    await tester.pump(const Duration(milliseconds: 30));
    final right = matrix().entry(0, 3);
    expect(right.abs(), greaterThan(0));
    expect(matrix().entry(3, 0), 0, reason: 'no projective pass on clipped TV artwork');
    expect(matrix().entry(0, 0), lessThan(matrix().entry(1, 1)));
    expect(matrix().entry(1, 3), 0);
    await tester.pumpAndSettle();
    expect(matrix().entry(0, 0), closeTo(1.066, .0001));
    expect(matrix().entry(0, 3), 0);
    await show(true, pressed: true);
    await tester.pumpAndSettle();
    expect(matrix().entry(0, 0), lessThan(1));
    await show(true);
    await tester.pump(const Duration(milliseconds: 95));
    expect(matrix().entry(0, 0), greaterThan(1.066));
    await tester.pumpAndSettle();
    expect(matrix().entry(0, 0), closeTo(1.066, .0001));
    await show(false);
    await tester.pumpAndSettle();
    move(LogicalKeyboardKey.arrowLeft, PhysicalKeyboardKey.arrowLeft);
    await show(true);
    await tester.pump(const Duration(milliseconds: 30));
    expect(matrix().entry(0, 3), closeTo(-right, .00000001));
    await show(true, reduce: true);
    expect(matrix().isIdentity(), isTrue);
    await show(true, pressed: true, reduce: true);
    expect(matrix().isIdentity(), isTrue);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('glass preserves content size and uses no backdrop filter or idle ticker', (tester) async {
    await tester.pumpWidget(const Center(child: TvGlass(bright: true, child: SizedBox(width: 217, height: 48))));
    expect(tester.getSize(find.byType(TvGlass)), const Size(217, 48));
    expect(find.byType(BackdropFilter), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('repeated key changes do not overshoot normalized values, motion off cancels immediately', (
    tester,
  ) async {
    double current = 0;
    Future<void> move(double target, {bool motion = true}) async {
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(),
          child: TvTween(
            value: target,
            duration: motion ? TvLift.enter : Duration.zero,
            builder: (_, value, _) {
              current = value;
              expect(value, inInclusiveRange(0, 1));
              return Opacity(opacity: value, child: const SizedBox());
            },
          ),
        ),
      );
      await tester.pump();
    }

    await move(0);
    for (int i = 0; i < 12; i++) {
      await move(i.isEven ? 1 : 0);
      await tester.pump(Duration(milliseconds: i * 6 + 4));
    }
    await move(1, motion: false);
    expect(current, 1);
    expect(tester.hasRunningAnimations, isFalse);
  });
}
