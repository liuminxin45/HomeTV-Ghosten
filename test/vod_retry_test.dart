import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/vod.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/vod_quality.dart';
import 'package:ghosten_player/pages_tv/living/vod_retry.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _primary = 'https://example.org/a.mp4';
const _backup = 'https://example.org/b.mp4';

void main() {
  test('failover wraps once, deduplicates by URL and delays committing the preference', () {
    final part = VodEpisode(
      '正片',
      _primary,
      route: 1,
      alternatives: const [VodRoute('备用一', _backup), VodRoute('备用二', _backup)],
    );
    final plan = VodRetry(part);
    expect(plan.current.url, _backup);
    expect(plan.advance(transient: true), isTrue);
    expect(plan.current.url, _primary);
    expect(part.url, _backup);
    plan.confirm();
    expect(part.url, _primary);
    expect(plan.advance(transient: true), isFalse);
    expect(plan.advance(transient: false), isFalse);
    expect(VodRetry(part).current.url, _primary);
  });

  test('manual lock and single routes retry at most once for transient failures', () {
    for (final item in [
      VodEpisode('正片', _primary),
      VodEpisode('正片', _primary, route: 1, pinned: true, alternatives: const [VodRoute('备用', _backup)]),
    ]) {
      final locked = VodRetry(item);
      expect(locked.advance(transient: true), isTrue);
      expect(locked.current.url, item.url);
      expect(locked.advance(transient: true), isFalse);
      expect(VodRetry(item).advance(transient: false), isFalse);
    }
  });

  const player = MethodChannel('com.ghosten.player/player');
  const vault = MethodChannel('living/vault');
  const ok = LogicalKeyboardKey.select;
  const right = LogicalKeyboardKey.arrowRight;
  const down = LogicalKeyboardKey.arrowDown;
  final calls = <MethodCall>[];
  final memory = <String, String>{};

  Future<void> frames(WidgetTester tester, [Duration delay = Duration.zero]) async {
    await tester.pump(delay);
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await frames(tester);
    await frames(tester, const Duration(milliseconds: 320));
  }

  Future<void> event(WidgetTester tester, String method, Object value, {bool flush = true}) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      player.name,
      player.codec.encodeMethodCall(MethodCall(method, value)),
      null,
    );
    if (flush) await frames(tester);
  }

  Future<void> open(WidgetTester tester, {bool pinned = false, Future<void> Function(VodTitle, int)? onCinema}) async {
    VodQuality.shared.clear();
    SharedPreferences.setMockInitialValues({});
    memory.clear();
    calls.clear();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return memory[call.arguments];
      if (call.method == 'write') {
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
    final source = VodSource.parse(
      '{"titles":[{"id":"film","name":"影片","url":"$_primary","alternatives":[{"name":"备用","url":"$_backup"}]}]}',
      address: 'https://example.org/feed',
      id: 'source',
    );
    source.titles.single.episodes.single
      ..position = 12000
      ..duration = 120000
      ..pinned = pinned;
    final db = VodLibrary('家庭')..sources.add(source);
    await db.saveSources();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        shortcuts: {...WidgetsApp.defaultShortcuts, const SingleActivator(ok): const ActivateIntent()},
        home: VodPage(member: '家庭', initialId: 'source:film', playNow: true, onCinema: onCinema),
      ),
    );
    await frames(tester);
    if (onCinema == null) expect(tester.widget<ClipPlayer>(find.byType(ClipPlayer)).asset, _primary);
  }

  testWidgets('subscription delegates to the living player and reloads the new bookmark before replay', (tester) async {
    final positions = <int>[];
    await open(
      tester,
      pinned: true,
      onCinema: (title, i) async {
        final selected = title.episodes[i];
        expect(selected.pinned, isTrue);
        expect(selected.routes, hasLength(2));
        positions.add(selected.position);
        final db = VodLibrary('家庭');
        await db.loadSources();
        db.sources.single.titles.single.episodes.single.position = 54000;
        await db.saveSources();
      },
    );
    await tester.pumpAndSettle();
    expect(positions, [12000]);
    await press(tester, ok);
    await tester.pumpAndSettle();
    expect(positions, [12000, 54000]);
    expect(find.byType(ClipPlayer), findsNothing);
    expect(calls.where((c) => c.method == 'setSource'), isEmpty);
  });

  Future<VodEpisode> read() async => (await VodLibrary.publicTitles('家庭')).single.episodes.single;
  List<Object?> sources() => [
    for (final call in calls)
      if (call.method == 'setSource') call.arguments,
  ];

  testWidgets('fail during playback resumes at last position, then records a proven alternate', (tester) async {
    await open(tester);
    await event(tester, 'duration', 120000);
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'position', 12550);
    await event(tester, 'position', 34900);
    await event(tester, 'updateStatus', 'buffering');
    await event(tester, 'position', 0);
    await event(tester, 'fatalError', '403 secret', flush: false);
    await event(tester, 'updateStatus', 'error');
    expect(sources(), hasLength(2));
    expect(sources().last, containsPair('url', _backup));
    expect(sources().last, containsPair('start', 34900));
    expect(find.textContaining('secret'), findsNothing);
    expect(calls.map((c) => c.method), containsAllInOrder(['play', 'dispose', 'init', 'play']));
    expect((await read()).url, _primary);
    await event(tester, 'duration', 120000);
    await event(tester, 'position', 34900);
    await event(tester, 'updateStatus', 'playing');
    expect((await read()).url, _primary);
    await event(tester, 'position', 35900);
    expect((await read()).url, _backup);
    expect((await read()).pinned, isFalse);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect((await read()).position, 35900);
  });

  testWidgets('buffering loops time out once per URL and failed attempts cannot erase progress', (tester) async {
    await open(tester);
    await event(tester, 'duration', 120000);
    await frames(tester, const Duration(seconds: 7));
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'updateStatus', 'buffering');
    await frames(tester, const Duration(seconds: 4));
    expect(sources().last, containsPair('url', _backup));
    await frames(tester, const Duration(seconds: 17));
    await frames(tester, const Duration(minutes: 1));
    expect(sources(), hasLength(2));
    expect(find.textContaining('重试'), findsOneWidget);
    expect((await read()).position, 12000);
    expect((await read()).url, _primary);
    await press(tester, ok);
    expect(sources(), hasLength(3));
    expect(sources().last, containsPair('start', 12000));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets('pinned line will not switch until chosen by remote, even on failure', (tester) async {
    await open(tester, pinned: true);
    await event(tester, 'fatalError', 'timeout');
    expect(sources().last, containsPair('url', _primary));
    await event(tester, 'fatalError', 'timeout');
    expect(sources(), hasLength(2));
    expect(find.textContaining('换个版本'), findsOneWidget);
    await press(tester, right);
    await press(tester, ok);
    await press(tester, down);
    await press(tester, ok);
    expect(sources().last, containsPair('url', _backup));
    expect((await read()).pinned, isTrue);
    expect((await read()).url, _backup);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets('pausing and browsing route settings cannot trigger the stall watchdog', (tester) async {
    await open(tester, pinned: true);
    await event(tester, 'duration', 120000);
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'position', 45800);
    await press(tester, ok);
    await event(tester, 'updateStatus', 'paused');
    await frames(tester, const Duration(seconds: 50));
    await press(tester, down);
    expect(find.text('播放选项'), findsOneWidget);
    await press(tester, ok);
    expect(find.text('播放线路'), findsOneWidget);
    await frames(tester, const Duration(seconds: 50));
    expect(sources(), hasLength(1));
    await press(tester, down);
    await press(tester, down);
    await press(tester, ok);
    expect((await read()).pinned, isFalse);
    expect(sources().last, containsPair('start', 45800));
    expect(tester.widget<ClipPlayer>(find.byType(ClipPlayer)).initiallyPaused, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });
}
