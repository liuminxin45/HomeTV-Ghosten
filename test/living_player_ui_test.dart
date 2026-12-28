import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_living.dart';
import 'package:ghosten_player/pages_tv/living/activity.dart';
import 'package:ghosten_player/pages_tv/living/art.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/playback_stage.dart';
import 'package:ghosten_player/pages_tv/living/tv_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _export = bool.fromEnvironment('EXPORT_TV');
const _image = 'assets/living/hero-sintel.webp';

void main() {
  setUpAll(() async {
    if (!_export) return;
    await loadLivingFonts();
    final root = Platform.environment['FLUTTER_ROOT'];
    final icons = File('$root/bin/cache/artifacts/material_fonts/materialicons-regular.otf');
    await (FontLoader('MaterialIcons')
      ..addFont(icons.readAsBytes().then((bytes) => ByteData.sublistView(bytes)))).load();
  });
  Future<void> save(WidgetTester t, GlobalKey key, String id) async {
    if (!_export) return;
    await t.runAsync(() async {
      final render = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const folder = String.fromEnvironment('TV_PREVIEW_DIR', defaultValue: 'build/preview2911');
      await Directory(folder).create(recursive: true);
      await File('$folder/$id.png').writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  testWidgets('short rebuffer, sustained wait and reduced motion do not flash or keep ticking', (t) async {
    await t.pumpWidget(const MaterialApp(home: PlaybackBuffer()));
    await t.pump(const Duration(milliseconds: 419));
    expect(find.byType(TvActivity), findsNothing);
    await t.pump(const Duration(milliseconds: 1));
    expect(find.byType(TvActivity), findsOneWidget);
    await t.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: PlaybackStage(title: '无障碍样片', switching: true),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('正在恢复播放'), findsOneWidget);
    expect(find.byType(TvActivity), findsNothing);
    expect(t.binding.transientCallbackCount, 0);
  });
  testWidgets('continuity through preparation, recovery and pause', (t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    const player = MethodChannel('com.ghosten.player/player');
    final bus = t.binding.defaultBinaryMessenger;
    bus.setMockMethodCallHandler(player, (call) async => call.method == 'canPip' ? false : null);
    addTearDown(() => bus.setMockMethodCallHandler(player, null));
    Future<void> event(String name, Object value) async {
      await bus.handlePlatformMessage(player.name, player.codec.encodeMethodCall(MethodCall(name, value)), null);
      await t.pump();
    }

    final key = GlobalKey();
    Widget screen(Widget child) =>
        MaterialApp(home: RepaintBoundary(key: key, child: ColoredBox(color: Colors.black, child: child)));
    await t.pumpWidget(screen(const SizedBox.expand()));
    if (_export) {
      await t.runAsync(() => precacheImage(visualProvider(_image, width: 1920), key.currentContext!));
    }
    await t.pumpWidget(screen(const PlaybackStage(title: '辛特尔', episode: '第 1 集', art: _image)));
    await t.pump(const Duration(milliseconds: 430));
    await t.pump();
    expect(find.byType(TvActivity), findsOneWidget);
    expect(find.textContaining('重试'), findsNothing);
    expect(find.textContaining('菜单'), findsNothing);
    expect(find.byType(Image), _export ? findsOneWidget : findsNothing);
    await save(t, key, 'waiting');
    await t.pumpWidget(
      screen(
        PlaybackStage(
          title: '辛特尔',
          episode: '第 1 集',
          art: _image,
          failure: '暂时无法播放',
          actions: [(label: '重试', run: () {}), (label: '换个版本', run: () {})],
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byType(TvActivity), findsNothing);
    expect(find.textContaining('重试'), findsOneWidget);
    await save(t, key, 'failure');
    await t.pumpWidget(
      screen(
        Stack(
          fit: StackFit.expand,
          children: [
            if (_export) Image(image: visualProvider(_image, width: 1920), fit: BoxFit.cover),
            ClipPlayer(
              asset: 'assets/living/sintel.mp4',
              title: '辛特尔  ·  第 1 集',
              start: Duration.zero,
              onProgress: (_, _) {},
              onRetry: () {},
            ),
          ],
        ),
      ),
    );
    await t.pump();
    await event('duration', 3220000);
    await event('position', 724000);
    await event('updateStatus', 'playing');
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await event('updateStatus', 'paused');
    await t.pump(const Duration(milliseconds: 450));
    await t.pump();
    expect(find.byIcon(TvIcons.play_arrow_rounded), findsOneWidget);
    expect(find.byIcon(TvIcons.more_horiz_rounded), findsNothing);
    expect(find.text('已暂停'), findsNothing);
    await save(t, key, 'pause');
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump();
    expect(t.takeException(), isNull);
  });
}
