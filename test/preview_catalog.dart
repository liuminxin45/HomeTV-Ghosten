// flutter test --no-pub --flavor living test/preview_catalog.dart
// Run against in-memory vault fixtures, never the family's private library.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_living.dart';
import 'package:ghosten_player/pages_tv/living/art.dart';
import 'package:ghosten_player/pages_tv/living/cloud_dav.dart';
import 'package:ghosten_player/pages_tv/living/cloud_library.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/sidebar.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadLivingFonts();
    final icons = File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
    );
    await (FontLoader('MaterialIcons')..addFont(icons.readAsBytes().then((data) => ByteData.sublistView(data)))).load();
  });
  testWidgets('Render the catalog with a public feed and a synthetic offline library', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    final memory = <String, String>{};
    const vault = MethodChannel('living/vault');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return memory[call.arguments];
      if (call.method == 'contains') return memory.containsKey(call.arguments);
      if (call.method == 'write') {
        final args = call.arguments as Map<Object?, Object?>;
        memory[args['key']! as String] = args['value']! as String;
      }
      return null;
    });
    final vod = VodLibrary(lib.member);
    vod.sources.add(await VodSource.cinema());
    await vod.saveSources();
    final key = GlobalKey();
    final folder = Directory('build/preview230/catalog')..createSync(recursive: true);
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 380));
      await tester.pump();
      expect(tester.takeException(), isNull);
    }

    Future<void> keys(String path) async {
      for (final token in path.split('')) {
        if (token == 'b') {
          await tester.binding.handlePopRoute();
        } else {
          await tester.sendKeyEvent(switch (token) {
            'r' => LogicalKeyboardKey.arrowRight,
            'd' => LogicalKeyboardKey.arrowDown,
            'u' => LogicalKeyboardKey.arrowUp,
            'l' => LogicalKeyboardKey.arrowLeft,
            _ => LogicalKeyboardKey.select,
          });
        }
        await settle();
      }
    }

    Future<void> shot(String name) async {
      await settle();
      await tester.runAsync(() async {
        final target = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await target.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('${folder.path}/$name.png').writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
    }

    await tester.pumpWidget(RepaintBoundary(key: key, child: LivingApp(library: lib)));
    final context = tester.element(find.byType(LivingSidebar));
    await tester.runAsync(() async {
      await precacheImage(const AssetImage('assets/common/images/logo.png'), context);
      for (final name in {...lib.films.map((e) => e.image), ...vod.online.map((e) => e.poster!)}) {
        await precacheImage(heroProvider(name), context);
        await precacheImage(ResizeImage(AssetImage(name), width: 384), context);
      }
    });
    await shot('home');
    await keys('lddddrrrro');
    await shot('vod');
    await keys('rr');
    await shot('routes');
    await keys('bbro');
    await shot('cloud');
    await keys('ddddo');
    await shot('connect');
    await keys('bb');
    final files = <CloudEntry>[
      for (final name in ['云海', '夜航', '天际线', '山水之间', '捕风者', '春', '海岸线', '深空远行', '漫游北国', '追光', '风起'])
        CloudEntry('电影/$name.1080p.mkv'),
      for (int s = 1; s < 3; s++)
        for (int i = 1; i <= 6; i++) CloudEntry('剧集/一路向北/S0$s/一路向北.S0${s}E0$i.mp4'),
    ];
    final cloud = CloudLibrary(CloudAccount('https://example.org/films', 'test', 'fixture'), files);
    await cloud.save();
    await keys('o');
    await shot('wall');
    await keys('o');
    await shot('detail');
    await tester.pumpWidget(const SizedBox.shrink());
    lib.dispose();
  });
}
