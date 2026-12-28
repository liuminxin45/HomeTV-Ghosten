import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/tv_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const channel = MethodChannel('com.ghosten.player/player');
  final calls = <MethodCall>[];
  final progress = <(Duration, Duration)>[];

  Future<void> open(
    WidgetTester tester, {
    bool failInit = false,
    VoidCallback? onEnded,
    Duration skipEnding = Duration.zero,
  }) async {
    calls.clear();
    progress.clear();
    SharedPreferences.setMockInitialValues({});
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'init' && failInit) throw PlatformException(code: 'unavailable');
      return call.method == 'canPip' ? false : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: nav, home: const Text('Library')));
    unawaited(
      nav.currentState!.push<void>(
        PageRouteBuilder<void>(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder:
              (context, animation, secondaryAnimation) => ClipPlayer(
                asset: 'assets/living/sintel.mp4',
                title: 'Sintel',
                onEnded: onEnded,
                skipEnding: skipEnding,
                start: const Duration(milliseconds: 3250),
                onProgress: (position, total) => progress.add((position, total)),
              ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  testWidgets('Ghosten Media3 receives the bundled clip, resume point and a single disposal', (tester) async {
    await open(tester);
    final methods = calls.map((call) => call.method);
    expect(methods, containsAllInOrder(['init', 'fullscreen', 'setSource', 'play']));
    expect(calls.singleWhere((call) => call.method == 'init').arguments, containsPair('type', 'media3'));
    final source = calls.singleWhere((call) => call.method == 'setSource').arguments;
    expect(source, containsPair('url', 'asset:///flutter_assets/assets/living/sintel.mp4'));
    expect(source, containsPair('start', 3250));

    Future<void> event(String method, Object value) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall(method, value)),
        null,
      );
      await tester.pump();
    }

    await event('duration', 30000);
    await event('position', 7000);
    await event('updateStatus', 'playing');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(calls.last.method, 'seekTo');
    expect(calls.last.arguments, 17000);
    await event('position', 17000);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(calls.last.method, 'pause');
    await event('updateStatus', 'paused');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(progress, [(const Duration(seconds: 17), const Duration(seconds: 30))]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await event('updateStatus', 'playing');
    expect(methods.where((name) => name == 'pause'), hasLength(2));
    await event('updateStatus', 'paused');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Library'), findsOneWidget);
    expect(progress, hasLength(1));
    expect(methods.where((name) => name == 'dispose'), hasLength(1));
  });

  testWidgets('playback options move focus separately from the selected row', (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: Material(child: Text('播放器'))));
    final popup = showPlaybackMenu(
      tester.element(find.text('播放器')),
      title: '播放版本',
      initial: 2,
      rows: [
        (label: '自动', current: false),
        for (int i = 1; i <= 18; i++) (label: '版本 $i   ${'超长片名' * 15}', current: i == 2),
      ],
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(TvIcons.check_rounded), findsOneWidget);
    for (var i = 0; i < 10; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(find.byIcon(TvIcons.check_rounded), findsOneWidget);
    final title = find.textContaining('版本 12   ');
    expect(tester.getBottomLeft(title).dy, lessThan(540));
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(await popup, 12);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Seek to the end advances once and the menu can close', (tester) async {
    var count = 0;
    await open(tester, onEnded: () => count++);
    Future<void> event(String method, Object value) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall(method, value)),
        null,
      );
      await tester.pump();
    }

    await event('duration', 30000);
    await event('position', 27000);
    await event('updateStatus', 'playing');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(find.text('播放选项'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(calls.last.arguments, 30000);
    await event('updateStatus', 'ended');
    expect(count, 1);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets('An enabled credits interval advances exactly once on an eligible episode', (tester) async {
    var count = 0;
    await open(tester, onEnded: () => count++, skipEnding: const Duration(seconds: 10));
    Future<void> event(String method, Object value) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall(method, value)),
        null,
      );
      await tester.pump();
    }

    await event('duration', 60000);
    await event('updateStatus', 'playing');
    await event('position', 49900);
    expect(count, 0);
    await event('position', 50000);
    expect(count, 1);
    await event('updateStatus', 'ended');
    expect(count, 1);
    expect(progress.single.$1, const Duration(seconds: 60));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets('Media3 initialization failure releases the view and allows remote exit', (tester) async {
    await open(tester, failInit: true);
    await tester.pumpAndSettle();
    expect(find.textContaining('无法播放'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Library'), findsOneWidget);
    expect(calls.map((call) => call.method), ['canPip', 'init', 'dispose']);
    expect(progress, isEmpty);
  });
}
