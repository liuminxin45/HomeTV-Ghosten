import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/vod.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _series = '''
行星
海报 https://example.org/poster.png
地球 https://example.org/earth.mp4?token=abc
火星 https://example.org/mars.m3u8
木星 https://example.org/jupiter.mp4
''';

void main() {
  test('parse film, optional poster and series with signed links, reject bad input', () {
    final film = parseVod('开放电影 https://example.org/movie.mp4');
    expect(film.series, isFalse);
    expect(film.name, '开放电影');
    final series = parseVod(_series);
    expect(series.poster, 'https://example.org/poster.png');
    expect(series.episodes.first.url, 'https://example.org/earth.mp4?token=abc');
    expect(series.episodes.last.name, '木星');
    expect(parseVod('影片\nhttps://example.org/a\nhttps://example.org/b').episodes.last.name, '第 2 集');
    for (final text in [
      '电影 http://example.org/file',
      '电影 https://user:pwd@example.org/file',
      '电影 file:///tmp/file',
      '电影 https://example.org/file\nhttps://example.org/file',
    ]) {
      expect(() => parseVod(text), throwsFormatException);
    }
  });

  const vault = MethodChannel('living/vault');
  const player = MethodChannel('com.ghosten.player/player');
  final memory = <String, String>{};
  final calls = <MethodCall>[];

  Future<void> setup(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    memory.clear();
    calls.clear();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return memory[call.arguments];
      if (call.method == 'delete') {
        memory.remove(call.arguments);
      } else {
        final args = call.arguments as Map<Object?, Object?>;
        memory[args['key']! as String] = args['value']! as String;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(player, (call) async {
      calls.add(call);
      return call.method == 'canPip' ? false : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(vault, null);
      messenger.setMockMethodCallHandler(player, null);
    });
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> open(WidgetTester tester, String name) async {
    await tester.pumpWidget(
      MaterialApp(
        shortcuts: {
          ...WidgetsApp.defaultShortcuts,
          const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
        },
        theme: ThemeData.dark(),
        home: VodPage(member: name),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pump();
    await tester.pump();
    await tester.pump();
  }

  const ok = LogicalKeyboardKey.select;
  const right = LogicalKeyboardKey.arrowRight;
  const left = LogicalKeyboardKey.arrowLeft;
  const down = LogicalKeyboardKey.arrowDown;
  const up = LogicalKeyboardKey.arrowUp;

  Future<void> pick(WidgetTester t, LogicalKeyboardKey direction) async {
    final original = t.widget<ClipPlayer>(find.byType(ClipPlayer)).asset;
    await press(t, down);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('playback-browser')), findsOneWidget);
    await press(t, direction);
    await t.pumpAndSettle();
    expect(t.widget<ClipPlayer>(find.byType(ClipPlayer)).asset, original);
    await press(t, ok);
    await t.pumpAndSettle();
  }

  testWidgets('manual entry, private member list, toggle autoplay and confirm removal', (tester) async {
    await setup(tester);
    await open(tester, '家庭');
    await press(tester, ok);
    await tester.pumpAndSettle();
    expect(find.text('手机扫码'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '云海 https://example.org/video.mp4');
    await press(tester, down);
    await press(tester, ok);
    await tester.pumpAndSettle();
    expect(find.text('云海'), findsWidgets);
    expect(find.textContaining('https://'), findsNothing);
    await press(tester, left);
    await press(tester, right);
    await press(tester, ok);
    expect(find.text('连播已关'), findsOneWidget);
    await open(tester, '家人');
    expect(find.text('云海'), findsNothing);
    await open(tester, '家庭');
    expect(find.text('连播已关'), findsOneWidget);
    await press(tester, left);
    await press(tester, right);
    await press(tester, right);
    await press(tester, ok);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认移除'));
    await tester.pumpAndSettle();
    expect(find.text('云海'), findsNothing);
    expect(memory.values.join(), isNot(contains('https://')));
  });

  test('earlier lists default to no skips and preserve partial progress', () {
    final title = VodTitle.fromJson({
      'name': '历史片单',
      'last': 0,
      'episodes': [
        ['第一集', 'https://example.org/one', 3000, 90000],
        ['第二集', 'https://example.org/two', 0, 2000],
      ],
    });
    expect(title.introSeconds, 0);
    expect(title.endingSeconds, 0);
    title.introSeconds = 15;
    expect(title.startFor(0), const Duration(seconds: 3));
    expect(title.startFor(1), Duration.zero);
  });

  testWidgets('series skip options persist independently and stop at the final episode', (tester) async {
    await setup(tester);
    final db = VodLibrary('家庭');
    final series = parseVod(_series.replaceAll('海报 https://example.org/poster.png', ''));
    series.episodes[1]
      ..position = 3000
      ..duration = 90000;
    db.titles.addAll([series, parseVod('另一部剧\nhttps://example.org/4.mp4\nhttps://example.org/5.mp4')]);
    await db.save();
    await open(tester, '家庭');
    for (final key in [left, right, right, ok]) {
      await press(tester, key);
    }
    await tester.pumpAndSettle();
    expect(find.text('关闭'), findsNWidgets(2));
    for (final key in [right, right, down, right, ok]) {
      await press(tester, key);
    }
    await tester.pumpAndSettle();
    await db.load();
    expect(db.titles.first.introSeconds, 10);
    expect(db.titles.first.endingSeconds, 5);
    expect(db.titles.last.introSeconds, 0);
    expect(db.titles.last.endingSeconds, 0);
    await press(tester, ok);
    ClipPlayer current() => tester.widget<ClipPlayer>(find.byType(ClipPlayer));
    expect(current().start, const Duration(seconds: 10));
    expect(current().skipEnding, const Duration(seconds: 5));
    await pick(tester, right);
    expect(current().start, const Duration(seconds: 3));
    await pick(tester, right);
    expect(current().skipEnding, Duration.zero);
    expect(current().onEnded, isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await press(tester, left);
    await press(tester, right);
    await press(tester, ok);
    await press(tester, ok);
    await press(tester, up);
    expect(current().onEnded, isNull);
    await pick(tester, left);
    expect(current().onEnded, isNull);
    expect(current().skipEnding, Duration.zero);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets('Subscription management can open the full synopsis without starting playback', (tester) async {
    await setup(tester);
    final db = VodLibrary('家庭');
    final text = '长篇作品简介。' * 130;
    db.titles.add(
      VodTitle(
        '关于春天',
        [VodEpisode('正片', 'https://example.org/a.mp4')],
        id: 'test:spring',
        description: text,
        category: '电影',
      ),
    );
    await db.save();
    await open(tester, '家庭');
    expect(find.text('简介'), findsOneWidget);
    for (final k in [left, right, right, right, ok]) {
      await press(tester, k);
    }
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(Dialog), matching: find.text(text)), findsOneWidget);
    expect(find.byType(ClipPlayer), findsNothing);
    await press(tester, ok);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
  });
  testWidgets('episode resume and automatic advance release the old player before switching', (tester) async {
    await setup(tester);
    final db = VodLibrary('家庭');
    final series = parseVod(_series.replaceAll('海报 https://example.org/poster.png', ''));
    series.episodes[1]
      ..position = 12000
      ..duration = 90000;
    db.titles.add(series);
    await db.save();
    await open(tester, '家庭');
    await press(tester, right);
    await press(tester, down);
    await press(tester, ok);
    ClipPlayer current() => tester.widget<ClipPlayer>(find.byType(ClipPlayer));
    expect(current().start, const Duration(seconds: 12));
    expect(current().asset, series.episodes[1].url);
    await press(tester, up);
    expect(current().asset, series.episodes[1].url);
    await pick(tester, left);
    expect(current().asset, series.episodes.first.url);
    Future<void> send(String method, Object value) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        player.name,
        player.codec.encodeMethodCall(MethodCall(method, value)),
        null,
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();
      await tester.pump();
    }

    await send('duration', 30000);
    await send('updateStatus', 'ended');
    expect(current().asset, series.episodes[1].url);
    expect(
      calls.map((c) => c.method),
      containsAllInOrder(['init', 'play', 'dispose', 'init', 'play', 'dispose', 'init', 'play']),
    );
    await send('duration', 90000);
    await send('position', 19000);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final saved = VodLibrary('家庭');
    await saved.load();
    expect(saved.titles.single.last, 1);
    expect(saved.titles.single.episodes.first.watched, isTrue);
    expect(saved.titles.single.episodes[1].position, 19000);
    await press(tester, left); // Episodes to titles.
    await press(tester, left); // Titles to toolbar.
    await press(tester, right);
    await press(tester, ok);
    expect(find.text('连播已关'), findsOneWidget);
    await press(tester, ok);
    expect(current().onEnded, isNull);
    expect(current().start, const Duration(seconds: 19));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });
}
