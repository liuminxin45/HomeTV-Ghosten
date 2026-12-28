// Exercise the production handler and overlay. Only the voice transport is simulated.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_living.dart';
import 'package:ghosten_player/pages_tv/living/cinema.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/voice_host.dart';
import 'package:ghosten_player/pages_tv/living/voice_overlay.dart';
import 'package:ghosten_player/pages_tv/living/voice_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _menu = LogicalKeyboardKey.contextMenu;
const _delay = Duration(milliseconds: 600);

class _Mic extends VoiceSession {
  _Mic(super.owner, super.active, super.event, super.tool, super.ended);
  @override
  Future<void> start() async {
    caption.value = '请说';
  }
}

class _MenuProbe {
  int starts = 0;
  late _Mic session;
  VoiceFactory get factory => (owner, active, event, tool, ended) {
    starts++;
    return session = _Mic(owner, active, event, tool, ended);
  };
}

void _setup(WidgetTester tester) {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  const vault = MethodChannel('living/vault');
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(vault, (call) async => call.method == 'contains' ? false : null);
  addTearDown(() => messenger.setMockMethodCallHandler(vault, null));
}

Future<void> _exercise(WidgetTester tester, _MenuProbe probe, Finder menu) async {
  final before = probe.starts;
  final original = primaryFocus!;
  final route = ModalRoute.of(original.context!)!;
  expect(menu, findsNothing);
  await tester.sendKeyDownEvent(_menu);
  await tester.pump(const Duration(milliseconds: 599));
  await tester.sendKeyRepeatEvent(_menu);
  expect(route.isCurrent, isTrue);
  expect(probe.starts, before);
  expect(menu, findsNothing);
  await tester.pump(const Duration(milliseconds: 1));
  await tester.pumpAndSettle();
  expect(probe.starts, before + 1);
  for (int index = 0; index < 4; index++) {
    await tester.sendKeyRepeatEvent(_menu);
    await tester.pump(const Duration(milliseconds: 180));
  }
  await tester.sendKeyUpEvent(_menu);
  await tester.pumpAndSettle();
  expect(probe.starts, before + 1);
  expect(find.byType(VoiceOverlay), findsOneWidget);
  expect(menu, findsNothing);
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  expect(find.byType(VoiceOverlay), findsNothing);
  expect(route.isCurrent, isTrue);
  expect(primaryFocus, same(original));
  await tester.sendKeyDownEvent(_menu);
  await tester.pump(const Duration(milliseconds: 130));
  await tester.sendKeyRepeatEvent(_menu);
  await tester.pump(const Duration(milliseconds: 340));
  expect(route.isCurrent, isTrue);
  await tester.sendKeyUpEvent(_menu);
  await tester.pumpAndSettle();
  expect(probe.starts, before + 1);
  expect(menu, findsOneWidget);
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  expect(route.isCurrent, isTrue);
  expect(menu, findsNothing);
}

