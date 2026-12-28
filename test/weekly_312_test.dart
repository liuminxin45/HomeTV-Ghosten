import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_living.dart';
import 'package:ghosten_player/pages_tv/living/explore_ui.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/watch_hub.dart';
import 'package:ghosten_player/pages_tv/living/weekly.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const vault = MethodChannel('living/vault');
  late LivingLibrary lib;
  late Discovery d;
  bool broken = false;
  var writes = 0;
  String? docs;
  setUpAll(loadLivingFonts);
  setUp(() async {
    broken = false;
    docs = null;
    writes = 0;
    SharedPreferences.setMockInitialValues({});
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read' && call.arguments.toString().startsWith('explore.cache.')) return docs;
      if (call.method == 'read' && broken) throw PlatformException(code: 'locked');
      if (call.method == 'write') writes++;
      return null;
    });
    lib = LivingLibrary(await SharedPreferences.getInstance());
    d = WatchHub.of(lib).discovery;
  });
  tearDown(() {
    WatchHub.of(lib).unmount();
    lib.dispose();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, null);
  });
  test('release pack, no LAN: real cover assets, unique week, high quality and date rollover', () async {
    await d.load(start: false);
    final manifest = jsonDecode(await rootBundle.loadString('assets/living/weekly.json')) as Map<String, dynamic>;
    final date = DateTime.parse(manifest['day'] as String);
    final rows = await WeeklyArt.load();
    expect(rows, hasLength(720));
    final assets = await AssetManifest.loadFromAssetBundle(rootBundle);
    final entries = assets.listAssets().toSet();
    for (final (slot, row) in rows.indexed) {
      final url = row['poster'] as String;
      expect(WeeklyArt.eligible(url), isTrue);
      expect(WeeklyArt.slot(url), isNotNull);
      expect(entries, contains(WeeklyArt.asset(url)), reason: 'cover $slot');
      expect(row.keys.toSet().intersection({'token', 'cookie', 'url', 'play', 'episodes'}), isEmpty);
      expect(row['year'], lessThanOrEqualTo(date.year));
    }
    expect(rows.map((r) => r['id']).toSet(), hasLength(720));
    final bytes = await rootBundle.load('assets/living/weekly-atlas.webp');
    final codec = await ui.instantiateImageCodec(bytes.buffer.asUint8List());
    final image = (await codec.getNextFrame()).image;
    expect([image.width, image.height], [1440, 1728]);
    image.dispose();
    codec.dispose();
    final monday = DateTime(date.year, date.month, date.day - date.weekday + 1);
    final seen = <String>{};
    final browse = DiscoverRanking.browse(d.catalog, today: date);
    expect(browse.length, greaterThanOrEqualTo(720));
    expect(browse.length, d.catalog.length);
    debugPrint(
      'offline ${browse.length}, movies ${browse.where((i) => !i.series).length}, ready ${browse.where((i) => WeeklyArt.ready(i.poster)).length}',
    );
    for (var i = 0; i < 7; i++) {
      final day = DateTime(monday.year, monday.month, monday.day + i);
      final picks = d.picks(weekly: true, today: day);
      expect(picks, hasLength(42));
      expect(picks.every((i) => i.rating != null && i.rating! >= 7.5 && WeeklyArt.ready(i.poster)), isTrue);
      expect(picks.take(30).every((r) => r.year >= day.year - 1), isTrue);
      expect(picks.map((r) => r.identity).toSet(), hasLength(42));
      expect(picks.map((r) => r.id), d.picks(weekly: true, today: day).map((r) => r.id));
      seen.addAll(picks.map((r) => r.identity));
    }
    debugPrint('weekly unique ${seen.length}/294');
    expect(seen.length, greaterThanOrEqualTo(275));
    for (final day in [DateTime(date.year, 12, 31), DateTime(date.year + 1), DateTime(date.year + 1, 2, 28)]) {
      final picks = d.picks(weekly: true, today: day);
      expect(picks, hasLength(42));
      expect(picks.every((r) => r.year <= day.year), isTrue);
    }
  });
  test('bad calendar days, future dates, malformed actor and image hosts fail closed', () {
    DiscoverTitle card(String date) => DiscoverTitle({
      'id': 'aa',
      'premiere': date,
      'kind': 'film',
      'title': '测试',
      'year': 2024,
      'roles': {'张': 42},
      'faces': {'张': false},
      'poster': 'https://image.tmdb.org/t/p/w500/test.jpg',
    });
    for (final date in ['2024-02-30', '2024-03-01', '2024-02-31', '2024-13-01', '2024-2-2', '2023-02-28']) {
      expect(DiscoverRanking.browse([card(date)], today: DateTime(2024, 2, 29)), isEmpty);
    }
    for (final year in [2002, 2003]) {
      final original = DiscoverTitle({
        ...card('2003-01-01').record,
        'id': 'cn.1.gKPkY0jBQnn2Sx',
        'title': '无间道',
        'year': year,
      });
      expect(original.year, 2002);
      expect(original.firstDay, isNull);
      expect(DiscoverRanking.browse([original], today: DateTime(2026)), [original]);
    }
    final leap = card('2024-02-29');
    expect(DiscoverRanking.browse([leap], today: DateTime(2024, 2, 29)), [leap]);
    expect(leap.role('张'), isEmpty);
    expect(leap.face('张'), isEmpty);
    for (final path in [
      'https://127.0.0.1/c.jpg',
      'https://image.tmdb.org.evil.com/test.jpg',
      'https://image.tmdb.org/../../test.jpg',
      'https://image.tmdb.org/z.png?private=1',
      'file:///abc.jpg',
    ]) {
      expect(WeeklyArt.eligible(path), isFalse);
    }
  });
  test('locked wishes never overwrite data or suppress public browsing', () async {
    broken = true;
    docs = jsonEncode({
      'day': '2099-01-01',
      'v': 1,
      'items': [
        {
          'id': 'injected',
          'year': 2022,
          'title': '测试',
          'kind': 'film',
          'poster': 'https://image.tmdb.org/t/p/w500/test.jpg',
        },
      ],
    });
    await d.load(start: false);
    expect(d.visible, isTrue);
    expect(d.catalog.length, greaterThanOrEqualTo(720));
    expect(d.catalog.any((r) => r.id == 'injected'), isFalse);
    await d.want(d.catalog.first);
    expect(writes, 0);
    expect(d.wishes, isEmpty);
  });
  testWidgets('every bundled poster has a first frame while turning rapidly, before full decode', (t) async {
    t.view.devicePixelRatio = 2;
    t.view.physicalSize = const Size(1920, 1080);
    addTearDown(t.view.reset);
    await t.runAsync(() => d.load(start: false));
    // A handful of titles already have an older, local cover. Test every new
    // atlas slot directly, including those hidden by the merged catalogue.
    final bundle = (await t.runAsync(() => WeeklyArt.load()))!;
    final items = bundle.map((row) => DiscoverTitle.parse(row)!).toList();
    expect(items, hasLength(720));
    final day = d.picks(weekly: true);
    debugPrint(
      'daily atlas ${day.where((e) => WeeklyArt.slot(e.poster) != null).length}, ready ${day.where((e) => WeeklyArt.ready(e.poster)).length}',
    );
    expect(day.where((e) => WeeklyArt.ready(e.poster)), hasLength(42));
    await t.pumpWidget(const MaterialApp(home: SizedBox()));
    final context = t.element(find.byType(SizedBox).last);
    await t.runAsync(() => precacheImage(WeeklyArt.atlas, context));
    int checked = 0;
    Future<void> frame(int cursor, bool grid) async {
      // Exactly one pump, no time for a network request or a second frame.
      await t.pumpWidget(
        MaterialApp(
          home: Center(
            child: ExploreStrip(
              title: '探索',
              items: items,
              index: cursor,
              active: true,
              onOpen: (_) {},
              motion: false,
              grid: grid,
            ),
          ),
        ),
      );
      final n = grid ? 12 : 6;
      final start = grid ? cursor : (cursor - 4).clamp(0, items.length - n);
      expect(t.takeException(), isNull);
      final rendered = t.widgetList<CoverPreview>(find.byType(CoverPreview)).map((w) => w.slot).toSet();
      final painted = find.descendant(of: find.byType(CoverPreview), matching: find.byType(CustomPaint));
      expect(painted.evaluate().length, rendered.length);
      for (final item in items.skip(start).take(n)) {
        if (!rendered.contains(WeeklyArt.slot(item.poster))) {
          final photos = t.widgetList<RawImage>(
            find.descendant(of: find.byKey(ValueKey(item.id)), matching: find.byType(RawImage)),
          );
          expect(photos.any((i) => i.image != null), isTrue, reason: 'first frame $cursor');
        }
        checked++;
      }
    }

    for (int i = 0; i < 42; i++) {
      await frame(i, false);
    }
    for (int i = 0; i < items.length; i += 12) {
      await frame(i, true);
    }
    debugPrint('first frame posters $checked');
    expect(checked, greaterThanOrEqualTo(972));
    await t.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('remote, 12 visible cards, year/category changes, next page and exact focus return', (t) async {
    t.view.devicePixelRatio = 2;
    t.view.physicalSize = const Size(1920, 1080);
    addTearDown(t.view.reset);
    await t.runAsync(() => d.load(start: false));
    final selected = <String>[];
    await t.pumpWidget(MaterialApp(home: ExploreShelfPage(d, (r) => selected.add(r.id))));
    await t.pump();
    ExploreStrip grid() => t.widget<ExploreStrip>(find.byType(ExploreStrip));
    Future<void> key(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await t.pump(const Duration(milliseconds: 48));
      expect(t.takeException(), isNull);
    }

    expect(grid().grid, isTrue);
    expect(grid().items.length, greaterThanOrEqualTo(720));
    final id = grid().items[0].id;
    await key(LogicalKeyboardKey.arrowRight);
    await key(LogicalKeyboardKey.arrowDown);
    expect(grid().index, 7);
    await key(LogicalKeyboardKey.arrowDown);
    expect(grid().index, 13);
    final target = grid().items[13];
    expect(find.byKey(ValueKey(target.id)), findsOneWidget);
    expect(find.byKey(ValueKey(id)), findsNothing);
    await key(LogicalKeyboardKey.select);
    expect(selected, [target.id]);
    await key(LogicalKeyboardKey.pageUp);
    expect(grid().index, 1);
    await key(LogicalKeyboardKey.arrowUp);
    await key(LogicalKeyboardKey.arrowRight);
    expect(grid().items.every((r) => r.year >= d.catalogDay.year - 1), isTrue);
    await key(LogicalKeyboardKey.arrowLeft);
    await key(LogicalKeyboardKey.arrowUp);
    await key(LogicalKeyboardKey.arrowRight);
    expect(grid().title, '华语');
    await key(LogicalKeyboardKey.arrowLeft);
    await key(LogicalKeyboardKey.select);
    expect(grid().index, 1);
    for (var n = 0; n < 80; n++) {
      await key(LogicalKeyboardKey.pageDown);
    }
    expect(grid().index, grid().items.length - 1);
    await key(LogicalKeyboardKey.arrowRight);
    expect(grid().index, grid().items.length - 1);
    expect(writes, 0);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump(const Duration(seconds: 2));
  });
}
