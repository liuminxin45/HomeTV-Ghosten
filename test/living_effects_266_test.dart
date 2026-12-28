import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/motion.dart';

void main() {
  testWidgets('Transient diagnostics only change selected effects and expire without another key', (tester) async {
    addTearDown(() => TvMotion.setEffects(-1));
    expect(TvMotion.beginImage(), 0);
    TvMotion.setEffects(8);
    expect([TvMotion.depth, TvMotion.highlights, TvMotion.glass, TvMotion.dissolve], [false, false, false, true]);
    TvMotion.setEffects(16);
    expect(TvMotion.depth, isFalse);
    TvMotion.setEffects(31);
    expect([TvMotion.holdFeature, TvMotion.holdScene, TvMotion.dissolve], [true, false, true]);
    TvMotion.setEffects(47);
    expect([TvMotion.holdFeature, TvMotion.holdScene, TvMotion.dissolve], [false, true, true]);
    TvMotion.setEffects(6);
    expect([TvMotion.holdFeature, TvMotion.holdScene], [false, false]);
    expect([TvMotion.depth, TvMotion.highlights, TvMotion.glass, TvMotion.dissolve], [false, true, true, false]);
    await tester.pump(const Duration(minutes: 9));
    expect([TvMotion.depth, TvMotion.highlights, TvMotion.glass, TvMotion.dissolve], everyElement(isTrue));
    expect(TvMotion.beginImage(), 0);
  });

  testWidgets('Frost stays inside the transient surface and honors reduced motion', (tester) async {
    Widget menu(bool reduced) => MediaQuery(
      data: MediaQueryData(disableAnimations: reduced),
      child: const TvGlass(frost: true, radius: 18, tint: Color(0x99000000), child: SizedBox(width: 169)),
    );
    await tester.pumpWidget(menu(false));
    expect(find.byType(BackdropFilter), findsOneWidget);
    await tester.pumpWidget(menu(true));
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.byType(DecoratedBox), findsOneWidget);
  });
}
