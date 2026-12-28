import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_living.dart';
import 'package:ghosten_player/pages_tv/living/art.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart' show showPlaybackMenu;
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/motion.dart';
import 'package:ghosten_player/pages_tv/living/playback_browser.dart';
import 'package:ghosten_player/pages_tv/living/playback_stage.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/voice_overlay.dart';
import 'package:ghosten_player/pages_tv/living/voice_session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadLivingFonts();
    final icons = File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
    );
    await (FontLoader('MaterialIcons')..addFont(icons.readAsBytes().then((data) => ByteData.sublistView(data)))).load();
  });
  testWidgets('Playback controls at TV size, including boundary and revoked-owner states', (t) async {
    t.view.devicePixelRatio = 2;
    t.view.physicalSize = const Size(1920, 1080);
    addTearDown(t.view.reset);
    const back = 'assets/living/hero-spring.webp';
    final key = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData.dark(),
          home: const ColoredBox(
            key: ValueKey('screen'),
            color: Color(0xff141824),
            child: Image(image: AssetImage(back), fit: BoxFit.cover),
          ),
        ),
      ),
    );
    final context = t.element(find.byKey(const ValueKey('screen')));
    await t.runAsync(() async {
      for (final file in [
        back,
        'assets/living/album-dawn.webp',
        'assets/living/album-orbit.webp',
        'assets/living/album-rain.webp',
      ]) {
        await precacheImage(AssetImage(file), context);
      }
    });
    await t.pumpAndSettle();
    Future<void> save(String name) async {
      await t.pumpAndSettle();
      await t.runAsync(() async {
        final scene = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await scene.toImage(pixelRatio: 2);
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          const folder = String.fromEnvironment('TV_PREVIEW_DIR', defaultValue: 'build/preview330');
          await Directory(folder).create(recursive: true);
          await File('$folder/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });
    }

    Future<void> press(LogicalKeyboardKey button) async {
      await t.sendKeyEvent(button);
      await t.pumpAndSettle();
    }

    var valid = true;
    final show = showPlaybackBrowser(
      context,
      PlaybackList(2, [for (int i = 1; i <= 76; i++) '第 $i 集'], progress: const [1, 1, .48]),
      valid: () => valid,
    );
    await save('episodes');
    await press(LogicalKeyboardKey.arrowUp);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.arrowRight);
    await save('jump');
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.select);
    expect((await show)?.index, 21);
    final boundary = showPlaybackBrowser(
      context,
      PlaybackList(21, [for (int i = 1; i <= 76; i++) '第 $i 集']),
      valid: () => valid,
    );
    await t.pumpAndSettle();
    await press(LogicalKeyboardKey.arrowUp);
    for (int i = 0; i < 9; i++) {
      await press(LogicalKeyboardKey.arrowRight);
    }
    await press(LogicalKeyboardKey.arrowDown);
    for (int i = 0; i < 8; i++) {
      await press(LogicalKeyboardKey.arrowRight);
    }
    await press(LogicalKeyboardKey.select);
    expect((await boundary)?.index, 75);
    final subs = showPlaybackMenu(
      context,
      title: '字幕',
      initial: 0,
      rows: const [(label: '简体中文', current: true), (label: 'English', current: false), (label: '关闭字幕', current: false)],
    );
    await t.pumpAndSettle();
    await press(LogicalKeyboardKey.arrowDown);
    await save('subtitles');
    await press(LogicalKeyboardKey.select);
    expect(await subs, 1);
    final music = showPlaybackBrowser(
      context,
      const PlaybackList(1, ['晨雾', '环行', '雨后'], audio: true),
      valid: () => valid,
      info: '轻音乐',
      lines: const {1500: '示例歌词'},
    );
    await t.pumpAndSettle();
    await press(LogicalKeyboardKey.arrowUp);
    await save('queue');
    expect(t.getCenter(find.byKey(const ValueKey('queue-item-1'))).dx, closeTo(480, 1));
    valid = false;
    await t.pump(const Duration(milliseconds: 600));
    await t.pumpAndSettle();
    expect(await music, isNull);
    expect(find.byKey(const ValueKey('playback-browser')), findsNothing);

    Future<void> preview(Widget content, String name) async {
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData.dark(),
            home: Material(
              child: Stack(
                fit: StackFit.expand,
                children: [const Image(image: AssetImage(back), fit: BoxFit.cover), content],
              ),
            ),
          ),
        ),
      );
      await save(name);
      expect(t.takeException(), isNull);
    }

    final demo =
        VoiceSession('demo', () => true, (_, _) {}, (_, _) async => {}, (_) {})
          ..screenContext = true
          ..stage.value = VoiceStage.listening
          ..caption.value = '接着昨天的看'
          ..level.value = .65;
    VoiceOverlay overlay({String message = '', bool listening = true, List<Work> choices = const []}) => VoiceOverlay(
      mic: listening ? demo : null,
      heading: '',
      message: message,
      items: choices,
      cursor: 0,
      itemBuilder:
          (i) => SizedBox(
            width: 164,
            height: 92,
            child: TvLift(
              focused: i == 0,
              motion: false,
              radius: 10,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: WideTileArt(choices[i], showFallbackTitle: true),
              ),
            ),
          ),
    );
    await preview(overlay(), 'voice');
    demo.stage.value = VoiceStage.thinking;
    demo.level.value = 0;
    await preview(overlay(), 'voice-thinking');
    demo.stage.value = VoiceStage.answering;
    demo.level.value = .85;
    demo.caption.value = '已经找到，接着上次的位置播放。';
    await preview(overlay(), 'voice-answering');
    demo.stage.value = VoiceStage.listening;
    demo.level.value = .65;
    demo.caption.value = '接着昨天的看';
    await preview(overlay(message: '麦克风权限未开启', listening: false), 'voice-denied');
    await preview(overlay(message: '已取消', listening: false), 'interrupted');
    final title = Work.result(VodTitle('甄嬛传', [VodEpisode('第 22 集', 'fixture')], id: 'one'));
    final long = Work.result(VodTitle('远方来信与藏在高山深处的秘密', [VodEpisode('正片', 'fixture')], id: 'two'));
    await preview(overlay(choices: [title, long], message: '想接着看哪一部？'), 'voice-choice');
    await preview(
      Padding(
        padding: const EdgeInsets.only(left: 40),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [TitleBlock(title), const SizedBox(height: 24), TitleBlock(long)],
          ),
        ),
      ),
      'typography',
    );
    await preview(
      PlaybackStage(
        title: '春',
        episode: '第 1 集',
        failure: '网络暂不可用',
        actions: [(label: '重试', run: () {}), (label: '换个版本', run: () {})],
        selected: 1,
      ),
      'disconnect',
    );
    await t.pumpWidget(const SizedBox());
    demo.caption.dispose();
    demo.level.dispose();
  });
}
