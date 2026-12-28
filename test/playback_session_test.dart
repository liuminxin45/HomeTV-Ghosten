import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/tv_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const player = MethodChannel('com.ghosten.player/player');
  const preview = MethodChannel('living/preview');
  final calls = <MethodCall>[];
  final frames = <MethodCall>[];
  final saved = <Duration>[];
  int ended = 0;
  int cancel = 0;
  const ok = LogicalKeyboardKey.select;
  const right = LogicalKeyboardKey.arrowRight;
  const left = LogicalKeyboardKey.arrowLeft;
  const down = LogicalKeyboardKey.arrowDown;

  Future<void> event(WidgetTester tester, String name, Object value) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      player.name,
      player.codec.encodeMethodCall(MethodCall(name, value)),
      null,
    );
    await tester.pump();
  }

  Future<void> open(
    WidgetTester tester, {
    String asset = 'assets/living/sintel.mp4',
    Completer<Uint8List?>? block,
    bool rejectFirstSeek = false,
    ValueChanged<int>? channel,
    String? lyrics,
    Completer<void>? source,
    Completer<void>? pause,
    bool Function()? active,
  }) async {
    calls.clear();
    frames.clear();
    saved.clear();
    ended = cancel = 0;
    SharedPreferences.setMockInitialValues({});
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(player, (call) async {
      calls.add(call);
      if (call.method == 'seekTo' && rejectFirstSeek) {
        rejectFirstSeek = false;
        throw PlatformException(code: 'rejected');
      }
      if (call.method == 'setSource') await source?.future;
      if (call.method == 'pause') await pause?.future;
      return call.method == 'canPip' ? false : null;
    });
    messenger.setMockMethodCallHandler(preview, (call) async {
      frames.add(call);
      return call.method == 'frame' ? block?.future : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(player, null);
      messenger.setMockMethodCallHandler(preview, null);
      tester.view.reset();
    });
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: nav, home: const Text('home')));
    unawaited(
      nav.currentState!.push<void>(
        PageRouteBuilder<void>(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder:
              (_, _, _) => ClipPlayer(
                asset: asset,
                onChannel: channel,
                lyrics: lyrics,
                sessionActive: active,
                title: '测试',
                start: Duration.zero,
                onProgress: (position, total) => saved.add(position),
                skipEnding: const Duration(seconds: 10),
                onEnded: () => ended++,
                nextTitle: '第 2 集',
                onCancelNext: () => cancel++,
                synopsis: '片段介绍',
              ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    await event(tester, 'duration', 120000);
    await event(tester, 'position', 20000);
    await event(tester, 'updateStatus', 'playing');
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }

  testWidgets('Music left restarts, timeline directions seek, right skips, lyric lines are selectable', (t) async {
    final skips = <int>[];
    await open(t, asset: 'assets/living/dawn.m4a', channel: skips.add, lyrics: '[00:12.00]开场\n[00:24.50]第二句');
    final seeks = calls.where((c) => c.method == 'seekTo').map((c) => c.arguments);
    await press(t, left);
    expect(seeks, [0]);
    await press(t, LogicalKeyboardKey.arrowUp);
    await press(t, right);
    expect(seeks, [0, 25000]);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await press(t, right);
    expect(skips, [1]);
    await press(t, down);
    await press(t, right);
    await press(t, ok);
    await press(t, down);
    await press(t, ok);
    expect(seeks.last, 24500);
    expect(skips, [1]);
    await close(t);
  });

  testWidgets('A slow native pause followed immediately by Play honors the final key exactly once', (t) async {
    final gate = Completer<void>();
    await open(t, pause: gate);
    calls.clear();
    await press(t, LogicalKeyboardKey.mediaPause);
    await press(t, LogicalKeyboardKey.mediaPlay);
    await event(t, 'updateStatus', 'paused');
    gate.complete();
    await t.pumpAndSettle();
    expect(calls.where((c) => c.method == 'play'), hasLength(1));
    await close(t);
  });

  testWidgets('Rejected seek does not move the baseline for another press', (t) async {
    await open(t, rejectFirstSeek: true);
    await press(t, right);
    await press(t, right);
    expect(calls.where((c) => c.method == 'seekTo').map((c) => c.arguments), [30000, 30000]);
    await close(t);
  });

  testWidgets('Leaving a profile during preparation never starts its audio', (t) async {
    final gate = Completer<void>();
    var active = true;
    await open(t, source: gate, active: () => active);
    expect(calls.map((c) => c.method), contains('setSource'));
    active = false;
    gate.complete();
    await t.pumpAndSettle();
    expect(calls.where((c) => c.method == 'play'), isEmpty);
    await close(t);
  });

  testWidgets('Background late position and ended messages must not start another episode', (t) async {
    await open(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await event(t, 'position', 119000);
    await event(t, 'updateStatus', 'ended');
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(ended, 0);
    await close(t);
  });

  testWidgets('Dedicated media pause and play keys are idempotent', (t) async {
    await open(t);
    calls.clear();
    await press(t, LogicalKeyboardKey.mediaPause);
    await event(t, 'updateStatus', 'paused');
    await press(t, LogicalKeyboardKey.mediaPause);
    expect(calls.where((c) => c.method == 'pause'), hasLength(1));
    expect(calls.where((c) => c.method == 'play'), isEmpty);
    await press(t, LogicalKeyboardKey.mediaPlay);
    await event(t, 'updateStatus', 'playing');
    await press(t, LogicalKeyboardKey.mediaPlay);
    expect(calls.where((c) => c.method == 'play'), hasLength(1));
    await close(t);
  });

  testWidgets('tap advances ten seconds, repeated target is relative, hold accelerates and only seeks on release', (
    tester,
  ) async {
    await open(tester);
    await press(tester, right);
    await press(tester, right);
    final seeks = calls.where((e) => e.method == 'seekTo').map((e) => e.arguments);
    expect(seeks, [30000, 40000]);
    await tester.sendKeyDownEvent(right);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1600));
    expect(seeks, [30000, 40000]);
    await tester.sendKeyUpEvent(right);
    await tester.pump();
    expect(seeks, [30000, 40000, 120000]);
    await tester.sendKeyDownEvent(left);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.sendKeyUpEvent(left);
    expect(seeks, [30000, 40000, 120000]);
    await close(tester);
  });

  testWidgets('a pending frame is coalesced while scanning and disposed on back', (tester) async {
    final block = Completer<Uint8List?>();
    await open(tester, block: block);
    await press(tester, right);
    await press(tester, right);
    await tester.pump(const Duration(milliseconds: 160));
    expect(frames.map((e) => e.method), ['frame']);
    expect(frames.single.arguments, containsPair('ms', 30000));
    expect(find.text('00:40'), findsWidgets);
    await close(tester);
    expect(frames.last.method, 'cancel');
    block.complete(Uint8List(1));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('HLS only shows time instead of opening a second playlist or exposing its URL', (tester) async {
    await open(tester, asset: 'https://example.org/private.m3u8?token=do-not-leak');
    await press(tester, left);
    await tester.pump(const Duration(milliseconds: 250));
    expect(frames, isEmpty);
    expect(find.text('00:10'), findsWidgets);
    expect(find.textContaining('do-not-leak'), findsNothing);
    await close(tester);
  });

  testWidgets('back on the countdown skips autoplay, keeps credits, records completion exactly once', (tester) async {
    await open(tester);
    await event(tester, 'position', 104000);
    expect(find.textContaining('第 2 集'), findsOneWidget);
    expect(find.textContaining('6 秒后播放'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(cancel, 1);
    expect(find.textContaining('第 2 集'), findsNothing);
    await event(tester, 'position', 110000);
    expect(ended, 0);
    expect(saved, isEmpty);
    await event(tester, 'updateStatus', 'ended');
    await close(tester);
    expect(ended, 0);
    expect(saved, [const Duration(minutes: 2)]);
  });

  testWidgets('pause details, nested track selection and back restore the current pause state', (tester) async {
    await open(tester);
    await event(tester, 'tracksChanged', [
      for (final (type, id, name, selected) in [
        ('video', 'v1', '720p', true),
        ('video', 'v2', '1080p', false),
        ('audio', 'a1', '普通话', true),
        ('sub', 's1', '中文字幕', true),
      ])
        {'id': id, 'name': name, 'supported': true, 'selected': selected, 'type': type},
    ]);
    await press(tester, ok);
    await event(tester, 'updateStatus', 'paused');
    expect(find.text('片段介绍'), findsNothing);
    expect(find.text('已暂停'), findsNothing);
    expect(find.byIcon(TvIcons.more_horiz_rounded), findsNothing);
    expect(find.byIcon(TvIcons.play_arrow_rounded), findsOneWidget);
    await press(tester, down);
    expect(find.text('播放选项'), findsOneWidget);
    await press(tester, ok);
    expect(find.text('画质'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('播放选项'), findsOneWidget);
    await press(tester, ok);
    await press(tester, down);
    await press(tester, ok);
    expect(calls.lastWhere((e) => e.method == 'setTrack').arguments.toString(), contains('v2'));
    expect(calls.where((e) => e.method == 'play'), hasLength(1));
    await close(tester);
  });
}
