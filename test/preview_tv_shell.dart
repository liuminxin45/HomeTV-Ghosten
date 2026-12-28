// flutter test --no-pub --flavor living test/preview_tv_shell.dart
// Standalone review fixture. The shipping app does not import it.
import 'dart:io';

import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_living.dart';
import 'package:ghosten_player/pages_tv/living/art.dart' show type;
import 'package:ghosten_player/pages_tv/living/motion.dart';

const _films = [
  ('sintel.png', '辛特尔'),
  ('charge.png', '电荷'),
  ('wingit.jpg', '飞向太空'),
  ('coffeerun.png', '咖啡快跑'),
  ('spring.png', '春'),
  ('tearsofsteel.png', '钢铁之泪'),
  ('bunny.jpg', '大雄兔'),
  ('cosmoslaundromat.jpg', '宇宙洗衣店'),
];
const _nav = ['首页', '影视库', '直播', '音乐', '我的'];
const _base = Color(0xff090a0d);
const _quiet = Color(0xffc7c9ce);
const _edge = 48.0;
const _w = 204.0;
const _h = 114.75;

class _Sample extends StatelessWidget {
  const _Sample(this.tab, this.focus);
  final int tab, focus; // -2 navigation, -1 hero, 0..7 shelf
  Widget header() => DecoratedBox(
    decoration: BoxDecoration(
      color: const Color(0x9033353b),
      borderRadius: BorderRadius.circular(30),
      border: Border.all(color: const Color(0x25ffffff), width: .6),
      boxShadow: const [BoxShadow(color: Color(0x25000000), blurRadius: 15, offset: Offset(0, 5))],
    ),
    child: Padding(
      padding: const EdgeInsets.all(3.5),
      child: SizedBox(
        width: 388,
        height: 34,
        child: Stack(
          children: [
            TvTween(
              value: tab.toDouble(),
              duration: const Duration(milliseconds: 183),
              builder: (_, f, child) => Transform.translate(offset: Offset(68 * f, 0), child: child),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 145),
                width: 68,
                height: 34,
                decoration: BoxDecoration(
                  color: focus == -2 ? Colors.white : const Color(0x2bffffff),
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
            ),
            Row(
              children: [
                for (final (i, label) in _nav.indexed)
                  SizedBox(
                    width: 68,
                    child: Center(
                      child: AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 105),
                        style: type(
                          14.3,
                          bold: tab == i,
                          color:
                              i == tab
                                  ? focus == -2
                                      ? _base
                                      : Colors.white
                                  : const Color(0xffdedfe0),
                        ),
                        child: Text(label),
                      ),
                    ),
                  ),
                const SizedBox(width: 48, child: Icon(Icons.search_rounded, size: 21, color: Colors.white)),
              ],
            ),
          ],
        ),
      ),
    ),
  );

  Widget tile(int i, {bool watching = false}) {
    final film = _films[i];
    final lit = focus == i;
    return TvTween(
      value: lit ? 1 : 0,
      duration: Duration(milliseconds: lit ? 158 : 212),
      curve: const Cubic(.19, .8, .25, 1),
      child: RepaintBoundary(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8.5),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.asset('assets/living/${film.$1}', fit: BoxFit.cover),
              if (watching) ...[
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Color(0x99000000)],
                      stops: [.64, 1],
                    ),
                  ),
                ),
                Positioned(
                  left: 10,
                  right: 10,
                  bottom: 8,
                  child: LinearProgressIndicator(
                    borderRadius: BorderRadius.circular(3),
                    value: const [.61, .29, .82, .48][i],
                    minHeight: 2.3,
                    backgroundColor: Colors.white38,
                    color: Colors.white,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      builder:
          (_, t, poster) => SizedBox(
            width: _w,
            height: 154,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: 0,
                  top: -1.2 * t,
                  width: _w,
                  height: _h,
                  child: Transform.scale(
                    scale: 1 + t * .066,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8.5),
                        boxShadow: [
                          if (t > 0)
                            BoxShadow(
                              color: Colors.black.withValues(alpha: t * .62),
                              blurRadius: 15 * t,
                              offset: Offset(0, 8 * t),
                            ),
                        ],
                      ),
                      child: Stack(
                        fit: StackFit.expand,
                        clipBehavior: Clip.none,
                        children: [
                          poster!,
                          if (t > 0)
                            Positioned.fill(
                              left: -1.2,
                              top: -1.2,
                              right: -1.2,
                              bottom: -1.2,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(9.5),
                                  border: Border.all(color: Colors.white.withValues(alpha: .9 * t), width: 1.25),
                                  gradient: LinearGradient(
                                    begin: Alignment(-.7 + t * .4, -1),
                                    end: const Alignment(.18, .35),
                                    colors: [Colors.white.withValues(alpha: t * .15), Colors.transparent],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: _h + 7 + t * 4,
                  child: Text(film.$2, style: type(14.4, bold: lit, color: Color.lerp(_quiet, Colors.white, t)!)),
                ),
              ],
            ),
          ),
    );
  }

  Widget row(int start, {bool watching = false}) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (int j = 0; j < 4; j++) ...[if (j > 0) const SizedBox(width: 16), tile(start + j, watching: watching)],
    ],
  );

  Widget home() => Stack(
    fit: StackFit.expand,
    children: [
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        height: 395,
        child: Image.asset('assets/living/hero-spring.webp', fit: BoxFit.fill),
      ),
      const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x61000000), Colors.transparent, Colors.transparent, _base],
            stops: [0, .25, .50, .73],
          ),
        ),
      ),
      Positioned(
        left: 47,
        top: 128,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '春',
              style: TextStyle(fontFamily: 'LivingSans', fontSize: 56, height: 1.12, color: Colors.white),
            ),
            const SizedBox(height: 10),
            Text('2019   ·   奇幻冒险   ·   8 分钟', style: type(14, color: const Color(0xffdadbe0))),
            const SizedBox(height: 22),
            Row(
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 154),
                  height: 37,
                  width: 106,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: focus == -1 ? Colors.white : Colors.white24,
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.play_arrow_rounded, color: focus == -1 ? _base : Colors.white, size: 23),
                      const SizedBox(width: 3),
                      Text('播放', style: type(15, bold: true, color: focus == -1 ? _base : Colors.white)),
                      const SizedBox(width: 6),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                const CircleAvatar(
                  backgroundColor: Color(0x33ffffff),
                  radius: 18.5,
                  child: Icon(Icons.add_rounded, color: Colors.white, size: 22),
                ),
              ],
            ),
          ],
        ),
      ),
      Positioned(left: _edge, top: 332, child: Text('继续观看', style: type(20, bold: true))),
      Positioned(left: _edge, top: 371, child: row(0, watching: true)),
    ],
  );

  Widget library() => Stack(
    fit: StackFit.expand,
    children: [
      const DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(center: Alignment(-.75, -1.15), radius: 1.52, colors: [Color(0xff242a38), _base]),
        ),
      ),
      Positioned(left: _edge, top: 92, child: Text('最近加入', style: type(23, bold: true))),
      Positioned(
        right: _edge,
        top: 100,
        child: Row(
          children: [
            Text('全部影片', style: type(14, color: _quiet)),
            const SizedBox(width: 4),
            const Icon(Icons.keyboard_arrow_down_rounded, color: _quiet, size: 17),
          ],
        ),
      ),
      Positioned(left: _edge, top: 145, child: row(0)),
      Positioned(left: _edge, top: 312, child: row(4)),
      Positioned(
        left: _edge,
        bottom: 38,
        child: Row(
          children: [
            Text('正在整理', style: type(12.7, color: _quiet)),
            const SizedBox(width: 11),
            SizedBox(
              width: 90,
              child: LinearProgressIndicator(
                minHeight: 3,
                borderRadius: BorderRadius.circular(2),
                value: 48 / 64,
                backgroundColor: Colors.white24,
                color: _quiet,
              ),
            ),
            const SizedBox(width: 11),
            Text('48 / 64', style: type(12.7, color: _quiet)),
          ],
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: _base,
    child: Stack(
      fit: StackFit.expand,
      children: [
        TvTween(
          value: tab.toDouble(),
          duration: const Duration(milliseconds: 210),
          builder:
              (_, f, _) => Stack(
                fit: StackFit.expand,
                children: [
                  if (f < 1) Transform.translate(offset: Offset(-10 * f, 0), child: RepaintBoundary(child: home())),
                  if (f > 0)
                    Opacity(
                      opacity: f,
                      child: Transform.translate(
                        offset: Offset(10 * (1 - f), 0),
                        child: RepaintBoundary(child: library()),
                      ),
                    ),
                ],
              ),
        ),
        Positioned(top: 27, left: 0, right: 0, child: Center(child: header())),
      ],
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadLivingFonts();
    final icons = File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
    );
    await (FontLoader('MaterialIcons')..addFont(icons.readAsBytes().then((data) => ByteData.sublistView(data)))).load();
  });
  testWidgets('Home and library remote focus study', (tester) async {
    final inheritedShadows = debugDisableShadows;
    debugDisableShadows = false;
    try {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1920, 1080);
      addTearDown(tester.view.reset);
      final folder = Directory('docs/living/tv-shell-review')..createSync(recursive: true);
      final key = GlobalKey();
      const bool video = bool.fromEnvironment('MOTION');
      final frames = Directory('build/shell-frames');
      if (video) frames.createSync(recursive: true);
      Future<void> render(int tab, int focused) async {
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            home: RepaintBoundary(key: key, child: Material(color: _base, child: _Sample(tab, focused))),
          ),
        );
      }

      await render(0, -1);
      await tester.runAsync(() async {
        final context = key.currentContext!;
        for (final name in ['hero-spring.webp', for (final f in _films) f.$1]) {
          await precacheImage(AssetImage('assets/living/$name'), context);
        }
      });
      await tester.pumpAndSettle();
      Future<File> save(String path, double ratio) async {
        final file = File(path);
        await tester.runAsync(() async {
          final object = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await object.toImage(pixelRatio: ratio);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
        return file;
      }

      int number = 0;
      String frame() => '${frames.path}/f${(number++).toString().padLeft(4, '0')}.png';
      Future<void> state(int tab, int focused, int hold, {String? still}) async {
        await render(tab, focused);
        if (video) {
          File? latest;
          for (int i = 0; i < 16; i++) {
            await tester.pump(Duration(microseconds: i % 3 == 0 ? 16666 : 16667));
            latest = await save(frame(), 4 / 3);
          }
          for (int i = 0; i < hold; i++) {
            latest!.copySync(frame());
          }
        } else {
          await tester.pumpAndSettle();
        }
        if (still != null) await save('${folder.path}/$still.png', 2);
        expect(tester.takeException(), isNull);
      }

      await state(0, -1, 59, still: 'home');
      await state(0, -2, 15);
      await state(1, -2, 26);
      await state(1, 0, 26);
      await state(1, 1, 48, still: 'library');
      await state(1, 2, 9);
      await state(1, 6, 32);
      await state(1, 2, 12);
      await state(1, -2, 9);
      await state(0, -2, 12);
      await state(0, -1, 22);
      expect(find.text('Ghosten'), findsNothing);
      expect(find.text('应用'), findsNothing);
      if (video) expect(number, 446);
    } finally {
      debugDisableShadows = inheritedShadows;
    }
  }, timeout: const Timeout(Duration(minutes: 6)));
}
