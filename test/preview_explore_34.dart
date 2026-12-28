// Desktop-only design study. No catalogue, network, drive, playback or task calls.
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_living.dart' show loadLivingFonts;
import 'package:ghosten_player/pages_tv/living/art.dart';
import 'package:ghosten_player/pages_tv/living/motion.dart';
import 'package:ghosten_player/pages_tv/living/release_visuals.dart';
import 'package:ghosten_player/pages_tv/living/tv_icons.dart';

const _back = 'assets/living/maze-547904.jpg';
final _cast = releaseVisuals['绝命毒师']!;
const _names = {
  'Bryan Cranston': '沃尔特·怀特',
  'Aaron Paul': '杰西·平克曼',
  'Anna Gunn': '斯凯勒·怀特',
  'RJ Mitte': '小沃尔特',
  'Dean Norris': '汉克·施拉德',
  'Betsy Brandt': '玛丽·施拉德',
};
final _posters = [
  'assets/living/maze-1253519.jpg',
  releaseVisuals['漫长的季节']!['poster']!,
  'assets/living/movie-tt0189219.jpg',
  'assets/living/maze-1489169.jpg',
  releaseVisuals['琅琊榜']!['poster']!,
  'assets/living/movie-tt2070649.jpg',
  'assets/living/maze-1568449.jpg',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadLivingFonts);
  testWidgets('Explore concept at living-room scale', (t) async {
    t.view.devicePixelRatio = 2;
    t.view.physicalSize = const Size(1920, 1080);
    addTearDown(t.view.reset);
    final root = GlobalKey();
    Future<void> render(int page) => t.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData.dark(),
          home: Material(
            key: const ValueKey('design'),
            color: const Color(0xff0a0b0d),
            child: page < 0 ? null : _study(page),
          ),
        ),
      ),
    );
    await render(-1);
    final context = t.element(find.byKey(const ValueKey('design')));
    await t.runAsync(() async {
      for (final p in [_back, ..._posters, for (final name in _names.keys) _cast['actor.$name']!]) {
        await precacheImage(AssetImage(p), context);
      }
    });
    for (final (i, label) in ['explore', 'wish', 'queued', 'ready'].indexed) {
      await render(i);
      for (var tick = 0; tick < 80; tick++) {
        await t.pumpAndSettle();
        if (t.widgetList<RawImage>(find.byType(RawImage)).every((img) => img.image != null)) break;
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      }
      expect(
        t.widgetList<RawImage>(find.byType(RawImage)).where((img) => img.image != null),
        hasLength(i == 0 ? 8 : 7),
      );
      expect(t.takeException(), isNull);
      await t.runAsync(() async {
        final scene = root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final frame = await scene.toImage(pixelRatio: 2);
        try {
          final bytes = await frame.toByteData(format: ui.ImageByteFormat.png);
          const folder = String.fromEnvironment('TV_PREVIEW_DIR', defaultValue: 'build/explore34');
          await Directory(folder).create(recursive: true);
          await File('$folder/$label.png').writeAsBytes(bytes!.buffer.asUint8List());
        } finally {
          frame.dispose();
        }
      });
    }
  });
}

Widget _study(int page) {
  final home = page == 0;
  const dim = Color(0xffdadadc);
  final gradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: const [Color(0x00101113), Color(0x080b0b0d), Color(0xe20b0b0d), Color(0xff0b0b0d)],
    stops: home ? const [0, .30, .61, .88] : const [0, .43, .70, .88],
  );
  return Stack(
    fit: StackFit.expand,
    children: [
      Image.asset(_back, fit: BoxFit.cover),
      const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xf10b0b0d), Color(0xc40b0b0d), Color(0x140b0b0d), Color(0x05000000)],
            stops: [0, .31, .62, 1],
          ),
        ),
      ),
      DecoratedBox(decoration: BoxDecoration(gradient: gradient)),
      Positioned(
        left: 50,
        top: home ? 76 : 55,
        width: home ? 400 : 344,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('BREAKING BAD', style: type(14, bold: true, color: dim, spacing: 2.3)),
            const SizedBox(height: 4),
            Text('绝命毒师', style: type(48, bold: true, spacing: -1.5)),
            const SizedBox(height: 9),
            Text('剧情  ·  犯罪      2008      5 季', style: type(16, color: dim)),
            SizedBox(height: home ? 12 : 16),
            Text(
              home ? '一位化学老师的秘密，改变了两个家庭的命运。' : '一位高中化学老师得知自己身患绝症。为了给家人留下一笔钱，他找到了昔日的学生杰西，做了一个改变彼此一生的决定。',
              style: type(16).copyWith(height: 1.5),
            ),
            if (!home) ...[
              const SizedBox(height: 21),
              Row(
                children: [
                  TvGlass(
                    bright: true,
                    tint: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          switch (page) {
                            1 => TvIcons.add,
                            2 => TvIcons.check_rounded,
                            _ => TvIcons.play_arrow_rounded,
                          },
                          color: ink,
                          size: 22,
                        ),
                        const SizedBox(width: 6),
                        Text(switch (page) {
                          1 => '想看',
                          2 => '已想看',
                          _ => '播放第 1 集',
                        }, style: type(17, bold: true, color: ink)),
                      ],
                    ),
                  ),
                  if (page == 2) ...[const SizedBox(width: 15), Text('正在寻找，找到后提醒你', style: type(14, color: dim))],
                ],
              ),
            ],
          ],
        ),
      ),
      Positioned(left: 50, top: home ? 261 : 339, child: Text(home ? '探索' : '演员阵容', style: type(21, bold: true))),
      if (home)
        for (final (i, p) in _posters.indexed)
          Positioned(
            left: 50 + 145.0 * i,
            top: 308,
            width: 124,
            height: 186,
            child: Transform.scale(
              scale: i == 0 ? 1.08 : 1,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(9),
                  boxShadow:
                      i == 0 ? const [BoxShadow(blurRadius: 24, color: Color(0xa5000000), offset: Offset(0, 8))] : null,
                ),
                child: Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(9)),
                  foregroundDecoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: i == 0 ? Colors.white : const Color(0x24ffffff),
                      width: i == 0 ? 2.7 : .55,
                    ),
                  ),
                  child: Image.asset(p, fit: BoxFit.cover),
                ),
              ),
            ),
          ),
      if (!home)
        for (final (i, entry) in _names.entries.indexed)
          Positioned(
            left: 28 + i * 152.0,
            top: 378,
            width: 145,
            child: Column(
              children: [
                ClipOval(
                  child: Image.asset(
                    _cast['actor.${entry.key}']!,
                    width: 82,
                    height: 82,
                    alignment: const Alignment(0, -.5),
                    fit: BoxFit.cover,
                  ),
                ),
                const SizedBox(height: 9),
                Text(entry.key, style: type(14, bold: true), maxLines: 1),
                const SizedBox(height: 2),
                Text(entry.value, style: type(14, color: const Color(0xffb0b0b5)), maxLines: 1),
              ],
            ),
          ),
    ],
  );
}
