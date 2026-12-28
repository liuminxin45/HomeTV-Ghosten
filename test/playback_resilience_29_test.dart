import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema_player.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/playback_health.dart';
import 'package:ghosten_player/pages_tv/living/playback_support.dart';
import 'package:ghosten_player/pages_tv/living/quark_api.dart';
import 'package:ghosten_player/pages_tv/living/trial.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/voice_surface.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _origin = 'https://example.org/a.mp4';
const _backup = 'https://example.org/b.mp4';
const _copy = QuarkStream('http://127.0.0.1/ready.mp4', {});
const _fresh = QuarkStream('https://example.org/resolved.mp4', {});

class _Support extends ChangeNotifier implements PlaybackSupport {
  final saved = <(int, int, int)>[];
  final pressure = <bool>[];
  final locality = <bool>[];
  int? slot;
  bool requested = false;
  int rescues = 0, caches = 0;
  VodTitle? ready;
  Future<void>? warming;
  void signal({bool select = false}) {
    requested = select;
    notifyListeners();
  }

  @override
  Future<void> warm() async => warming;
  @override
  QuarkStream? cached(int episode, int route) => route == slot ? _copy : null;
  @override
  String? notice(int episode) => null;

  @override
  Future<String> rescue(int episode) async {
    rescues++;
    return '正在寻找';
  }

  @override
  Future<String> cache(int episode) async {
    caches++;
    return '已安排';
  }

  @override
  void progress(
    int episode,
    int route,
    Duration position,
    Duration total,
    Duration ahead,
    bool starving, {
    bool local = false,
  }) {
    pressure.add(starving);
    locality.add(local);
  }

  @override
  ({VodTitle title, int episode, int route})? replacement(int episode) =>
      ready == null ? null : (title: ready!, episode: 1, route: 0);

  @override
  Future<void> recordReplacement(VodTitle title, int episode, int route, Duration position, Duration total) async {
    saved.add((episode, route, position.inMilliseconds));
  }

  @override
  bool takeSwitch(int episode) {
    final previous = requested;
    requested = false;
    return previous;
  }
}

