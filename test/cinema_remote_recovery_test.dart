import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/activity.dart';
import 'package:ghosten_player/pages_tv/living/cinema_player.dart';
import 'package:ghosten_player/pages_tv/living/quark_api.dart';
import 'package:ghosten_player/pages_tv/living/trial.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const player = MethodChannel('com.ghosten.player/player');
  const start = 754000;
  const length = 2700000;
  const file = QuarkStream('https://example.org/a.mp4', {});
  const other = QuarkStream('https://example.org/b.mp4', {});
  const right = LogicalKeyboardKey.arrowRight;
  const ok = LogicalKeyboardKey.select;
  final writes = <Duration>[];
  final opens = <Object?>[];
  final rows = <Map<String, dynamic>>[];
  late VodEpisode episode;

  Future<void> frames(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.pump();
    }
  }

  Future<void> key(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key, physicalKey: key == LogicalKeyboardKey.goBack ? PhysicalKeyboardKey.escape : null);
    await t.pump(const Duration(milliseconds: 320));
    await frames(t);
  }

  Future<void> event(WidgetTester t, String method, Object value) async {
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      player.name,
      player.codec.encodeMethodCall(MethodCall(method, value)),
      null,
    );
    await frames(t);
  }

  Future<void> open(WidgetTester t, {bool multiple = true, Future<QuarkStream> Function(VodRoute)? resolve}) async {
    opens.clear();
    writes.clear();
    rows.clear();
    Trial.testSink = rows.add;
    addTearDown(Trial.reset);
    SharedPreferences.setMockInitialValues({});
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(player, (call) async {
      if (call.method == 'setSource') opens.add(call.arguments);
      return call.method == 'canPip' ? false : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(player, null));
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(
        shortcuts: {...WidgetsApp.defaultShortcuts, const SingleActivator(ok): const ActivateIntent()},
        home: const Scaffold(body: Text('片库')),
      ),
    );
    episode = VodEpisode(
      '第1集',
      'private:q.a.one',
      position: start,
      duration: length,
      alternatives: [if (multiple) const VodRoute('备用', 'private:q.b.one')],
    );
    unawaited(
      playCinema(
        t.element(find.text('片库')),
        title: VodTitle('样片', [episode, VodEpisode('第2集', 'private:q.a.two')]),
        episode: 0,
        route: 0,
        active: () => true,
        resolve: resolve ?? (route) async => route.url == 'private:q.a.one' ? file : other,
        record: (_, _, pos, _) async => writes.add(pos),
      ),
    );
    await frames(t);
  }

  testWidgets('one remote owner survives failed decoders, dialog back, held retry and manual version change', (
    t,
  ) async {
    await open(t);
    final owner = primaryFocus;
    expect(owner, isNotNull);
    expect(find.byType(TvActivity), findsNothing);
    await t.pump(const Duration(milliseconds: 401));
    expect(find.byType(TvActivity), findsOneWidget);
    expect(find.text('样片'), findsOneWidget);
    expect(find.textContaining('按菜单键'), findsNothing);
    expect(find.textContaining('暂时无法播放'), findsNothing);
    expect(find.textContaining('重试'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await event(t, 'fatalError', 'unsupported decoder');
    expect(primaryFocus, same(owner));
    expect(find.textContaining('换个版本'), findsOneWidget);
    await key(t, right);
    expect(find.text('播放版本'), findsNothing);
    await key(t, ok);
    expect(find.text('播放版本'), findsOneWidget);
    await key(t, LogicalKeyboardKey.goBack);
    expect(find.text('播放版本'), findsNothing);
    expect(primaryFocus, same(owner));
    await t.sendKeyDownEvent(ok);
    await t.sendKeyRepeatEvent(ok);
    await t.sendKeyUpEvent(ok);
    await frames(t);
    expect(opens, hasLength(2));
    expect(primaryFocus, same(owner));
    await event(t, 'fatalError', 'unsupported decoder');
    await key(t, right);
    await key(t, ok);
    await key(t, LogicalKeyboardKey.arrowDown);
    await key(t, ok);
    expect(opens.last, containsPair('url', other.url));
    expect(opens.last, containsPair('start', start));
    expect(primaryFocus, same(owner));
    await event(t, 'fatalError', 'unsupported decoder');
    await key(t, LogicalKeyboardKey.goBack);
    expect(find.text('片库'), findsOneWidget);
    expect(writes, isEmpty);
    expect(episode.position, start);
    expect(episode.route, 0);
  });

  testWidgets('an old lease resolving behind the menu never starts over the selected version', (t) async {
    final pending = Completer<QuarkStream>();
    await open(t, resolve: (route) async => route.url == 'private:q.a.one' ? pending.future : other);
    await key(t, right);
    pending.complete(file);
    await frames(t);
    expect(opens, isEmpty);
    expect(find.text('播放版本'), findsOneWidget);
    await key(t, LogicalKeyboardKey.arrowDown);
    await key(t, ok);
    expect(opens.single, containsPair('url', other.url));
    expect(opens.single, containsPair('start', start));
    await key(t, LogicalKeyboardKey.escape);
    expect(find.text('片库'), findsOneWidget);
    expect(writes, isEmpty);
  });

  testWidgets('a single exhausted version advertises retry and exit, not a dead picker', (t) async {
    final retry = Completer<QuarkStream>();
    var calls = 0;
    await open(
      t,
      multiple: false,
      resolve: (_) async {
        if (++calls == 1) throw StateError('offline');
        return retry.future;
      },
    );
    expect(find.textContaining('重试'), findsOneWidget);
    expect(find.textContaining('换个版本'), findsNothing);
    await key(t, LogicalKeyboardKey.enter);
    expect(calls, 2);
    await key(t, LogicalKeyboardKey.goBack);
    retry.complete(file);
    await frames(t);
    expect(find.text('片库'), findsOneWidget);
    expect(opens, isEmpty);
    expect(writes, isEmpty);
    expect(episode.position, start);
  });

  testWidgets('a failed corrective seek can recover on another rendition without marking a different cut', (t) async {
    var calls = 0;
    await open(
      t,
      multiple: false,
      resolve:
          (_) async =>
              ++calls == 1
                  ? const QuarkStream('https://example.org/raw.mp4', {}, rendition: 'original')
                  : const QuarkStream('https://example.org/video.m3u8', {}, rendition: 'hd'),
    );
    await event(t, 'duration', length);
    await event(t, 'updateStatus', 'playing');
    for (final ms in [900, 1900, 2900]) {
      await event(t, 'position', ms);
    }
    expect(opens, hasLength(2));
    expect(opens.last, containsPair('start', start));
    expect(writes, isEmpty);
    expect(episode.position, start);
    expect(find.textContaining('从头播放'), findsNothing);
    List<num?> values(String event, String key) => [
      for (final row in rows)
        if (row['module'] == 'player' && row['event'] == event) (row['metrics'] as Map<String, num>)[key],
    ];
    expect(values('prepare', 'code'), [2, 3]);
    expect(values('failure', 'reason'), [8]);
    await event(t, 'duration', length);
    await event(t, 'updateStatus', 'playing');
    await event(t, 'position', start);
    expect(writes, isEmpty);
    await event(t, 'position', start + 800);
    expect(writes.single.inMilliseconds, start + 800);
    await key(t, LogicalKeyboardKey.goBack);
  });
}
