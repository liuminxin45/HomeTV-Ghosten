import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema_player.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/quark_api.dart';
import 'package:ghosten_player/pages_tv/living/tv_icons.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/voice_command.dart';
import 'package:ghosten_player/pages_tv/living/voice_player.dart';
import 'package:ghosten_player/pages_tv/living/voice_surface.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const player = MethodChannel('com.ghosten.player/player');
  const first = 'https://example.org/1.mp4';
  const second = 'https://example.org/2.mp4';
  const hd = 'https://example.org/hd.mp4';
  const other = 'https://example.org/other.mp4';
  final calls = <MethodCall>[];
  final saved = <(int, int, int)>[];
  var allowed = true;
  var failPause = false;
  var failSeek = false;
  List<Object?> args(String name) => [
    for (final call in calls)
      if (call.method == name) call.arguments,
  ];
  List<Object?> sources() => args('setSource');

  Future<void> frames(WidgetTester t) async {
    for (var i = 0; i < 7; i++) {
      await t.pump();
    }
  }

  Future<void> event(WidgetTester t, String method, Object value) async {
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      player.name,
      player.codec.encodeMethodCall(MethodCall(method, value)),
      null,
    );
    await frames(t);
  }

  Future<void> start(WidgetTester t, {int position = 25300}) async {
    await event(t, 'duration', 120000);
    await event(t, 'updateStatus', 'playing');
    await event(t, 'position', position);
  }

  Future<void> open(
    WidgetTester t, {
    List<VodEpisode>? episodes,
    int intro = 0,
    Future<QuarkStream> Function(VodRoute)? resolve,
  }) async {
    allowed = true;
    failPause = false;
    failSeek = false;
    calls.clear();
    saved.clear();
    SharedPreferences.setMockInitialValues({});
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(player, (call) async {
      calls.add(call);
      if (failPause && call.method == 'pause') throw PlatformException(code: 'failed');
      if (failSeek && call.method == 'seekTo') throw PlatformException(code: 'failed');
      return call.method == 'canPip' ? false : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(player, null));
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('影院'))));
    unawaited(
      playCinema(
        t.element(find.text('影院')),
        title: VodTitle(
          '剧名',
          episodes ?? [VodEpisode('第1集', first), VodEpisode('第2集', second)],
          description: '简介',
          introSeconds: intro,
        ),
        restart: true,
        episode: 0,
        route: 0,
        resolve: resolve ?? (_) => throw StateError('unexpected private route'),
        active: () => allowed,
        record: (i, r, at, total) async => saved.add((i, r, at.inMilliseconds)),
      ),
    );
    await frames(t);
    await start(t);
  }

  VoiceTarget capture(WidgetTester t) => t.widget<VoiceSurface>(find.byType(VoiceSurface)).capture();
  Future<VoicePlayer> suspend(WidgetTester t) async {
    final handle = capture(t).player!;
    await handle.suspend();
    await event(t, 'updateStatus', 'paused');
    return handle;
  }

  Future<String> say(WidgetTester t, VoiceCommand command) async {
    final lease = await suspend(t);
    final result = await lease.execute(command);
    lease.release(restore: true);
    await frames(t);
    return result;
  }

  Future<void> close(WidgetTester t) async {
    await t.binding.handlePopRoute();
    await frames(t);
    expect(find.byType(ClipPlayer), findsNothing);
  }

  testWidgets('anonymous private file playback cannot open the microphone or expose any context', (t) async {
    await open(t);
    await close(t);
    await t.pumpWidget(
      MaterialApp(
        home: ClipPlayer(
          privatePlayback: true,
          asset: first,
          title: '文件名',
          start: Duration.zero,
          onProgress: (_, _) {},
        ),
      ),
    );
    await frames(t);
    await start(t);
    final target = capture(t);
    expect(target.allowed, isFalse);
    expect(target.player, isNull);
    expect(target.title, isNull);
    expect(target.work, isNull);
    expect(target.progress, isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('capture stays on the active work and only the original playing session resumes once', (t) async {
    await open(t);
    final target = capture(t);
    expect(target.work!.title, '剧名');
    expect(target.episodeIndex, 0);
    expect(target.synopsis, '简介');
    expect(target.progress, '第1集  ·  00:25 / 02:00');
    final playing = await suspend(t);
    expect(args('pause'), hasLength(1));
    await expectLater(capture(t).player!.suspend(), throwsStateError);
    playing.release(restore: true);
    playing.release(restore: true);
    expect(args('play'), hasLength(2));
    await event(t, 'updateStatus', 'playing');
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await event(t, 'updateStatus', 'paused');
    (await suspend(t)).release(restore: true);
    expect(args('play'), hasLength(2));
    await say(t, const VoiceCommand(VoiceAction.resume));
    expect(args('play'), hasLength(3));
    await event(t, 'updateStatus', 'playing');
    await say(t, const VoiceCommand(VoiceAction.pause));
    expect(args('play'), hasLength(3));
    await close(t);
  });

  testWidgets('a failed native pause cannot grant a usable suspension', (t) async {
    await open(t);
    final lease = capture(t).player!;
    failPause = true;
    await expectLater(lease.suspend(), throwsA(isA<PlatformException>()));
    failPause = false;
    expect(await lease.execute(const VoiceCommand(VoiceAction.seek, seconds: 10)), contains('状态已变'));
    expect(args('seekTo'), isEmpty);
    await close(t);
  });

  testWidgets('the permission prompt keeps audio paused; a real background transition invalidates the lease', (
    t,
  ) async {
    await open(t);
    final lease = await suspend(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(args('play'), hasLength(1));
    await lease.execute(const VoiceCommand(VoiceAction.next));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    lease.release(restore: true);
    await frames(t);
    expect(args('play'), hasLength(1));
    expect(sources(), hasLength(1));
    await event(t, 'updateStatus', 'playing');
    expect(args('pause'), hasLength(2));
    await close(t);
  });

  testWidgets('cancel or profile loss cannot commit a pending handoff or late seek', (t) async {
    await open(t);
    final lease = await suspend(t);
    await lease.execute(const VoiceCommand(VoiceAction.next));
    lease.release(restore: false);
    lease.release(restore: true);
    final later = await suspend(t);
    await later.execute(const VoiceCommand(VoiceAction.resume));
    allowed = false;
    expect(await later.execute(const VoiceCommand(VoiceAction.seek, seconds: 50)), contains('状态已变'));
    later.release(restore: true);
    expect(args('play'), hasLength(1));
    expect(args('seekTo'), isEmpty);
    expect(sources(), hasLength(1));
    await close(t);
  });

  testWidgets('a rejected seek cannot leak into the resume correction or fake a bookmark', (t) async {
    await open(t);
    failSeek = true;
    expect(await say(t, const VoiceCommand(VoiceAction.seek, seconds: 50)), contains('无法跳转'));
    failSeek = false;
    await event(t, 'updateStatus', 'playing');
    await event(t, 'position', 26500);
    await close(t);
    expect(args('seekTo'), [75300]);
    expect(saved.last, (0, 0, 26500));
  });

  testWidgets('the pause panel stays out of the voice strip and returns after a pause request', (t) async {
    await open(t);
    final lease = await suspend(t);
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('简介'), findsNothing);
    expect(find.byIcon(TvIcons.play_arrow_rounded), findsNothing);
    await lease.execute(const VoiceCommand(VoiceAction.pause));
    lease.release(restore: true);
    await frames(t);
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('简介'), findsNothing);
    expect(find.byIcon(TvIcons.play_arrow_rounded), findsOneWidget);
    await close(t);
  });

  testWidgets('relative seek and replay use the real cursor, guard bounds and never forge checkpoints', (t) async {
    await open(t, intro: 40);
    final lease = await suspend(t);
    await lease.execute(const VoiceCommand(VoiceAction.seek, seconds: 30));
    await lease.execute(const VoiceCommand(VoiceAction.seek, seconds: -15));
    await lease.execute(const VoiceCommand(VoiceAction.seek, seconds: -60));
    expect(await lease.execute(const VoiceCommand(VoiceAction.seek, seconds: 200)), contains('超出'));
    await lease.execute(const VoiceCommand(VoiceAction.skipIntro));
    await event(t, 'position', 40000);
    expect(await lease.execute(const VoiceCommand(VoiceAction.skipIntro)), contains('已过'));
    expect(args('seekTo'), [55300, 10300, 0, 40000]);
    lease.release(restore: true);
    await close(t);
    expect(saved, [(0, 0, 25300)]);
  });

  testWidgets('explicit season uses a unique slot, gaps or ambiguous episodes do not advance', (t) async {
    await open(
      t,
      episodes: [
        VodEpisode('S1E1', first),
        VodEpisode('S1E3', second),
        VodEpisode('S1E3', other),
        VodEpisode('S2E2', hd),
      ],
    );
    final lease = await suspend(t);
    expect(await lease.execute(const VoiceCommand(VoiceAction.next)), contains('没有'));
    expect(await lease.execute(const VoiceCommand(VoiceAction.play, episode: 3)), contains('未找到'));
    expect(await lease.execute(const VoiceCommand(VoiceAction.play, episode: 2)), contains('未找到'));
    await lease.execute(const VoiceCommand(VoiceAction.play, season: 2, episode: 2));
    expect(sources(), hasLength(1));
    lease.release(restore: true);
    await frames(t);
    expect(sources().last, containsPair('url', hd));
    expect(capture(t).episodeIndex, 3);
    expect(await lease.execute(const VoiceCommand(VoiceAction.resume)), contains('状态已变'));
    expect(saved, [(0, 0, 25300)]);
    await close(t);
  });

  for (final action in [VoiceAction.higherQuality, VoiceAction.switchSource]) {
    testWidgets('$action skips another edition, preserves the checkpoint and rolls back a bad duration', (t) async {
      await open(
        t,
        episodes: [
          VodEpisode(
            '第1集',
            first,
            primary: '720p',
            alternatives: const [VodRoute('导演版 4K', other), VodRoute('1080p', hd)],
          ),
        ],
      );
      await say(t, VoiceCommand(action));
      expect(sources(), hasLength(2));
      expect(sources().last, containsPair('url', hd));
      expect(sources().last, containsPair('start', 25300));
      await event(t, 'duration', 160000);
      expect(sources().last, containsPair('url', first));
      expect(sources().last, containsPair('start', 25300));
      expect(saved, [(0, 0, 25300)]);
      await close(t);
    });
  }

  testWidgets('a successful voice switch keeps automatic recovery with the new verified cursor', (t) async {
    await open(
      t,
      episodes: [
        VodEpisode('正片', first, alternatives: const [VodRoute('备用', hd), VodRoute('导演版', other)]),
      ],
    );
    await say(t, const VoiceCommand(VoiceAction.switchSource));
    expect(sources().last, containsPair('url', hd));
    await start(t, position: 26200);
    await event(t, 'position', 54000);
    await event(t, 'fatalError', '410');
    expect(sources().last, containsPair('url', first));
    expect(sources().last, containsPair('start', 54000));
    expect(saved.last, (0, 1, 54000));
    await close(t);
  });

  testWidgets('a paused same-cut handoff never plays until an explicit resume', (t) async {
    await open(
      t,
      episodes: [
        VodEpisode('正片', first, alternatives: const [VodRoute('备用', hd)]),
      ],
    );
    await say(t, const VoiceCommand(VoiceAction.pause));
    await say(t, const VoiceCommand(VoiceAction.switchSource));
    expect(sources().last, containsPair('url', hd));
    expect(args('play'), hasLength(1));
    await say(t, const VoiceCommand(VoiceAction.resume));
    expect(args('play'), hasLength(2));
    await close(t);
  });

  testWidgets('replay borrows Chinese captions only for the repeated line', (t) async {
    await open(t);
    await event(t, 'tracksChanged', [
      {'type': 'sub', 'id': 'z', 'label': '简体中文', 'supported': true, 'selected': false},
      {'type': 'audio', 'id': 'a', 'label': '国语', 'supported': true, 'selected': false},
      {'type': 'audio', 'id': 'b', 'label': '粤语', 'supported': true, 'selected': true},
    ]);
    await say(t, parseVoiceCommand('刚才他说什么')!);
    expect(args('seekTo').last, 15300);
    expect(args('setTrack').last, {'type': 'sub', 'id': 'z'});
    await event(t, 'updateStatus', 'playing');
    await event(t, 'position', 16000);
    await t.pump(const Duration(seconds: 1));
    expect(args('setTrack'), hasLength(1));
    await event(t, 'position', 26000);
    expect(args('setTrack').last, {'type': 'sub', 'id': null});
    await say(t, parseVoiceCommand('换成国语')!);
    expect(args('setTrack').last, {'type': 'audio', 'id': 'a'});
    await event(t, 'updateStatus', 'playing');
    await say(t, parseVoiceCommand('关掉字幕')!);
    expect(args('setTrack').last, {'type': 'sub', 'id': null});
    await close(t);
  });

  testWidgets('use the native video rendition and labelled supported Chinese track before changing source', (t) async {
    await open(t);
    final lease = await suspend(t);
    expect(await lease.execute(const VoiceCommand(VoiceAction.skipIntro)), contains('没有'));
    expect(await lease.execute(const VoiceCommand(VoiceAction.switchSource)), contains('没有'));
    expect(await lease.execute(const VoiceCommand(VoiceAction.higherQuality)), contains('无法确认'));
    expect(await lease.execute(const VoiceCommand(VoiceAction.subtitles)), contains('没有'));
    await event(t, 'tracksChanged', [
      for (final (type, id, label, selected, supported) in [
        ('video', 'a', '1920 × 804', true, true),
        ('video', 'b', '3840 × 1608', false, true),
        ('sub', 'c', '简体中文', false, false),
        ('sub', 'd', 'English', true, true),
        ('sub', 'e', '中文', false, true),
        ('sub', 'f', 'zh-Hans', false, true),
      ])
        {'type': type, 'id': id, 'label': label, 'selected': selected, 'supported': supported},
    ]);
    await lease.execute(const VoiceCommand(VoiceAction.subtitles));
    await lease.execute(const VoiceCommand(VoiceAction.higherQuality));
    expect(args('setTrack'), [
      {'id': 'f', 'type': 'sub'},
      {'id': 'b', 'type': 'video'},
    ]);
    expect(sources(), hasLength(1));
    lease.release(restore: true);
    await close(t);
  });

  testWidgets('an automatic transition keeps the timer and pauses the new episode exactly once', (t) async {
    await open(t);
    await say(t, const VoiceCommand(VoiceAction.sleep, seconds: 4));
    await event(t, 'updateStatus', 'playing');
    await event(t, 'updateStatus', 'ended');
    expect(sources().last, containsPair('url', second));
    await start(t);
    final before = args('pause').length;
    await t.pump(const Duration(seconds: 5));
    expect(args('pause'), hasLength(before + 1));
    await event(t, 'updateStatus', 'paused');
    await t.pump(const Duration(seconds: 5));
    expect(args('pause'), hasLength(before + 1));
    await close(t);
  });

  testWidgets('sleep survives an episode change and expires during a new voice session without resuming', (t) async {
    await open(t);
    await say(t, const VoiceCommand(VoiceAction.sleep, seconds: 5));
    await event(t, 'updateStatus', 'playing');
    await say(t, const VoiceCommand(VoiceAction.next));
    expect(sources().last, containsPair('url', second));
    await start(t);
    final next = await suspend(t);
    final plays = args('play').length;
    await t.pump(const Duration(seconds: 6));
    next.release(restore: true);
    expect(args('play'), hasLength(plays));
    await close(t);
  });

  testWidgets('sleep catches the no-decoder gap and blocks a new episode from starting audibly', (t) async {
    final hold = Completer<QuarkStream>();
    await open(t, episodes: [VodEpisode('1', first), VodEpisode('2', 'private:test')], resolve: (_) => hold.future);
    await say(t, const VoiceCommand(VoiceAction.sleep, seconds: 3));
    await event(t, 'updateStatus', 'playing');
    await say(t, const VoiceCommand(VoiceAction.next));
    expect(find.byType(ClipPlayer), findsNothing);
    final plays = args('play').length;
    await t.pump(const Duration(seconds: 4));
    hold.complete(const QuarkStream(second, {}));
    await frames(t);
    expect(sources().last, containsPair('url', second));
    expect(args('play'), hasLength(plays));
    await close(t);
  });

  testWidgets('replace then cancel the timer without disturbing playback or leaking a timer after exit', (t) async {
    await open(t);
    final lease = await suspend(t);
    await lease.execute(const VoiceCommand(VoiceAction.sleep, seconds: 1));
    await lease.execute(const VoiceCommand(VoiceAction.sleep, seconds: 5));
    expect(await lease.execute(const VoiceCommand(VoiceAction.cancelSleep)), contains('已取消'));
    expect(await lease.execute(const VoiceCommand(VoiceAction.cancelSleep)), contains('没有'));
    lease.release(restore: true);
    await event(t, 'updateStatus', 'playing');
    await t.pump(const Duration(seconds: 6));
    expect(args('pause'), hasLength(1));
    await say(t, const VoiceCommand(VoiceAction.sleep, seconds: 7200));
    await close(t);
  });
}