void main() {
  test('shrinking ahead preflights once, never switches on low reserve alone', () {
    final health = PlaybackHealth();
    final samples = [
      for (int i = 0; i < 11; i++) health.sample(i, observing: true, stalled: false, aheadMs: 11000 - i * 1000),
    ];
    expect(samples.where((x) => x == PlaybackPressure.preflight), hasLength(1));
    expect(samples, isNot(contains(PlaybackPressure.unstable)));
    expect(health.sample(12, observing: false, stalled: true), PlaybackPressure.normal);
  });

  const player = MethodChannel('com.ghosten.player/player');
  late _Support support;
  final opened = <Object?>[];
  final saved = <(int, int, int)>[];
  final files = <String>[];
  late Future<void> done;

  setUp(() {
    support = _Support();
    opened.clear();
    saved.clear();
    files.clear();
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => support.dispose());

  Future<void> settle(WidgetTester t) async {
    for (var frame = 0; frame < 7; frame++) {
      await t.pump();
    }
  }

  Future<void> event(WidgetTester t, String method, Object value) async {
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      player.name,
      player.codec.encodeMethodCall(MethodCall(method, value)),
      null,
    );
    await settle(t);
  }

  Future<void> start(WidgetTester t, {int position = 18000}) async {
    await event(t, 'duration', 120000);
    await event(t, 'updateStatus', 'playing');
    await event(t, 'position', position);
  }

  Future<void> open(
    WidgetTester t, {
    int? lock,
    bool multiple = false,
    String url = _origin,
    Future<QuarkStream>? delayed,
  }) async {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(player, (call) async {
      if (call.method == 'setSource') opened.add(call.arguments);
      return call.method == 'canPip' ? false : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(player, null));
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('片库'))));
    done = playCinema(
      t.element(find.text('片库')),
      title: VodTitle('样片', [
        VodEpisode('第1集', url, alternatives: [if (multiple) const VodRoute('720P', _backup)]),
        VodEpisode('第2集', _backup),
      ], year: '2026'),
      episode: 0,
      route: lock,
      active: () => true,
      support: support,
      resolve: (route) async {
        files.add(route.url);
        return delayed ?? Future.value(_fresh);
      },
      record: (i, r, at, total) async => saved.add((i, r, at.inMilliseconds)),
    );
    await settle(t);
  }

  Future<void> close(WidgetTester t) async {
    await t.binding.handlePopRoute();
    await settle(t);
    await done;
  }

  VodTitle fresh({String year = '2026', String episode = '第1集'}) =>
      VodTitle('样片', [VodEpisode('第2集', _backup), VodEpisode(episode, 'private:q.slot.file')], year: year);

  test('a rolling minute groups bursts and resets during inactive periods', () {
    final health = PlaybackHealth();
    PlaybackPressure tick(int sec, {bool active = true}) => health.sample(sec, observing: active, stalled: true);
    for (int i = 1; i < 15; i++) {
      expect(tick(i), PlaybackPressure.normal);
    }
    expect(tick(15, active: false), PlaybackPressure.normal);
    expect(tick(19), PlaybackPressure.normal);
    expect(tick(79), PlaybackPressure.normal);
    expect(tick(82), PlaybackPressure.preflight);
    expect(tick(84), PlaybackPressure.unstable);
    expect(tick(85), PlaybackPressure.normal);
    expect(tick(149), PlaybackPressure.normal);
    expect(tick(150), PlaybackPressure.normal);
    expect(tick(152), PlaybackPressure.preflight);
    expect(tick(153), PlaybackPressure.normal);
    expect(tick(154), PlaybackPressure.unstable);
  });

  for (final locked in [true, false]) {
    testWidgets('repeated buffering retains verified progress; lock = $locked', (t) async {
      if (locked) support.slot = 1;
      await open(t, multiple: true, lock: locked ? 0 : null);
      await start(t);
      for (var burst = 0; burst < 3; burst++) {
        await event(t, 'updateStatus', 'buffering');
        await t.pump(const Duration(seconds: 1));
        await settle(t);
        if (burst == 2) break;
        await event(t, 'updateStatus', 'playing');
        await event(t, 'position', 19000 + 1000 * burst);
        await t.pump(const Duration(seconds: 1));
      }
      if (locked) {
        expect(opened.single, containsPair('url', _origin));
      } else {
        expect(opened, hasLength(2));
        expect(opened.last, containsPair('url', _backup));
        expect(opened.last, containsPair('start', 20000));
      }
      expect(support.pressure, [true, false, true, false, true]);
      expect(support.rescues + support.caches, 0);
      if (!locked) {
        await event(t, 'fatalError', '403');
        expect(opened, hasLength(3));
        expect(opened.last, containsPair('url', _origin));
        expect(opened.last, containsPair('start', 20000));
        await event(t, 'fatalError', '403');
        expect(opened, hasLength(3));
      }
      await close(t);
    });
  }

  testWidgets('A verified stalled LAN copy falls back after five active seconds without cutting startup', (t) async {
    support.slot = 0;
    await open(t);
    await t.pump(const Duration(seconds: 6));
    expect(opened, hasLength(1));
    await start(t);
    await event(t, 'updateStatus', 'buffering');
    await t.pump(const Duration(seconds: 4));
    expect(opened, hasLength(1));
    await t.pump(const Duration(seconds: 1));
    await settle(t);
    expect(opened, hasLength(2));
    expect(opened.last, containsPair('url', _origin));
    expect(opened.last, containsPair('start', 18000));
    await close(t);
  });

  testWidgets('a complete copy wins and a failed copy retries the same online slot once', (t) async {
    support.slot = 1;
    await open(t, multiple: true);
    expect(opened.single, containsPair('url', _copy.url));
    await start(t);
    expect(saved.single, (0, 1, 18000));
    await t.pump(const Duration(seconds: 1));
    expect(support.locality.single, isTrue);
    await event(t, 'fatalError', '403');
    expect(opened.last, containsPair('url', _backup));
    expect(opened.last, containsPair('start', 18000));
    await t.pump(const Duration(seconds: 1));
    expect(support.locality.last, isFalse);
    await event(t, 'fatalError', '403');
    expect(opened.last, containsPair('url', _origin));
    await close(t);
  });

  testWidgets('private playback diagnostics group real stalls and verified recovery, ignoring seek echoes', (t) async {
    final rows = <Map<String, dynamic>>[];
    Trial.testSink = (row) {
      if (row['module'] == 'player') rows.add(row);
    };
    addTearDown(Trial.reset);
    support.slot = 1;
    await open(t, multiple: true);
    await start(t);
    await event(t, 'updateStatus', 'buffering');
    await t.pump(const Duration(seconds: 2));
    await event(t, 'updateStatus', 'playing');
    await event(t, 'position', 19000);
    await t.pump(const Duration(seconds: 1));
    await event(t, 'fatalError', '403 https://example.org/secret cookie=confidential');
    expect(opened.last, containsPair('url', _backup));
    await start(t, position: 19000);
    expect(rows.where((r) => r['event'] == 'resume'), isEmpty);
    await event(t, 'position', 20000);
    await close(t);
    Map<String, dynamic> only(String event) => rows.singleWhere((r) => r['event'] == event);
    expect(only('buffer')['ms'], 2000);
    expect((only('failure')['metrics'] as Map<String, num>)['reason'], 3);
    expect((only('switch_route')['metrics'] as Map<String, num>)['reason'], 22);
    expect((only('resume')['metrics'] as Map<String, num>)['resumed'], 1);
    expect((only('session')['metrics'] as Map<String, num>)['success'], 2);
    expect(rows.where((e) => e['event'] == 'first_frame'), hasLength(2));
    expect(
      rows.where((e) => e['event'] == 'first_frame').every((r) => (r['metrics'] as Map<String, num>)['reason'] == 12),
      isTrue,
    );
    expect(rows.map((e) => e['trace']).toSet(), hasLength(1));
    expect(Trial.validTrace(rows.first['trace'] as String), isTrue);
    final output = rows.toString();
    for (final value in ['example.org', '127.0.0.1', 'confidential', '样片', '第1集']) {
      expect(output, isNot(contains(value)));
    }
  });

  testWidgets('warm-up times out and later copy waits for explicit selection', (t) async {
    final ready = Completer<void>();
    support.warming = ready.future;
    await open(t);
    expect(opened, isEmpty);
    await t.pump(const Duration(milliseconds: 351));
    await settle(t);
    await start(t);
    ready.complete();
    support.slot = 0;
    support.signal();
    await t.pump(const Duration(seconds: 1));
    expect(support.locality.single, isFalse);
    await settle(t);
    expect(opened.single, containsPair('url', _origin));
    support.signal(select: true);
    await settle(t);
    expect(opened.last, containsPair('url', _copy.url));
    expect(opened.last, containsPair('start', 18000));
    await close(t);
  });

  testWidgets('a suspended initial authorization cannot start audio while listening', (t) async {
    final lease = Completer<QuarkStream>();
    await open(t, url: 'private:q.slot.file', delayed: lease.future);
    final target = t.widget<VoiceSurface>(find.byType(VoiceSurface)).capture();
    expect(target.episodeIndex, 0);
    await target.player!.suspend();
    lease.complete(_fresh);
    await settle(t);
    expect(opened, isEmpty);
    target.player!.release(restore: true);
    await settle(t);
    expect(opened.single, containsPair('url', _fresh.url));
    await close(t);
  });

  testWidgets('failure voice context survives and a verified new episode restarts playback', (t) async {
    await open(t);
    await start(t);
    await event(t, 'fatalError', '403');
    final target = t.widget<VoiceSurface>(find.byType(VoiceSurface)).capture();
    expect(target.episodeIndex, 0);
    await target.player!.suspend();
    support.ready = fresh();
    support.signal();
    await settle(t);
    expect(files, isEmpty);
    target.player!.release(restore: true);
    await settle(t);
    expect(opened.last, containsPair('url', _fresh.url));
    expect(opened.last, containsPair('start', 18000));
    await start(t, position: 19000);
    expect(support.saved.single, (1, 0, 19000));
    await close(t);
  });

  testWidgets('wrong year, episode, edition and duration cannot displace a healthy decoder', (t) async {
    await open(t);
    await start(t);
    for (final wrong in [fresh(year: '2025'), fresh(episode: '第3集'), fresh(episode: '第1集 导演版')]) {
      support.ready = wrong;
      support.signal();
      await settle(t);
      final actions = t.widget<ClipPlayer>(find.byType(ClipPlayer)).actions;
      expect(actions.map((e) => e.label), isNot(contains('切到准备好的版本')));
    }
    support.ready = fresh();
    support.signal();
    await settle(t);
    expect(files, isEmpty);
    support.signal(select: true);
    await settle(t);
    expect(opened.last, containsPair('url', _fresh.url));
    await event(t, 'duration', 220000);
    expect(opened.last, containsPair('url', _origin));
    expect(opened.last, containsPair('start', 18000));
    expect(support.saved, isEmpty);
    await close(t);
  });

  testWidgets('rescue and later viewing stay manual and show one short result', (t) async {
    await open(t);
    await start(t);
    final actions = t.widget<ClipPlayer>(find.byType(ClipPlayer)).actions;
    actions.first.select();
    await settle(t);
    expect(find.text('正在寻找'), findsOneWidget);
    expect(support.rescues, 1);
    actions.last.select();
    await settle(t);
    expect(find.text('已安排'), findsOneWidget);
    expect(support.caches, 1);
    await t.pump(const Duration(seconds: 6));
    expect(find.text('已安排'), findsNothing);
    await close(t);
  });
}
