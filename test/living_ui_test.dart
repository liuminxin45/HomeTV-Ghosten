import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_living.dart';
import 'package:ghosten_player/pages_tv/living/art.dart';
import 'package:ghosten_player/pages_tv/living/cinema.dart';
import 'package:ghosten_player/pages_tv/living/explore_ui.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/sidebar.dart';
import 'package:ghosten_player/pages_tv/living/watch_hub.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _export = bool.fromEnvironment('EXPORT_TV');
const _right = LogicalKeyboardKey.arrowRight;
const _left = LogicalKeyboardKey.arrowLeft;
const _down = LogicalKeyboardKey.arrowDown;
const _up = LogicalKeyboardKey.arrowUp;
const _ok = LogicalKeyboardKey.select;

// The default test flavor excludes Living's images and fonts from its bundle.
// Read fixtures from the checkout in that case. Screenshot exports always
// exercise the real flavor bundle and will fail if a packaged asset is missing.
class _Fixtures extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    if (!key.startsWith('assets/living/')) return rootBundle.load(key);
    return ByteData.sublistView(File(key).readAsBytesSync());
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AssetBundle bundle = rootBundle;

  setUpAll(() async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    if (_export || manifest.listAssets().contains('assets/living/chinese.otf')) {
      await loadLivingFonts();
      // The production catalogue decodes on a worker isolate. Let it finish
      // under real time before the widget tests switch to the simulated clock.
      await Discovery.prepareSelection();
    } else {
      bundle = _Fixtures();
      await loadLivingFonts(bundle);
    }
    final root = Platform.environment['FLUTTER_ROOT'];
    final icons = File('$root/bin/cache/artifacts/material_fonts/materialicons-regular.otf');
    final loader = FontLoader('MaterialIcons')
      ..addFont(icons.readAsBytes().then((bytes) => ByteData.sublistView(bytes)));
    await loader.load();
  });

  testWidgets('child sidebar never instantiates an adult destination and reverses without an extra activation', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'living.profile': '儿童'});
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    await tester.pumpWidget(DefaultAssetBundle(bundle: bundle, child: LivingApp(library: lib)));
    Future<void> key(LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
    }

    LivingSidebar nav() => tester.widget<LivingSidebar>(find.byType(LivingSidebar));
    await tester.pump();
    expect(nav().focused, isFalse);
    await key(_left);
    expect(nav().pages, [TvPage.search, TvPage.home, TvPage.mine]);
    for (final k in [_up, _up, _down, _down, _down, _up, _down]) {
      await key(k);
      expect(find.byType(CinemaWall, skipOffstage: false), findsNothing);
    }
    expect(nav().pages[nav().active], TvPage.mine);
    await key(_ok);
    await tester.pump(const Duration(milliseconds: 360));
    expect(nav().focused, isFalse);
    expect(find.text('观看记录'), findsOneWidget);
    expect(find.text('在线点播'), findsNothing);
    expect(find.text('管理片库'), findsNothing);
    await key(_left);
    await key(_up);
    await key(_right);
    expect(nav().pages[nav().active], TvPage.home);
    expect(nav().focused, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    lib.dispose();
  });

  testWidgets('Feature occupies the first screen, advances only on request and restores the shelf cursor', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('living/vault'),
      (call) async => call.method == 'contains' ? false : null,
    );
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    await tester.pumpWidget(DefaultAssetBundle(bundle: bundle, child: LivingApp(library: lib)));
    Future<void> press(LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(tester.takeException(), isNull);
    }

    Work hero() => tester.widget<FeaturedBackdrop>(find.byType(FeaturedBackdrop)).item;
    ActionPill focused() => tester.widgetList<ActionPill>(find.byType(ActionPill)).singleWhere((p) => p.focused);
    await tester.pumpAndSettle();
    final initial = hero();
    expect(WatchHub.of(lib).discovery.visible, isTrue);
    expect(WatchHub.of(lib).discovery.catalog.length, greaterThanOrEqualTo(720));
    final strip = find.byType(ExploreStrip).first;
    final cover = find.descendant(of: strip, matching: find.byType(GestureDetector)).first;
    final firstTile = find.byType(WideTileArt).first;
    expect(tester.widget<ExploreStrip>(strip).items, hasLength(42));
    expect(tester.getTopLeft(cover).dy, inInclusiveRange(480, 486));
    expect(tester.getTopLeft(cover).dx, 40);
    expect(tester.getSize(cover), const Size(133, 198));
    expect(tester.getTopLeft(firstTile).dy, inInclusiveRange(459 + 265, 486 + 265));
    expect(tester.getSize(firstTile), const Size(160, 90));
    expect(tester.getTopLeft(firstTile).dx, 40);
    expect(focused().primary, isTrue);
    for (final button in ['收藏', '影片详情', '下一部精选']) {
      await press(_right);
      expect(focused().label, button);
    }
    await tester.pump(const Duration(seconds: 10));
    expect(hero().id, initial.id);
    await press(_ok);
    expect(hero().id, isNot(initial.id));
    expect(focused().label, '下一部精选');
    final second = hero().id;
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(hero().id, isNot(second));
    await press(_down);
    expect(tester.getBottomLeft(cover).dy, lessThan(500));
    for (final key in [_right, _right, _left, _left]) {
      await press(key);
    }
    expect(tester.widgetList<ExploreStrip>(strip).singleWhere((s) => s.active).index, 0);
    await press(_right);
    await press(_up);
    expect(focused().primary, isTrue);
    expect(focused().label, '全部探索');
    await press(_down);
    expect(tester.widgetList<ExploreStrip>(strip).singleWhere((s) => s.active).index, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    lib.dispose();
  });

  testWidgets('Remote control, independent sources, details and return focus', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('living/launch'),
      (call) async =>
          call.method == 'apps'
              ? [
                {'id': 'com.ghosten.player', 'name': 'Ghosten Player'},
              ]
              : null,
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('living/vault'),
      (call) async => call.method == 'contains' ? false : null,
    );
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    final key = GlobalKey();

    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(tester.takeException(), isNull);
    }

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await settle();
    }

    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await settle();
    }

    Future<void> capture(String name) async {
      if (!_export) return;
      await tester.runAsync(() async {
        final target = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await target.toImage(pixelRatio: 2);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        const folder = String.fromEnvironment('TV_PREVIEW_DIR', defaultValue: 'build/preview248');
        await Directory(folder).create(recursive: true);
        await File('$folder/$name.png').writeAsBytes(png!.buffer.asUint8List());
        image.dispose();
      });
    }

    TvPage tab() => TvPage.adult[tester.widget<LivingSidebar>(find.byType(LivingSidebar)).active];
    int card() => tester.widgetList<Shelf>(find.byType(Shelf)).singleWhere((s) => s.selected >= 0).selected;
    // TCL reports zero window transition scale even with in-app motion enabled.
    final platform = tester.binding.platformDispatcher;
    platform.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(platform.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(
      DefaultAssetBundle(bundle: bundle, child: RepaintBoundary(key: key, child: LivingApp(library: lib))),
    );
    final context = tester.element(find.byType(LivingSidebar));
    expect(MediaQuery.of(context).disableAnimations, isFalse);
    if (_export) {
      await tester.runAsync(() async {
        final covers = {
          for (final work in [...lib.films, ...lib.music]) work.image,
        };
        await Future.wait([
          precacheImage(const AssetImage('assets/common/images/logo.png'), context),
          for (final work in lib.films) precacheImage(heroProvider(work.image), context),
          for (final asset in covers) ...[
            precacheImage(AssetImage(asset), context),
            precacheImage(visualProvider(asset, width: 384), context),
            precacheImage(visualProvider(asset, width: 320), context),
          ],
        ]);
      });
    }
    await settle();
    expect(tab(), TvPage.home);
    expect(find.text('应用'), findsNothing);
    expect(find.text('Ghosten'), findsNothing);
    expect(find.text('设置'), findsNothing);
    expect(find.text('在线点播'), findsNothing);
    expect(tester.widget<LivingSidebar>(find.byType(LivingSidebar)).focused, isFalse);
    expect(find.text('辛特尔'), findsOneWidget);
    await capture('home');
    // Remote hold on the hero exposes secondary actions without starting playback.
    await tester.sendKeyDownEvent(_ok);
    await tester.pump(const Duration(milliseconds: 580));
    await tester.sendKeyUpEvent(_ok);
    await settle();
    expect(find.text('查看详情'), findsOneWidget);
    await back();
    await press(_up);
    expect(tab(), TvPage.home);

    await capture('sidebar');
    await press(_down);
    expect(tab(), TvPage.library);
    expect(find.descendant(of: find.byType(CinemaWall), matching: find.text('影视库')), findsOneWidget);
    expect(find.text('全部影片'), findsOneWidget);
    expect(find.text('管理片库'), findsNothing);
    expect(find.text('网盘'), findsNothing);
    expect(find.byType(Shelf), findsNothing);
    await press(_right);
    await capture('library');
    await press(_up);
    expect(find.text('全部'), findsOneWidget);
    expect(find.text('管理片库'), findsOneWidget);
    // Exercise the six-column wall through the same route used for the
    // release --shelf frame capture. This fixture contains no private files.
    await press(_right);
    await press(_right);
    await press(_down);
    expect(find.text('电影'), findsOneWidget);
    final first = find.byKey(ValueKey('cover-${lib.shelfWorks.first.id}'));
    expect(tester.getSize(first).aspectRatio, closeTo(2 / 3, .0001));
    await capture('library-films');
    await press(_up);
    await press(_left);
    await press(_left);
    await press(_down);
    expect(tester.getSize(first).aspectRatio, closeTo(16 / 9, .0001));
    await press(LogicalKeyboardKey.contextMenu);
    expect(find.textContaining('尚未绑定网盘'), findsOneWidget);
    await capture('cloud');
    await back();
    await press(_ok);
    expect(find.byType(CinemaDetail), findsOneWidget);
    await back();
    await back();
    expect(tab(), TvPage.library);
    expect(tester.widget<LivingSidebar>(find.byType(LivingSidebar)).focused, isTrue);
    await press(_up);
    expect(tab(), TvPage.home);
    await press(_right);
    await press(_down);
    expect(card(), 0);
    if (_export) {
      expect(find.byWidgetPredicate((w) => w is Image && w.image == heroProvider(lib.films[1].image)), findsOneWidget);
    }
    await capture('focus');
    await press(_left);
    expect(tester.widget<LivingSidebar>(find.byType(LivingSidebar)).focused, isTrue);
    await press(_right);
    expect(card(), 0);
    await press(_right);
    expect(card(), 1);
    await tester.sendKeyDownEvent(_ok);
    await tester.pump();
    expect(tester.widgetList<Shelf>(find.byType(Shelf)).singleWhere((s) => s.selected >= 0).pressed, isTrue);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.sendKeyUpEvent(_ok);
    await settle();
    expect(find.text('查看详情'), findsOneWidget);
    await capture('menu');
    await back();
    expect(card(), 1);
    await press(_ok);
    expect(
      find.descendant(
        of: find.byType(CinemaDetail),
        matching: find.byWidgetPredicate((w) => w is ActionPill && w.label == '收藏'),
      ),
      findsOneWidget,
    );
    await settle();
    expect(Focus.of(tester.element(find.text('播放正片'))).hasFocus, isTrue);
    if (_export) {
      final hero = find.descendant(of: find.byType(CinemaDetail), matching: find.byType(FeatureScene));
      expect(
        find.descendant(of: hero, matching: find.byType(RawImage)),
        findsOneWidget,
        reason: 'The bundled CinemaScope hero must survive the detail transition.',
      );
    }
    await capture('details');
    await press(_right);
    await press(_ok);
    expect(lib.saved(lib.films[2]), isTrue);
    await back();
    expect(card(), 1);
    await press(_right);
    expect(card(), 2);
    await lib.record(lib.films[0], const Duration(seconds: 12), const Duration(seconds: 32));
    await settle();
    await press(_down);
    expect(find.text('继续观看'), findsOneWidget);
    if (_export) {
      expect(find.byWidgetPredicate((w) => w is Image && w.image == heroProvider(lib.films[0].image)), findsOneWidget);
    }
    expect(card(), 0);
    await capture('continue');
    await press(_down);
    expect(find.text('随心听'), findsOneWidget);
    await press(_up);
    await press(_up);
    expect(card(), 2);
    await press(_up);
    await press(_up);
    for (int i = TvPage.adult.indexOf(TvPage.library); i < TvPage.adult.length; i++) {
      await press(_down);
      expect(tab(), TvPage.adult[i]);
      if (TvPage.panels.contains(TvPage.adult[i])) {
        expect(tester.widget<LivingSidebar>(find.byType(LivingSidebar)).focused, isTrue);
        await capture('panel-$i');
        await press(_right);
        expect(tester.widget<LivingSidebar>(find.byType(LivingSidebar)).focused, isFalse);
        await back();
        expect(tab(), TvPage.adult[i]);
        expect(tester.widget<LivingSidebar>(find.byType(LivingSidebar)).focused, isTrue);
      }
      if (TvPage.adult[i] == TvPage.mine) {
        await press(_right);
        await press(_right);
        expect(find.text('电荷'), findsOneWidget);
        expect(find.text('在线点播'), findsOneWidget);
        await press(_right);
        await press(_right);
        await press(_right);
        expect(find.text('添加账号，收录影片'), findsOneWidget);
        await press(_right);
        await press(_ok);
        expect(find.text('减少动态效果'), findsOneWidget);
        await capture('settings');
        for (var n = 0; n < 8; n++) {
          await press(_down);
        }
        await press(_ok);
        expect(lib.largeText, isTrue);
        await capture('large-text');
        await press(_down);
        await press(_ok);
        expect(lib.showLive, isFalse);
        await press(_ok);
        expect(lib.showLive, isTrue);
        await press(_up);
        await press(_ok);
        expect(lib.largeText, isFalse);
        for (var n = 0; n < 8; n++) {
          await press(_up);
        }
        await press(_ok);
        expect(LivingLibrary(await SharedPreferences.getInstance()).motion, isFalse);
        expect(MediaQuery.of(tester.element(find.text('减少动态效果'))).disableAnimations, isTrue);
        expect(find.text('已开启'), findsWidgets);
        await back();
        expect(tab(), TvPage.adult[i]);
        expect(find.text('设置'), findsOneWidget);
        await press(_up);
      }
    }
    for (int i = TvPage.adult.length - 1; i > 0; i--) {
      await press(_up);
    }
    expect(tab(), TvPage.search);
    await press(_right);
    await press(_ok);
    await tester.enterText(find.byType(EditableText), 'XTE');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle();
    expect(find.text('辛特尔'), findsOneWidget);
    expect(find.text('电荷'), findsNothing);
    expect(find.byKey(const ValueKey('search-hit-sintel')), findsOneWidget);
    await capture('search');
    await back();
    await back();
    await back();
    expect(tab(), TvPage.home);
    await tester.pumpWidget(const SizedBox.shrink());
    lib.dispose();
  });
}
