import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const channel = MethodChannel('com.ghosten.player/player');
  const start = 754000; // 12:34
  const total = 2700000;
  final calls = <MethodCall>[];
  final progress = <(int, int)>[];
  final checkpoints = <(int, int)>[];
  final starts = <Duration>[];
  final pauses = <bool>[];
  final issues = <ClipProblem>[];
  late int incompatible;
  late int ended;

  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump();
    }
  }

  Future<void> open(
    WidgetTester tester, {
    int? expected = total,
    int at = start,
    int skip = 0,
    bool accept = true,
  }) async {
    incompatible = ended = 0;
    pauses.clear();
    calls.clear();
    progress.clear();
    checkpoints.clear();
    issues.clear();
    starts.clear();
    SharedPreferences.setMockInitialValues({});
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'canPip' ? false : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: nav, home: const Text('Home')));
    unawaited(
      nav.currentState!.push<void>(
        PageRouteBuilder<void>(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder:
              (_, _, _) => ClipPlayer(
                asset: 'https://example.org/series.mp4',
                title: '示例 · 第 8 集',
                expectedDuration: expected == null ? null : Duration(milliseconds: expected),
                start: Duration(milliseconds: at),
                onCheckpoint: (p, t) => checkpoints.add((p.inMilliseconds, t.inMilliseconds)),
                onProgress: (p, t) => progress.add((p.inMilliseconds, t.inMilliseconds)),
                onPaused: pauses.add,
                onFailure: (problem) {
                  issues.add(problem);
                  return false;
                },
                onIncompatible: () {
                  incompatible++;
                  return accept;
                },
                onPlaying: starts.add,
                onEnded: () => ended++,
                skipEnding: Duration(seconds: skip),
                stallTimeout: const Duration(seconds: 6),
                onRetry: () {},
              ),
        ),
      ),
    );
    await frames(tester);
    expect(calls.map((c) => c.method), contains('play'));
  }

  Future<void> event(WidgetTester tester, String key, Object value) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(key, value)),
      null,
    );
    await frames(tester);
  }

  Future<void> ready(WidgetTester tester, {int length = total}) async {
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'duration', length);
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
  }

  testWidgets('the target echo, zero and regressions cannot replace a trusted bookmark', (tester) async {
    await open(tester);
    await ready(tester);
    await event(tester, 'position', start);
    await event(tester, 'position', 0);
    expect(starts, isEmpty);
    expect(progress, isEmpty);
    expect(checkpoints, isEmpty);
    await event(tester, 'position', start + 400);
    await event(tester, 'position', start + 1300);
    await event(tester, 'position', start + 100);
    await event(tester, 'position', 0);
    expect(starts, hasLength(1));
    expect(checkpoints, [(start + 400, total), (start + 1300, total)]);
    expect(progress, [(start + 400, total)]);
    await back(tester);
    expect(progress.last, (start + 1300, total));
  });

  testWidgets('a shorter cut cannot consume end or trigger network fallback', (tester) async {
    await open(tester);
    await ready(tester, length: total - 60000);
    await event(tester, 'position', start + 700);
    await event(tester, 'updateStatus', 'ended');
    await event(tester, 'fatalError', '403 private');
    await tester.pump(const Duration(seconds: 12));
    expect(incompatible, 1);
    expect(ended, 0);
    expect(issues, isEmpty);
    expect(starts, isEmpty);
    expect(checkpoints, isEmpty);
    expect(progress, isEmpty);
    expect(calls.where((c) => c.method == 'dispose'), hasLength(1));
    await back(tester);
  });

  testWidgets('a wrong position seeks once then offers a safe alternative if still off target', (tester) async {
    await open(tester, accept: false);
    await ready(tester);
    for (final ms in [900, 1900, 2900]) {
      await event(tester, 'position', ms);
    }
    expect(incompatible, 1);
    expect(calls.where((c) => c.method == 'seekTo').single.arguments, start);
    expect(find.textContaining('此版本时长或进度不一致'), findsOneWidget);
    expect(starts, isEmpty);
    expect(progress, isEmpty);
    expect(issues, isEmpty);
    await back(tester);
  });

  testWidgets('correction succeeds within two seconds and compatible duration tolerance', (tester) async {
    await open(tester);
    await ready(tester, length: total + 10000);
    await event(tester, 'position', start + 2001);
    await event(tester, 'position', start);
    await event(tester, 'position', start + 2000);
    expect(calls.where((c) => c.method == 'seekTo').single.arguments, start);
    expect(progress.single, (start + 2000, total + 10000));
    expect(incompatible, 0);
    await back(tester);
  });

  testWidgets('timeout flushes the last verified position even if buffering resets position to zero', (tester) async {
    await open(tester);
    await ready(tester);
    await event(tester, 'position', start + 300);
    await event(tester, 'position', start + 1200);
    await event(tester, 'updateStatus', 'buffering');
    await event(tester, 'position', 0);
    await tester.pump(const Duration(seconds: 8));
    await frames(tester);
    expect(issues, [ClipProblem.timeout]);
    expect(progress.last, (start + 1200, total));
    expect(progress, hasLength(2));
    await back(tester);
  });

  testWidgets('pause, playback options and background do not emit checkpoints or failover', (tester) async {
    await open(tester);
    await ready(tester);
    await event(tester, 'position', start + 1000);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await event(tester, 'updateStatus', 'buffering');
    await tester.pump(const Duration(seconds: 20));
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'position', start + 1500);
    await event(tester, 'updateStatus', 'paused');
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await event(tester, 'updateStatus', 'playing');
    expect(pauses, [true, false]);
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.pumpAndSettle();
    await event(tester, 'position', start + 1900);
    await tester.pump(const Duration(seconds: 20));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await event(tester, 'position', start + 2700);
    await tester.pump(const Duration(seconds: 20));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await event(tester, 'position', start + 3200);
    expect(checkpoints, [(start + 1000, total), (start + 3200, total)]);
    expect(incompatible, 0);
    expect(issues, isEmpty);
    await back(tester);
  });

  testWidgets('a transient stale duration during pause cannot change the route', (tester) async {
    await open(tester);
    await ready(tester);
    await event(tester, 'position', start + 1000);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await event(tester, 'updateStatus', 'paused');
    await event(tester, 'duration', 60000);
    await tester.pump(const Duration(seconds: 20));
    expect(incompatible, 0);
    await event(tester, 'duration', total);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'position', start + 1800);
    expect(checkpoints.last, (start + 1800, total));
    expect(issues, isEmpty);
    await back(tester);
  });

  testWidgets('late native errors during pause wait until the user asks to resume', (tester) async {
    await open(tester);
    await ready(tester);
    await event(tester, 'position', start + 1000);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await event(tester, 'updateStatus', 'paused');
    await event(tester, 'fatalError', '403');
    await event(tester, 'updateStatus', 'error');
    await tester.pump(const Duration(seconds: 20));
    expect(issues, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await frames(tester);
    expect(pauses, [true, false]);
    expect(issues, [ClipProblem.denied]);
    expect(checkpoints.single, (start + 1000, total));
    await back(tester);
  });

  testWidgets('the next attempt starts unconfirmed and never inherits a late end event', (tester) async {
    await open(tester);
    await ready(tester);
    await event(tester, 'position', start + 1000);
    await back(tester);
    await open(tester);
    await event(tester, 'updateStatus', 'ended');
    await ready(tester);
    await event(tester, 'position', 0);
    await event(tester, 'updateStatus', 'ended');
    expect(ended, 0);
    expect(checkpoints, isEmpty);
    await back(tester);
    expect(progress, isEmpty);
  });

  testWidgets('backward seeks are allowed, but their immediate echo is not proof', (tester) async {
    await open(tester);
    await ready(tester);
    await event(tester, 'position', start + 800);
    await tester.pump(const Duration(seconds: 4));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    const target = start - 9200;
    expect(calls.last.arguments, target);
    await event(tester, 'position', target);
    await tester.pump(const Duration(seconds: 4));
    expect(checkpoints, hasLength(1));
    await event(tester, 'position', target + 700);
    await event(tester, 'fatalError', 'timeout');
    expect(progress.last, (target + 700, total));
    expect(issues, [ClipProblem.timeout]);
    expect(incompatible, 0);
    await back(tester);
  });

  testWidgets('initial intro skipping accepts a late first tick and the ending advances once', (tester) async {
    await open(tester, expected: null, at: 5000, skip: 10);
    await ready(tester, length: 120000);
    await event(tester, 'position', 11000);
    await event(tester, 'position', 110000);
    await event(tester, 'updateStatus', 'ended');
    expect(ended, 1);
    expect(progress, [(11000, 120000), (120000, 120000)]);
    expect(incompatible, 0);
    expect(issues, isEmpty);
    await back(tester);
  });
}
