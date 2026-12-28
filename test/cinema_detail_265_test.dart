import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/art.dart';
import 'package:ghosten_player/pages_tv/living/cinema.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/motion.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _down = LogicalKeyboardKey.arrowDown;
const _right = LogicalKeyboardKey.arrowRight;
const _back = LogicalKeyboardKey.escape;
const _ok = LogicalKeyboardKey.select;

class _Shelf extends LivingLibrary {
  _Shelf(super.prefs, this.shelfWorks, this.kids);
  @override
  final List<Work> shelfWorks;
  @override
  final bool kids;
  @override
  Work? resolve(Work item) => shelfWorks.where((w) => w.id == item.id).firstOrNull;
}

void main() {
  late List<int> plays;
  late List<String> opened;
  final series = Work.result(
    VodTitle(
      '长篇故事',
      [VodEpisode('预告', 'preview'), for (int i = 1; i <= 76; i++) VodEpisode('第 $i 集', 'file$i')],
      id: 'series',
      category: '剧集',
      description: '一部剧的简介。' * 24,
      info: const {'actors': '甲 / 乙 / 丙 / 丁 / 戊 / 己 / 庚 / 辛', 'episodeTotal': '76'},
    ),
  );
  Work film(String name, {bool preview = false}) => Work.result(
    VodTitle(
      name,
      [if (preview) VodEpisode('预告', 'preview'), VodEpisode('正片', 'file')],
      id: name,
      category: '电影',
      info: const {'actors': '乙'},
    ),
  );

  Future<void> mount(WidgetTester tester, List<Work> works, {bool kids = false}) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1920, 1080);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final lib = _Shelf(await SharedPreferences.getInstance(), works, kids);
    addTearDown(lib.dispose);
    plays = [];
    opened = [];
    await tester.pumpWidget(
      MaterialApp(
        home: CinemaDetail(
          item: works.first,
          library: lib,
          onPlay: (i, _) async {
            plays.add(i);
          },
          onFavorite: () async {},
          onRelated: (w) => opened.add(w.title),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, List<LogicalKeyboardKey> keys) async {
    for (final key in keys) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  }

  testWidgets('Five aligned stills, original episode ids and follow share one detail surface', (tester) async {
    await mount(tester, [series]);
    expect(tester.getTopLeft(find.byType(FilmMark)).dx, 40);
    expect(tester.getTopLeft(find.text('剧集')).dy, closeTo(382, 1));
    expect(tester.getTopLeft(find.text('第 1 集')).dx, 40);
    expect(tester.getTopLeft(find.text('第 5 集')).dx, 760);
    expect(find.text('第 6 集'), findsNothing);
    expect(find.text('追剧'), findsOneWidget);
    await press(tester, [_ok, _right, _right]);
    expect(plays, [1]);
    expect(tester.widgetList<ActionPill>(find.byType(ActionPill)).singleWhere((button) => button.focused).label, '追剧');
    await press(tester, [_down, for (var i = 0; i < 5; i++) _right, _ok]);
    expect(plays, [1, 6]);
    expect(tester.getTopLeft(find.text('剧集')).dy, closeTo(206, 1));
    expect(find.text('第 1 集'), findsNothing);
    expect(find.text('第 6 集'), findsOneWidget);
  });

  testWidgets('Cast and recommendations are separate rows and return to the selected episode', (tester) async {
    await mount(tester, [series, film('第一部'), film('第一部'), film('第二部')]);
    await press(tester, [_down, _right, _down, _down]);
    expect(tester.getTopLeft(find.text('演员阵容')).dy, closeTo(183, 1));
    expect(tester.getTopLeft(find.text('你可能也喜欢')).dy, closeTo(350, 1));
    await press(tester, [for (var i = 0; i < 7; i++) _right]);
    expect(find.text('辛'), findsOneWidget);
    await press(tester, [_down, _right, _ok]);
    expect(opened, ['第二部']);
    await press(tester, [_back, _back, _back, _ok]);
    expect(plays, [2]);
  });

  testWidgets('A movie with a separate preview opens the feature and never offers follow', (tester) async {
    await mount(tester, [film('故事片', preview: true)]);
    expect(find.text('追剧'), findsNothing);
    expect(find.text('选集'), findsNothing);
    await press(tester, [_ok, _down, _right, _ok]);
    expect(plays, [1, 0]);
  });

  testWidgets('Kids cannot follow or open recommendations from detail', (tester) async {
    await mount(tester, [series, film('第二部')], kids: true);
    expect(find.text('追剧'), findsNothing);
    await press(tester, [_down, _down, _down, _down]);
    expect(find.text('你可能也喜欢'), findsNothing);
    expect(find.text('相关作品'), findsNothing);
    expect(opened, isEmpty);
  });

  testWidgets('Scene keeps native masters, crops the inset layer and releases the old texture after dissolve', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1920, 1080);
    addTearDown(tester.view.reset);
    const poster = 'https://example.invalid/p.jpg';
    const panorama = 'https://example.invalid/w.jpg';
    const master = 'https://example.invalid/h.jpg';
    Future<void> seed(String url, int request, int width, int height) async {
      final key = await visualProvider(url, width: request).obtainKey(ImageConfiguration.empty);
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(const Color(0xff663333), BlendMode.src);
      final picture = recorder.endRecording();
      final frame = ImageInfo(image: picture.toImageSync(width, height));
      picture.dispose();
      imageCache.putIfAbsent(key, () => OneFrameImageStreamCompleter(SynchronousFuture(frame)));
      addTearDown(() => imageCache.evict(key));
    }

    await seed(poster, 512, 512, 768);
    await seed(panorama, 1920, 1280, 720);
    await seed(master, 1920, 1920, 1080);
    Future<void> show(String url, {bool compact = false}) async {
      final work = Work.result(
        VodTitle(
          url.hashCode.toString(),
          [VodEpisode('正片', 'test')],
          id: url.hashCode.toString(),
          category: '电影',
          poster: url == poster ? url : null,
          info: {if (url != poster) 'hero': url},
        ),
      );
      await tester.pumpWidget(
        MaterialApp(home: FeatureScene(item: work, member: 'test', motion: true, compact: compact)),
      );
    }

    final raw = find.byType(RawImage);
    ui.Image image() => tester.widget<RawImage>(raw).image!;
    await show(panorama);
    await tester.pumpAndSettle();
    expect((image().width, image().height), (1280, 720));
    await show(poster, compact: true);
    await tester.pump(const Duration(milliseconds: 65));
    expect(raw, findsNWidgets(2));
    await tester.pumpAndSettle();
    expect((image().width, image().height), (828, 808));
    expect(tester.getSize(raw).width, closeTo(414 * .7, .01));
    TvMotion.setEffects(7);
    try {
      await show(master);
      expect((image().width, image().height), (1920, 1080));
      expect(tester.getSize(raw), const Size(960, 540));
    } finally {
      TvMotion.setEffects(-1);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
