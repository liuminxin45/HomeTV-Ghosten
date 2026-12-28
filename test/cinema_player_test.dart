import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema_player.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/motion.dart';
import 'package:ghosten_player/pages_tv/living/quark_api.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const player = MethodChannel('com.ghosten.player/player');
  const web = 'https://example.org/tv.mp4';
  const backup = 'https://example.org/tv2.mp4';
  const stream = QuarkStream('https://example.org/file.mp4', {});
  const file = VodRoute('1080p', 'private:b');
  const ok = LogicalKeyboardKey.select;
  final calls = <MethodCall>[];
  final files = <String>[];
  final saved = <(int, int, int, int)>[];
  late Future<void> done;
  var active = true;

  List<Object?> sources() => [
    for (final call in calls)
      if (call.method == 'setSource') call.arguments,
  ];

  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 7; i++) {
      await tester.pump();
    }
  }

  Future<void> event(WidgetTester tester, String method, Object value) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      player.name,
      player.codec.encodeMethodCall(MethodCall(method, value)),
      null,
    );
    await frames(tester);
  }

  Future<void> open(
    WidgetTester tester,
    List<VodEpisode> episodes, {
    int? lock,
    bool autoplay = true,
    bool restart = false,
    int intro = 0,
    int ending = 0,
    String? member,
    Future<QuarkStream> Function(VodRoute)? resolve,
  }) async {
    calls.clear();
    files.clear();
    saved.clear();
    active = true;
    SharedPreferences.setMockInitialValues({});
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(player, (call) async {
      calls.add(call);
      return call.method == 'canPip' ? false : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(player, null));
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        shortcuts: {...WidgetsApp.defaultShortcuts, const SingleActivator(ok): const ActivateIntent()},
        home: const Scaffold(body: Text('片库')),
      ),
    );
    done = playCinema(
      tester.element(find.text('片库')),
      title: VodTitle('剧集', episodes, id: 'series', introSeconds: intro, endingSeconds: ending),
      member: member,
      restart: restart,
      episode: 0,
      route: lock,
      autoplay: autoplay,
      active: () => active,
      resolve: (route) async {
        files.add(route.url);
        if (resolve != null) return resolve(route);
        return stream;
      },
      record: (i, r, at, total) async {
        saved.add((i, r, at.inMilliseconds, total.inMilliseconds));
      },
    );
    await frames(tester);
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await done;
  }

  const up = LogicalKeyboardKey.arrowUp;
  const downKey = LogicalKeyboardKey.arrowDown;
  const right = LogicalKeyboardKey.arrowRight;
  Future<void> key(WidgetTester t, LogicalKeyboardKey k) async {
    await t.sendKeyEvent(k);
    await t.pump();
    await t.pump(const Duration(milliseconds: 270));
    await frames(t);
  }

  testWidgets('Up reveals controls, Down browses; cross two decades without opening intermediate episodes', (t) async {
    final list = [for (var i = 1; i <= 76; i++) VodEpisode('第$i集', 'https://example.org/show/$i.mp4')];
    await open(t, list, autoplay: false);
    await event(t, 'duration', 120000);
    await event(t, 'updateStatus', 'playing');
    await event(t, 'position', 23000);
    await key(t, up);
    expect(sources(), hasLength(1));
    await key(t, downKey);
    expect(find.byKey(const ValueKey('playback-browser')), findsOneWidget);
    for (final k in [up, right, right, downKey, right]) {
      await key(t, k);
    }
    expect(find.text('第22集'), findsOneWidget);
    expect(sources(), hasLength(1));
    await key(t, ok);
    expect(sources(), hasLength(2));
    expect(sources().last.toString(), contains('/show/22.mp4'));
    expect(saved.any((e) => e.$1 == 0 && e.$3 == 23000), isTrue);
    await back(t);
  });

  testWidgets('Back and selecting the current episode preserve a paused decoder and its route', (t) async {
    await open(t, [VodEpisode('第1集', web), VodEpisode('第3集', backup)]);
    await event(t, 'duration', 120000);
    await event(t, 'updateStatus', 'playing');
    await event(t, 'position', 24000);
    await key(t, ok);
    await event(t, 'updateStatus', 'paused');
    final playCount = calls.where((c) => c.method == 'play').length;
    await key(t, downKey);
    await key(t, right);
    await key(t, LogicalKeyboardKey.escape);
    await key(t, downKey);
    await key(t, ok);
    expect(sources(), hasLength(1));
    expect(calls.where((c) => c.method == 'play'), hasLength(playCount));
    await back(t);
  });

  testWidgets('Choose during preparation, even a late first URL cannot steal the decoder', (t) async {
    final delayed = Completer<QuarkStream>();
    await open(t, [VodEpisode('第1集', 'private:q.first'), VodEpisode('第3集', backup)], resolve: (_) => delayed.future);
    await key(t, downKey);
    await key(t, right);
    delayed.complete(stream);
    await frames(t);
    expect(sources(), isEmpty);
    await key(t, ok);
    expect(sources(), hasLength(1));
    expect(sources().single.toString(), contains(backup));
    await back(t);
  });

  testWidgets('private candidates are resolved lazily before public routes, records use original indices', (
    tester,
  ) async {
    final first = Completer<QuarkStream>();
    final item = VodEpisode(
      '正片',
      web,
      alternatives: const [VodRoute('REMUX', 'private:large'), file, file, VodRoute('1080p', 'private:c')],
    );
    await open(tester, [item], resolve: (r) async => r.url == file.url ? first.future : stream);
    expect(files, ['private:b']);
    expect(sources(), isEmpty);
    first.completeError(StateError('private:secret'));
    await frames(tester);
    expect(files, ['private:b', 'private:c']);
    expect(sources().single, containsPair('url', stream.url));
    await event(tester, 'duration', 120000);
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'position', 2300);
    expect(saved.single, (0, 4, 2300, 120000));
    expect(find.textContaining('private:'), findsNothing);
    await back(tester);
  });

  testWidgets('last proven version starts first, private refresh uses last real position exactly once', (tester) async {
    final item = VodEpisode('正片', web, position: 11000, duration: 120000, route: 1, alternatives: const [file]);
    await open(tester, [item]);
    expect(sources().single, containsPair('start', 11000));
    await event(tester, 'duration', 120000);
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'position', 12800);
    await event(tester, 'updateStatus', 'buffering');
    await event(tester, 'position', 0);
    await event(tester, 'fatalError', '403 secret');
    expect(files, ['private:b', 'private:b']);
    expect(sources().last, containsPair('start', 12800));
    expect(saved.last, (0, 1, 12800, 120000));
    await event(tester, 'fatalError', '403 secret');
    expect(files, hasLength(2));
    expect(find.textContaining('secret'), findsNothing);
    await back(tester);
  });

  testWidgets('confirmed public before private then remaining TVBox fallback, no fake links in player', (tester) async {
    final item = VodEpisode(
      '正片',
      web,
      position: 11000,
      duration: 120000,
      alternatives: const [file, VodRoute('备用', backup)],
    );
    await open(tester, [item], resolve: (_) async => throw StateError('expired'));
    expect(files, isEmpty);
    expect(sources().single, containsPair('url', web));
    await event(tester, 'fatalError', '404');
    expect(files, ['private:b']);
    expect(sources(), hasLength(2));
    expect(sources().last, containsPair('url', backup));
    expect(sources().last, containsPair('start', 11000));
    expect(item.route, 0);
    expect(saved, isEmpty);
    await back(tester);
  });

  testWidgets('explicit auto can override a legacy pin without deleting it', (tester) async {
    final episode = VodEpisode('正片', web, alternatives: const [file], pinned: true, route: 1);
    await open(tester, [episode], resolve: (_) async => throw StateError('offline'));
    expect(files, ['private:b']);
    expect(sources().single, containsPair('url', web));
    expect(episode.pinned, isTrue);
    await back(tester);
  });

  testWidgets('manual lock never falls back until the viewer explicitly selects automatic', (tester) async {
    await open(
      tester,
      [
        VodEpisode('正片', web, alternatives: const [file]),
      ],
      lock: 1,
      resolve: (_) async => throw StateError('secret'),
    );
    expect(files, ['private:b']);
    expect(sources(), isEmpty);
    expect(find.textContaining('重试'), findsOneWidget);
    for (final key in [LogicalKeyboardKey.arrowRight, ok, LogicalKeyboardKey.arrowUp, LogicalKeyboardKey.arrowUp, ok]) {
      await tester.sendKeyEvent(key);
      await tester.pump(const Duration(milliseconds: 320));
      await frames(tester);
    }
    expect(sources().single, containsPair('url', web));
    await back(tester);
  });

  for (final pair in [
    ('第 1 季 第 1 集', '第 1 季 第 2 集', true, true),
    ('第 1 集', '第 2 集', false, false),
    ('第 1 集', '第 3 集', true, false),
    ('第 1 季 第 1 集', '第 2 季 第 2 集', true, false),
    ('正片', '预告', true, false),
  ]) {
    testWidgets('autoplay ${pair.$3} ${pair.$1} to ${pair.$2}', (tester) async {
      await open(tester, [VodEpisode(pair.$1, web), VodEpisode(pair.$2, backup)], autoplay: pair.$3);
      expect(tester.widget<ClipPlayer>(find.byType(ClipPlayer)).onEnded != null, pair.$4);
      await event(tester, 'duration', 120000);
      await event(tester, 'updateStatus', 'playing');
      await event(tester, 'position', 11000);
      await event(tester, 'updateStatus', 'ended');
      expect(sources().last, containsPair('url', pair.$4 ? backup : web));
      await back(tester);
    });
  }

  testWidgets('revoked pending resolution cannot start anything', (tester) async {
    final delayed = Completer<QuarkStream>();
    await open(tester, [
      VodEpisode('正片', 'private:a', alternatives: const [file]),
    ], resolve: (_) => delayed.future);
    active = false;
    delayed.completeError(StateError('revoked'));
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    await done;
    expect(files, ['private:a']);
    expect(sources(), isEmpty);
    expect(saved, isEmpty);
  });

  testWidgets('12:34 stall on A, different cut on B, public restores the verified position without a false bookmark', (
    tester,
  ) async {
    final item = VodEpisode(
      '正片',
      'private:q.a.one',
      alternatives: const [VodRoute('1080P', 'private:q.b.one'), VodRoute('1080P', web)],
    );
    await open(tester, [item]);
    await event(tester, 'duration', 2700000);
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'position', 744000);
    await event(tester, 'position', 754000);
    await event(tester, 'updateStatus', 'buffering');
    await tester.pump(const Duration(seconds: 8));
    await frames(tester);
    expect(files, ['private:q.a.one', 'private:q.b.one']);
    expect(sources().last, containsPair('start', 754000));
    expect(saved.last, (0, 0, 754000, 2700000));
    await event(tester, 'duration', 2400000);
    expect(sources(), hasLength(3));
    expect(sources().last, containsPair('url', web));
    expect(sources().last, containsPair('start', 754000));
    await event(tester, 'duration', 2701000);
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'position', 754000);
    expect(saved.last, (0, 0, 754000, 2700000));
    await event(tester, 'position', 755000);
    expect(saved.last, (0, 2, 755000, 2701000));
    expect(saved.any((r) => r.$2 == 1), isFalse);
    await back(tester);
  });

  testWidgets('automatic handoff to B stays on B next episode when A is cooling down', (tester) async {
    await open(tester, [
      for (final n in [1, 2])
        VodEpisode('S01E0$n', 'private:q.a.$n', alternatives: [VodRoute('1080P', 'private:q.b.$n')]),
    ]);
    await event(tester, 'duration', 120000);
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'position', 30000);
    await event(tester, 'fatalError', 'timeout');
    expect(sources().last, containsPair('start', 30000));
    await event(tester, 'duration', 120000);
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'position', 31000);
    await event(tester, 'position', 100000);
    await event(tester, 'position', 101000);
    expect(files, ['private:q.a.1', 'private:q.b.1', 'private:q.b.2']);
    expect(sources(), hasLength(2));
    expect(saved.last, (0, 1, 31000, 120000));
    await event(tester, 'updateStatus', 'ended');
    expect(files, hasLength(3));
    expect(sources(), hasLength(3));
    expect(sources().last, containsPair('start', 0));
    expect(saved.last, (0, 1, 120000, 120000));
    await back(tester);
  });

  testWidgets('restart overrides the first resume only, prepares exactly once then skips intro on episode 2', (
    tester,
  ) async {
    await open(
      tester,
      [VodEpisode('第1集', web, position: 30000, duration: 120000), VodEpisode('第2集', 'private:q.b.two')],
      restart: true,
      intro: 10,
      ending: 10,
    );
    expect(sources().single, containsPair('start', 0));
    await event(tester, 'duration', 120000);
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'position', 81000);
    expect(files, isEmpty);
    await event(tester, 'position', 90000);
    await event(tester, 'position', 91000);
    expect(files, ['private:q.b.two']);
    expect(sources(), hasLength(1));
    expect(saved.every((e) => e.$1 == 0), isTrue);
    await event(tester, 'position', 110000);
    expect(files, hasLength(1));
    expect(sources().last, containsPair('start', 10000));
    expect(saved.last, (0, 0, 120000, 120000));
    await back(tester);
  });

  testWidgets('remote opt-in invalidates preflight and restores the chosen language once with fresh IDs', (
    tester,
  ) async {
    const vault = MethodChannel('living/vault');
    final storage = <String, String>{};
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return storage[call.arguments];
      if (call.method == 'write') {
        final args = call.arguments as Map;
        storage[args['key'] as String] = args['value'] as String;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(vault, null));
    await open(
      tester,
      [
        VodEpisode('第1集', web),
        VodEpisode('第2集', 'private:q.a.2', primary: '国语', alternatives: const [VodRoute('粤语', 'private:q.b.2')]),
      ],
      member: 'viewer',
      intro: 10,
      ending: 10,
    );
    await event(tester, 'duration', 120000);
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'position', 90000);
    expect(files, ['private:q.a.2']);
    Future<void> tracks(String id) => event(tester, 'tracksChanged', [
      {'id': '1', 'name': '国语', 'type': 'audio', 'selected': true, 'supported': true},
      {'id': id, 'name': '粤语', 'type': 'audio', 'selected': false, 'supported': true},
    ]);
    await tracks('2');
    const menu = LogicalKeyboardKey.contextMenu, down = LogicalKeyboardKey.arrowDown;
    Future<void> press(List<LogicalKeyboardKey> keys) async {
      for (final key in keys) {
        await tester.sendKeyEvent(key);
        await tester.pump(const Duration(milliseconds: 320));
        await frames(tester);
      }
    }

    await press([menu, ok, down, ok]);
    expect(calls.lastWhere((e) => e.method == 'setTrack').arguments, containsPair('id', '2'));
    expect(storage.keys.where((k) => k.contains('preferences')), isEmpty);
    await press([menu, down, down, ok]);
    expect(find.text('本季播放偏好'), findsOneWidget);
    await press([down, ok]);
    expect(storage.keys.where((k) => k.contains('preferences')), hasLength(1));
    await event(tester, 'position', 91000);
    expect(files.last, 'private:q.b.2');
    await event(tester, 'position', 110000);
    expect(sources().last, containsPair('start', 10000));
    await tracks('new');
    await tracks('new');
    expect(calls.where((e) => e.method == 'setTrack').map((e) => (e.arguments as Map)['id']), ['2', 'new']);
    expect(saved.last, (0, 0, 120000, 120000));
    await back(tester);
  });

  testWidgets('mismatched cuts never overwrite progress even if every version fails', (tester) async {
    final item = VodEpisode(
      '正片',
      web,
      position: 754000,
      duration: 2700000,
      alternatives: const [VodRoute('备用', backup)],
    );
    await open(tester, [item]);
    await event(tester, 'duration', 1900000);
    await event(tester, 'duration', 1800000);
    expect(find.textContaining('版本进度不一致'), findsOneWidget);
    expect(saved, isEmpty);
    expect(item.position, 754000);
    await tester.sendKeyEvent(ok);
    await frames(tester);
    expect(sources().last, containsPair('start', 0));
    await back(tester);
    expect(item.position, 754000);
  });

  testWidgets('consecutive episode with different edition is neither prefetched nor auto-started', (tester) async {
    await open(tester, [VodEpisode('第1集', web, primary: '导演版'), VodEpisode('第2集', 'private:q.b.two', primary: '院线版')]);
    await event(tester, 'duration', 120000);
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'position', 100000);
    await event(tester, 'position', 119000);
    await event(tester, 'updateStatus', 'ended');
    expect(files, isEmpty);
    expect(sources(), hasLength(1));
    expect(saved.every((e) => e.$1 == 0), isTrue);
    await back(tester);
  });

  testWidgets('held OK pauses once, releases local pressure and drops the warm next lease', (tester) async {
    await open(tester, [VodEpisode('第1集', web), VodEpisode('第2集', 'private:q.b.two')]);
    await event(tester, 'duration', 120000);
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'position', 100000);
    expect(files, hasLength(1));
    await tester.sendKeyDownEvent(ok);
    await tester.sendKeyRepeatEvent(ok);
    await frames(tester);
    final pressed = find.byWidgetPredicate((widget) => widget is TvLift && widget.pressed);
    expect(pressed, findsOneWidget);
    await tester.sendKeyUpEvent(ok);
    await frames(tester);
    expect(pressed, findsNothing);
    expect(calls.where((call) => call.method == 'pause'), hasLength(1));
    await event(tester, 'updateStatus', 'paused');
    await tester.sendKeyEvent(ok);
    await event(tester, 'updateStatus', 'playing');
    await event(tester, 'position', 102000);
    expect(files, hasLength(2));
    expect(saved.every((e) => e.$1 == 0), isTrue);
    await back(tester);
  });
}