void main() {
  testWidgets('LivingHome, library and detail preserve a tap and restore focus after simulated voice', (tester) async {
    _setup(tester);
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    final probe = _MenuProbe();
    await tester.pumpWidget(LivingApp(library: lib, voiceFactory: probe.factory));
    await tester.pumpAndSettle();
    await _exercise(tester, probe, find.text('查看详情'));
    for (final key in [LogicalKeyboardKey.arrowLeft, LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowRight]) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }
    expect(find.byType(CinemaWall), findsOneWidget);
    await _exercise(tester, probe, find.textContaining('尚未绑定网盘'));
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(CinemaDetail), findsOneWidget);
    final film = tester.widget<CinemaDetail>(find.byType(CinemaDetail)).item;
    await lib.record(film, const Duration(seconds: 10), const Duration(seconds: 90));
    await tester.pumpAndSettle();
    await _exercise(tester, probe, find.text('移出继续观看'));
    expect(probe.starts, 3);
    await tester.pumpWidget(const SizedBox.shrink());
    lib.dispose();
  });

  testWidgets('ClipPlayer keeps its playback options and original focus', (tester) async {
    _setup(tester);
    const channel = MethodChannel('com.ghosten.player/player');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'canPip' ? false : null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    final probe = _MenuProbe();
    await tester.pumpWidget(
      MaterialApp(
        home: VoiceHost(
          library: lib,
          open: (_) {},
          play: (_, _) {},
          factory: probe.factory,
          child: ClipPlayer(
            asset: 'assets/living/sintel.mp4',
            title: 'Sintel',
            start: Duration.zero,
            onProgress: (p, t) {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('updateStatus', 'playing')),
      null,
    );
    await tester.pump();
    await _exercise(tester, probe, find.text('播放选项'));
    await tester.pumpWidget(const SizedBox.shrink());
    lib.dispose();
  });
  testWidgets('Losing foreground or pressing a direction cancels the pending action', (tester) async {
    _setup(tester);
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    final probe = _MenuProbe();
    await tester.pumpWidget(LivingApp(library: lib, voiceFactory: probe.factory));
    await tester.pumpAndSettle();
    final route = ModalRoute.of(primaryFocus!.context!)!;
    for (final background in [true, false]) {
      await tester.sendKeyDownEvent(_menu);
      await tester.pump(const Duration(milliseconds: 130));
      if (background) {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      } else {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      }
      await tester.pump(const Duration(milliseconds: 520));
      await tester.sendKeyUpEvent(_menu);
      await tester.pumpAndSettle();
      expect(probe.starts, 0);
      expect(route.isCurrent, isTrue);
      expect(find.text('查看详情'), findsNothing);
    }
    // No stale lock after cancellation. Holding without repeats also works.
    await tester.sendKeyDownEvent(_menu);
    await tester.pump(_delay);
    await tester.pumpAndSettle();
    expect(probe.starts, 1);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.sendKeyRepeatEvent(_menu);
    await tester.pump(_delay);
    await tester.sendKeyUpEvent(_menu);
    await tester.pumpAndSettle();
    expect(probe.starts, 1);
    expect(route.isCurrent, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    lib.dispose();
  });

  testWidgets('A child profile never opens simulated voice', (tester) async {
    _setup(tester);
    SharedPreferences.setMockInitialValues({'living.profile': '儿童'});
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    expect(lib.kids, isTrue);
    final probe = _MenuProbe();
    await tester.pumpWidget(LivingApp(library: lib, voiceFactory: probe.factory));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(_menu);
    await tester.pump(_delay);
    await tester.sendKeyRepeatEvent(_menu);
    await tester.sendKeyUpEvent(_menu);
    await tester.pumpAndSettle();
    expect(probe.starts, 0);
    expect(find.byType(VoiceOverlay), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    lib.dispose();
  });
  testWidgets('a held menu suspends once, then only the confirmed phrase seeks and restores playback', (t) async {
    _setup(t);
    const channel = MethodChannel('com.ghosten.player/player');
    final messenger = t.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'canPip' ? false : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    final probe = _MenuProbe();
    await t.pumpWidget(
      MaterialApp(
        home: VoiceHost(
          library: lib,
          open: (_) {},
          play: (_, _) {},
          factory: probe.factory,
          child: ClipPlayer(
            asset: 'assets/living/sintel.mp4',
            title: 'Sintel',
            start: Duration.zero,
            onProgress: (_, _) {},
          ),
        ),
      ),
    );
    Future<void> event(String name, Object value) async {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall(name, value)),
        null,
      );
      for (var i = 0; i < 6; i++) {
        await t.pump();
      }
    }

    await t.pump();
    await event('duration', 120000);
    await event('updateStatus', 'playing');
    await event('position', 25300);
    calls.clear();
    await t.sendKeyDownEvent(_menu);
    await t.pump(_delay);
    await t.sendKeyUpEvent(_menu);
    await t.pumpAndSettle();
    expect(probe.starts, 1);
    expect(probe.session.screenContext, isTrue);
    expect(calls.where((m) => m.method == 'pause'), hasLength(1));
    await event('updateStatus', 'paused');
    probe.session.event('partial', '刚才没听清');
    await t.pump();
    expect(calls.where((m) => m.method == 'seekTo'), isEmpty);
    probe.session.event('final', '刚才没听清');
    await t.pump();
    await t.pump();
    expect(calls.where((m) => m.method == 'seekTo').map((m) => m.arguments), [15300]);
    await t.pump(const Duration(milliseconds: 1200));
    await t.pumpAndSettle();
    expect(find.byType(VoiceOverlay), findsNothing);
    expect(calls.where((m) => m.method == 'play'), hasLength(1));
    await t.pumpWidget(const SizedBox.shrink());
    lib.dispose();
  });
}
