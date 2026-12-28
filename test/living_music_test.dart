import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/album.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/motion.dart';
import 'package:ghosten_player/pages_tv/living/music.dart';
import 'package:ghosten_player/pages_tv/living/music_library.dart';
import 'package:ghosten_player/pages_tv/living/tv_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Fixtures extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      key.startsWith('assets/living/') ? ByteData.sublistView(File(key).readAsBytesSync()) : rootBundle.load(key);
}

void main() {
  // Rebuild the bundled artwork from its painter. Convert the resulting PNGs
  // with ffmpeg -c:v libwebp -lossless 1 and store under assets/living/.
  if (const bool.fromEnvironment('EXPORT_ALBUM_ART')) {
    testWidgets('Export cover masters', (tester) async {
      tester.view.physicalSize = const Size.square(640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final key = GlobalKey();
      for (final (title, name) in [('晨雾', 'dawn'), ('环行', 'orbit'), ('雨后', 'rain')]) {
        await tester.pumpWidget(RepaintBoundary(key: key, child: AlbumArt(title: title)));
        await tester.runAsync(() async {
          final target = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await target.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          await File('build/album-$name.png').writeAsBytes(bytes!.buffer.asUint8List());
        });
      }
    });
    return;
  }
  const vault = MethodChannel('living/vault');
  const player = MethodChannel('com.ghosten.player/player');
  const ok = LogicalKeyboardKey.select;
  const right = LogicalKeyboardKey.arrowRight;
  const down = LogicalKeyboardKey.arrowDown;
  const up = LogicalKeyboardKey.arrowUp;
  const url = 'https://example.org/song?token=private';
  const lrc = '[00:00.10]晨雾\n[00:01.50]雨后';
  late LivingLibrary lib;
  String? stored;
  final methods = <String>[];

  test('Ordered, repeat-one, shuffle without duplicates and queue wrap', () {
    final ordered = MusicQueue(3, 1, MusicMode.ordered);
    expect(ordered.advance(), isTrue);
    expect(ordered.current, 2);
    expect(ordered.advance(), isFalse);
    expect(ordered.advance(skip: 1), isTrue);
    expect(ordered.current, 0);

    final single = MusicQueue(3, 0, MusicMode.repeat);
    expect(single.advance(), isTrue);
    expect(single.current, 0);
    single.advance(skip: -1);
    expect(single.current, 2);
    final loop = MusicQueue(3, 2, MusicMode.loop);
    expect(loop.advance(), isTrue);
    expect(loop.current, 0);
    final mixed = MusicQueue(3, 1, MusicMode.shuffled);
    final seen = {mixed.current};
    for (int i = 0; i < 2; i++) {
      mixed.advance();
      seen.add(mixed.current);
    }
    expect(seen, {0, 1, 2});
    expect(mixed.advance(), isTrue);
    expect(mixed.current, 1);
  });

  test('Changing shuffle or repeat preserves the playing item and queue indices', () {
    final order = MusicQueue(9, 5, MusicMode.ordered);
    order.selectMode(MusicMode.shuffled);
    expect(order.current, 5);
    expect(order.order, hasLength(9));
    final actual = order.order[7];
    order.advance(skip: 7 - order.cursor);
    expect(order.current, actual);
    order.selectMode(MusicMode.repeat);
    expect(order.current, actual);
    order.advance();
    expect(order.current, actual);
    expect(order.order, List.generate(9, (i) => i));
  });

  test('Direct audio links only, no embedded credentials', () {
    expect(isSongUrl(url), isTrue);
    expect(isSongUrl('http://192.168.1.1:8000/song.m4a'), isTrue);
    for (final bad in ['file:///tmp/a', 'http://', 'https://x:y@example.org', 'https://bad host', 'ftp://host']) {
      expect(isSongUrl(bad), isFalse);
    }
  });

  Future<void> open(WidgetTester tester, {int networkSongs = 0}) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    lib = LivingLibrary(await SharedPreferences.getInstance());
    stored = null;
    methods.clear();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'write') {
        final args = call.arguments as Map<Object?, Object?>;
        expect(args['key'], 'living.music.v1');
        stored = args['value']! as String;
      } else if (call.method == 'delete') {
        stored = null;
      } else if (call.method == 'read') {
        return stored;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(player, (call) async {
      methods.add(call.method);
      return call.method == 'canPip' ? false : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(vault, null);
      messenger.setMockMethodCallHandler(player, null);
    });
    if (networkSongs > 0) {
      await saveSongs([
        for (int i = 0; i < networkSongs; i++)
          MusicTrack(title: '家庭录音$i', asset: 'https://example.org/$i.m4a', artist: '家庭', album: '录音'),
      ]);
    }
    await tester.pumpWidget(
      DefaultAssetBundle(
        bundle: _Fixtures(),
        child: MaterialApp(
          shortcuts: {...WidgetsApp.defaultShortcuts, const SingleActivator(ok): const ActivateIntent()},
          home: MusicPage(library: lib),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  testWidgets('Queue press releases on navigation without playing or showing stale actions', (tester) async {
    await open(tester);
    final focus = find.byWidgetPredicate((w) => w is TvLift && w.focused);
    expect(focus, findsOneWidget);
    expect(find.textContaining('长按确定管理歌曲'), findsNothing);
    expect(find.byIcon(TvIcons.more_horiz), findsNothing);
    await tester.sendKeyDownEvent(ok);
    await tester.pump();
    expect(tester.widget<TvLift>(focus).pressed, isTrue);
    await press(tester, down);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.sendKeyUpEvent(ok);
    await tester.pumpAndSettle();
    expect(tester.widget<TvLift>(focus).pressed, isFalse);
    expect(find.text('编辑歌词'), findsNothing);
    expect(find.byType(ClipPlayer), findsNothing);
  });

  testWidgets('Fast key changes cap the cover blend at two layers and respect Reduce Motion', (tester) async {
    await open(tester);
    await tester.sendKeyEvent(down);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    expect(find.byType(AlbumArt), findsNWidgets(5));
    await tester.sendKeyEvent(down);
    await tester.pump();
    expect(find.byType(AlbumArt), findsNWidgets(5));
    await tester.pumpAndSettle();
    expect(find.byType(AlbumArt), findsNWidgets(4));
    await lib.toggleMotion();
    await tester.sendKeyEvent(up);
    await tester.pump();
    expect(find.byType(AlbumArt), findsNWidgets(4));
  });

  testWidgets('Queue scrolls through intermediate frames and jumps immediately with Reduce Motion', (tester) async {
    await open(tester, networkSongs: 50);
    double offset() => tester.widget<ListView>(find.byType(ListView)).controller!.offset;
    expect(find.text('家庭录音49'), findsNothing);
    for (var i = 0; i < 3; i++) {
      await press(tester, down);
    }
    expect(offset(), 0);
    await tester.sendKeyEvent(down);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(offset(), inExclusiveRange(0, 67));
    await tester.pumpAndSettle();
    expect(offset(), 67);
    await lib.toggleMotion();
    await tester.sendKeyEvent(down);
    await tester.pump();
    expect(offset(), 134);
  });

  testWidgets('Embedded music keeps header focus, returns to it and opens actions on hold', (tester) async {
    await open(tester);
    final panel = FocusNode();
    final header = FocusNode();
    addTearDown(header.dispose);
    addTearDown(panel.dispose);
    var active = false;
    var exits = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: PopScope<Object?>(
          canPop: false,
          child: StatefulBuilder(
            builder:
                (context, update) => Stack(
                  children: [
                    MusicPage(
                      library: lib,
                      panelFocus: panel,
                      active: active,
                      onHeader: () {
                        exits++;
                        update(() => active = false);
                        header.requestFocus();
                      },
                    ),
                    Focus(
                      focusNode: header,
                      autofocus: true,
                      onKeyEvent: (_, e) {
                        if (e is KeyDownEvent && e.logicalKey == down) {
                          update(() => active = true);
                          panel.requestFocus();
                          return KeyEventResult.handled;
                        }
                        return KeyEventResult.ignored;
                      },
                      child: const SizedBox.shrink(),
                    ),
                  ],
                ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(header.hasFocus, isTrue);
    expect(find.byType(AlbumArt), findsNWidgets(4));
    final art = tester.widgetList<Image>(find.descendant(of: find.byType(AlbumArt), matching: find.byType(Image)));
    expect(art.map((image) => image.image).toSet(), {for (final song in lib.music) AlbumArt.assetFor(song.title)});
    expect(AlbumArt.assetFor('家庭录音'), isNull);
    await press(tester, down);
    expect(panel.hasFocus, isTrue);
    await tester.sendKeyDownEvent(ok);
    await tester.pump(const Duration(milliseconds: 620));
    await tester.sendKeyUpEvent(ok);
    await tester.pumpAndSettle();
    expect(find.text('编辑歌词'), findsOneWidget);
    expect(find.byType(ClipPlayer), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(exits, 0);
    await press(tester, up);
    await press(tester, up);
    expect(header.hasFocus, isTrue);
    expect(exits, 1);
    await press(tester, down);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(exits, 2);
    expect(header.hasFocus, isTrue);
  });

  testWidgets('Remote details, local lyrics, disposal before next playback and auto stop', (tester) async {
    await open(tester);
    await press(tester, right);
    await press(tester, down);
    await press(tester, down);
    await press(tester, ok);
    await tester.enterText(find.byType(EditableText), lrc);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(await loadMusicLyrics(lib.music.first), lrc);
    await tester.sendKeyEvent(ok);
    await tester.pump();
    await tester.pump();
    ClipPlayer active() => tester.widget<ClipPlayer>(find.byType(ClipPlayer));
    expect(active().lyrics, lrc);
    expect(active().title, '晨雾');
    expect(find.byType(AlbumArt), findsOneWidget);
    expect(find.text('Morning Mist   ·   轻音乐'), findsOneWidget);
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      player.name,
      player.codec.encodeMethodCall(const MethodCall('position', 500)),
      null,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('雨后'), findsOneWidget);
    expect(find.text('晨雾'), findsNWidgets(2));
    await press(tester, down);
    expect(active().title, '晨雾');
    expect(find.text('队列'), findsOneWidget);
    expect(find.text('歌词'), findsOneWidget);
    await press(tester, ok);
    await press(tester, right);
    expect(active().title, '晨雾');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(active().title, '晨雾');
    await press(tester, right);
    expect(active().title, '环行');
    expect(methods, containsAllInOrder(['init', 'play', 'dispose', 'init', 'play']));
    active().onEnded!();
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(active().title, '雨后');
    active().onEnded!();
    await tester.pumpAndSettle();
    expect(find.byType(ClipPlayer), findsNothing);
    expect(find.text('播放队列'), findsOneWidget);
  });

  testWidgets('Network metadata stays in vault, album filter and removing the last network item', (tester) async {
    await open(tester);
    await press(tester, up);
    for (int i = 0; i < 4; i++) {
      await press(tester, right);
    }
    await press(tester, ok);
    final fields = find.byType(EditableText);
    await tester.enterText(fields.at(0), '雨声');
    await tester.enterText(fields.at(1), url);
    await tester.enterText(fields.at(2), '我的歌手');
    await tester.enterText(fields.at(3), '我的专辑');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect((await readSongs(lib.music)).last.asset, url);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    expect(find.textContaining('token='), findsNothing);
    await tester.tap(find.text('专辑'));
    await tester.pumpAndSettle();
    await press(tester, down);
    await press(tester, ok);
    expect(find.text('1 首'), findsOneWidget);
    expect(find.text('晨雾'), findsNothing);
    await press(tester, right);
    await tester.tap(find.text('移除歌曲'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除'));
    await tester.pumpAndSettle();
    expect(stored, isNull);
    expect(find.text('3 首'), findsOneWidget);
    expect(find.text('雨声'), findsNothing);
  });
}
