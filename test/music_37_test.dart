import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_living.dart' show loadLivingFonts;
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/music_deck.dart';
import 'package:ghosten_player/pages_tv/living/music_lyrics.dart';
import 'package:ghosten_player/pages_tv/living/music_room.dart';
import 'package:ghosten_player/pages_tv/living/netease_music.dart';
import 'package:ghosten_player/pages_tv/living/trial.dart';
import 'package:ghosten_player/pages_tv/living/voice_surface.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

const vault = MethodChannel('living/vault');
const player = MethodChannel('com.ghosten.player/player');
const ok = LogicalKeyboardKey.select;
const right = LogicalKeyboardKey.arrowRight;
const left = LogicalKeyboardKey.arrowLeft;
const up = LogicalKeyboardKey.arrowUp;
const down = LogicalKeyboardKey.arrowDown;
const back = LogicalKeyboardKey.escape;
const menu = LogicalKeyboardKey.contextMenu;

MusicAccount account(int i) => MusicAccount(i, i == 1 ? '小满' : '林夏', null, {'MUSIC_U': 'demo$i'});
const names = ['晨雾', '远山', '需单独购买', '仅试听', '未知权限', '环行', '雨后', '海湾', '玻璃塔', '白帆'];
MusicMap tracks(Iterable<int> ids) => {
  'code': 200,
  'songs': [
    for (final i in ids)
      {
        'id': i,
        'name': names.elementAtOrNull(i - 1) ?? '未命名 $i',
        'dt': 208000,
        'ar': [
          {'name': i.isEven ? '南枝' : '滨海乐团'},
        ],
        'al': {'name': names.elementAtOrNull(i - 1) ?? '合辑'},
      },
  ],
  'privileges': [
    for (final i in ids.toList().reversed)
      if (i != 5)
        {
          'id': i,
          'fee': i == 2 || i == 3 ? 1 : 0,
          'pl': i == 3 || i >= 1000 ? 0 : 320000,
          'st': 0,
          if (i == 4) 'freeTrialInfo': {'end': 30},
        },
  ],
};
MusicResponse response(MusicMap data, {Map<String, String> cookies = const {}}) => (data: data, cookies: cookies);

class _Catalog {
  int checks = 0, resolves = 0, code = 801;
  final denied = <int>{};
  final failures = <String, MusicFault>{};
  final requests = <String>[];
  Completer<MusicResponse>? lateCheck, lateLogin;
  bool silent = false;
  String? wordTrack;
  Completer<MusicResponse>? lateRank;
  late final api = NetEaseCatalog(request: send, browser: browser);

  Future<MusicResponse> browser(String op, int id) async {
    requests.add('web-$op');
    if (op == 'open' || op == 'openPhone') return response({'state': 'open'});
    if (op == 'close') return response({'state': 'closed'});
    expect(op, 'poll');
    checks++;
    if (lateCheck != null) return lateCheck!.future;
    return switch (code) {
      98 => response({'state': 'phone_loading'}),
      99 => response({'state': 'phone_ready'}),
      100 => response({'state': 'connecting'}),
      101 => response({'state': 'rendering'}),
      102 => response({'state': 'ready'}),
      103 => throw MusicFault.websiteTimeout,
      104 => response({'state': 'preparing'}),
      105 => response({'state': 'original'}),
      801 => response({'state': 'waiting'}),
      802 => response({'state': 'scanned'}),
      803 => response({'state': 'approved'}, cookies: {'MUSIC_U': 'demo2'}),
      800 => throw MusicFault.expired,
      8821 => throw MusicFault.refused,
      -462 => throw MusicFault.challenge,
      429 => throw MusicFault.busy,
      _ => throw MusicFault.unavailable,
    };
  }

  Future<MusicResponse> send(String route, Map<String, String> fields, Map<String, String> session) async {
    requests.add(route);
    if (failures[route] case final error?) throw error;
    final u = session['MUSIC_U'] == 'demo2' ? 2 : 1;
    if (!(session['MUSIC_U']?.startsWith('demo') ?? false)) throw MusicFault.expired;
    switch (route) {
      case 'nuser/account/get':
        if (lateLogin != null && u == 2) return lateLogin!.future;
        return response({
          'code': 200,
          'profile': {'userId': u, 'nickname': account(u).name},
        });
      case 'user/playlist':
        return response({
          'code': 200,
          'playlist': [
            {'id': 101, 'name': '细雨时分'},
            {'id': 102, 'name': '夜航'},
          ],
        });
      case 'song/like/get':
        return response({
          'code': 200,
          'ids': u == 1 ? [1, 2, 3, 4, 5, 6, 7, 8, 9, 10] : [7, 8],
        });
      case 'playlist/list':
        return response({
          'code': 200,
          'playlists': [
            {'id': 103, 'name': '新鲜乐声'},
          ],
        });
      case 'play-record/song/list':
        return response({
          'code': 200,
          'data': {
            'list': [
              for (final i in [6, 7, 2, 3, 4, 9]) {'resourceId': i},
            ],
          },
        });
      case 'album/new':
        return response({
          'code': 200,
          'albums': [
            {'id': 111, 'name': '新专辑测试'},
          ],
        });
      case 'toplist':
        if (lateRank != null) return lateRank!.future;
        return response({
          'code': 200,
          'list': [
            {'id': 99, 'name': '新歌榜'},
          ],
        });
      case 'artist/sublist':
      case 'album/sublist':
        return response({
          'code': 200,
          'data': [
            {'id': 333, 'name': '收藏记录'},
          ],
        });
      case 'v3/song/detail':
        final ids = (jsonDecode(fields['c']!) as List).cast<MusicMap>().map((r) => r['id'] as int);
        return response(tracks(ids));
      case 'v6/playlist/detail':
        return response({
          'code': 200,
          'playlist': {
            'trackIds': [
              for (int i = 1; i < 174; i++) {'id': i},
            ],
          },
        });
      case 'v3/discovery/recommend/songs':
        return response({
          'code': 200,
          'data': {
            'dailySongs': [
              {'id': 2},
            ],
          },
        });
      case 'v1/radio/get':
        return response({
          'code': 200,
          'data': [
            {'id': 7},
            {'id': 2},
          ],
        });
      case 'search/get/web':
        return response({
          'code': 200,
          'result': {
            'songs': [
              {'id': 2},
              {'id': 3},
            ],
            'artists': [
              {'name': '滨海乐团', 'id': 1},
            ],
            'albums': [
              {'name': '花房', 'id': 1},
            ],
            'playlists': [
              {'name': '夏天', 'id': 1},
            ],
          },
        });
      case 'radio/like':
        return response({'code': 200});
      case 'song/enhance/player/url':
        resolves++;
        final id = (jsonDecode(fields['ids']!) as List).first as int;
        return response({
          'code': 200,
          'data': [
            {
              'id': id,
              'code': 200,
              'url': 'https://mock.music.126.net/fixture-$id',
              if (denied.contains(id)) 'freeTrialInfo': {'start': 0, 'end': 30},
            },
          ],
        });
      case 'song/lyric':
        return response({
          'code': 200,
          if (wordTrack != null) 'yrc': {'lyric': wordTrack},
          'lrc': {'lyric': silent ? '' : '[00:00.00]序章\n[00:05.00]第一段\n[00:10.00]第二段\n[00:16.00]第三段\n[00:25.00]第四段'},
        });
      default:
        throw StateError('unknown mock route $route');
    }
  }
}

class _Fixtures extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      key.startsWith('assets/living/') ? ByteData.sublistView(File(key).readAsBytesSync()) : rootBundle.load(key);
}

class _Room {
  _Room(this.t);
  final WidgetTester t;
  final key = GlobalKey<MusicRoomState>();
  final frame = GlobalKey();
  final focus = FocusNode();
  final data = <String, String>{};
  final methods = <MethodCall>[];
  final catalog = _Catalog();
  NetEaseCatalog? overrideApi;
  bool failWrite = false;
  int leaves = 0;
  late LivingLibrary lib;
  final shadows = debugDisableShadows;
  Future<void> start({int users = 2, bool corrupt = false}) async {
    if (const bool.fromEnvironment('MUSIC_PREVIEW')) {
      debugDisableShadows = false;
      addTearDown(() {
        debugDisableShadows = shadows;
      });
    }
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    SharedPreferences.setMockInitialValues({});
    lib = LivingLibrary(await SharedPreferences.getInstance());
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(vault, (c) async {
      if (c.method == 'read') return data[c.arguments];
      if (c.method == 'write') {
        if (failWrite) throw PlatformException(code: 'storage');
        final args = c.arguments as Map;
        data[args['key'] as String] = args['value'] as String;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(player, (call) async {
      methods.add(call);
      return call.method == 'canPip' ? false : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(vault, null);
      messenger.setMockMethodCallHandler(player, null);
      t.view.reset();
      focus.dispose();
    });
    if (users > 0) {
      final v = MusicAccounts();
      await v.restore();
      for (int i = 1; i <= users; i++) {
        await v.select(account(i), () => true);
      }
      if (users > 1) await v.select(account(2), () => true);
      await v.select(account(1), () => true);
    }
    if (corrupt) data[MusicAccounts.key] = 'broken';
    if (const bool.fromEnvironment('MUSIC_PREVIEW')) await t.runAsync(() => loadLivingFonts(_Fixtures()));
    await mount();
  }

  Future<void> mount({bool active = true}) async {
    await t.pumpWidget(
      DefaultAssetBundle(
        bundle: _Fixtures(),
        child: MaterialApp(
          home: RepaintBoundary(
            key: frame,
            child: MusicRoom(
              key: key,
              library: lib,
              active: active,
              panelFocus: focus,
              onHeader: () {
                leaves++;
              },
              catalog: overrideApi ?? catalog.api,
            ),
          ),
        ),
      ),
    );
    focus.requestFocus();
    await t.pumpAndSettle();
  }

  Future<void> close() async {
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    expect(methods.where((m) => m.method.toLowerCase().contains('volume')), isEmpty);
    debugDisableShadows = shadows;
    expect(t.takeException(), isNull);
  }

  Future<void> press(List<LogicalKeyboardKey> keys) async {
    for (final k in keys) {
      await t.sendKeyEvent(k);
      await t.pumpAndSettle();
    }
  }

  Future<void> hold() async {
    await t.sendKeyDownEvent(ok);
    await t.pump(const Duration(milliseconds: 550));
    await t.sendKeyUpEvent(ok);
    await t.pumpAndSettle();
  }

  Future<void> signal(String name, Object value) async {
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      player.name,
      player.codec.encodeMethodCall(MethodCall(name, value)),
      (_) {},
    );
    await t.pump();
  }

  Future<void> play() async {
    await press([right, ok, ok]);
    expect(methods.map((e) => e.method), contains('play'));
    await signal('duration', 208000);
    await signal('updateStatus', 'playing');
  }

  Future<void> snap(String name) async {
    if (!const bool.fromEnvironment('MUSIC_PREVIEW')) return;
    await t.pumpAndSettle();
    await _saveFrame('build/music38/$name.png', 1.5);
  }

  Future<void> _saveFrame(String path, double ratio) async {
    await t.runAsync(() async {
      final boundary = frame.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: ratio);
      final b = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final file = File(path);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(b!.buffer.asUint8List());
    });
  }
}

void main() {
  test('positive grant beats VIP fee, never show unknown, withdrawn or trial', () {
    final data = tracks([1, 2, 3, 4, 5, 6]);
    expect(NetEaseCatalog.authorized(data, [4, 5, 3, 2, 1, 6]).map((s) => s.id), [2, 1, 6]);
    expect(NetEaseCatalog.playable({'id': 1, 'pl': 1, 'st': -1}), isFalse);
    expect(NetEaseCatalog.playable({'id': 1, 'st': 0, 'trialMode': true, 'pl': 1}), isFalse);
    expect(NetEaseCatalog.playable({'id': 1, 'st': 0, 'noCopyrightRcmd': {}, 'pl': 1}), isFalse);
    expect(() => NetEaseCatalog.authorized({'songs': []}, [1]), throwsA(MusicFault.invalid));
    expect(musicImage('https://p1.music.126.net.bad.com/a'), isNull);
    expect(musicImage('http://p1.music.126.net/a?private=1'), isNot(contains('private')));
  });
  test('empty batches, timeouts and retry preserve the page boundary', () async {
    final c = _Catalog(), p = MusicPages([...List.generate(120, (i) => 1000 + i), 1, 3, 2]);
    c.failures['v3/song/detail'] = MusicFault.offline;
    await expectLater(p.next(c.api, account(1)), throwsA(MusicFault.offline));
    expect(p.offset, 0);
    c.failures.clear();
    expect((await p.next(c.api, account(1))).map((s) => s.id), [1, 2]);
    expect(p.more, isFalse);
  });
  test('music commands stay out of film and partial intent parsing', () {
    expect(musicIntent('请放我喜欢的音乐。'), 'likes');
    expect(musicIntent('下一首'), isNull);
    expect(musicIntent('下一首', inRoom: true), 'next');
    expect(musicIntent('播放电影测试', inRoom: true), isNull);
    expect(musicIntent('听晨雾'), 'play:晨雾');
    expect(musicIntent('搜索露台', inRoom: true), 'find:露台');
    expect(musicIntent('切换音乐账号', inRoom: true), 'users');
  });
  test('clock cannot fast-forward into cinema on seek or a gap', () {
    final clock = MusicIdle();
    for (int i = 1; i < 12; i++) {
      expect(clock.advance(Duration(seconds: i), seconds: 12), isFalse);
    }
    expect(clock.advance(const Duration(seconds: 95), seconds: 12), isFalse);
    expect(clock.advance(const Duration(seconds: 96), seconds: 12), isFalse);
  });

  testWidgets('catalog surfaces, controls and preview never fetch audio on focus', (t) async {
    final r = _Room(t);
    await r.start();
    expect(find.text('小满'), findsOneWidget);
    await r.snap('home');
    await r.press([menu]);
    await r.snap('users');
    await r.press([right, back, right, ok]);
    await r.snap('album');
    expect(find.text('远山'), findsOneWidget);
    for (final name in names.sublist(2, 5)) {
      expect(find.text(name), findsNothing);
    }
    expect(r.catalog.resolves, 0);
    await r.press([down]);
    await r.hold();
    expect(find.text('下一首播放'), findsOneWidget);
    await r.snap('options');
    await r.press([back, ok]);
    await r.signal('updateStatus', 'playing');
    expect(r.catalog.resolves, 1);
    await r.snap('playing');
    await r.press([down, right]);
    await r.snap('controls');
    await r.press([ok, right, right]);
    await r.snap('queue');
    expect(r.catalog.resolves, 1);
    expect(find.text('播放队列'), findsOneWidget);
    await r.press([back, down, ok, down, down]);
    expect(find.text('0:10'), findsOneWidget);
    await r.snap('preview');
    expect(r.methods.where((m) => m.method == 'seekTo'), isEmpty);
    await r.press([ok]);
    expect(r.methods.lastWhere((m) => m.method == 'seekTo').arguments, 10000);
    await r.press([back, up, right, back]);
    expect(r.methods.where((m) => m.method == 'seekTo'), hasLength(1));
    await r.close();
  });
  testWidgets('automatic immersive screen follows actual progress, first arrow only wakes', (t) async {
    final r = _Room(t);
    await r.start();
    await r.play();
    const cinema = ValueKey('music-immersive');
    for (int i = 1; i < 12; i++) {
      await r.signal('position', 1000 * i);
    }
    expect(find.byKey(cinema), findsNothing);
    await r.signal('position', 12000);
    expect(find.byKey(cinema), findsOneWidget);
    await r.snap('immersive');
    await r.press([right]);
    expect(find.byKey(cinema), findsNothing);
    expect(r.catalog.resolves, 1);
    await r.press([ok]);
    await t.pump(const Duration(seconds: 40));
    expect(find.byKey(cinema), findsNothing);
    await r.press([ok]);
    await r.signal('updateStatus', 'playing');
    await r.signal('updateStatus', 'buffering');
    for (int i = 13; i <= 28; i++) {
      await r.signal('position', 1000 * i);
    }
    expect(find.byKey(cinema), findsNothing);
    await r.close();
  });
  testWidgets('VIP revoked after listing skips once and never persists an address', (t) async {
    final r = _Room(t);
    r.catalog.denied.add(1);
    await r.start();
    await r.play();
    expect(r.catalog.resolves, 2);
    expect(find.text('远山'), findsOneWidget);
    await r.press([back]);
    expect(find.text('晨雾'), findsNothing);
    final raw = r.data[MusicAccounts.key]!;
    expect(raw, isNot(contains('music.126.net')));
    expect(raw, isNot(contains('远山')));
    await r.close();
  });
  testWidgets('switch failure and a late account response keep old playback and identity', (t) async {
    final r = _Room(t);
    await r.start();
    await r.play();
    await r.press([back, menu, right]);
    r.catalog.failures['nuser/account/get'] = MusicFault.offline;
    await r.press([ok]);
    expect(find.text(MusicFault.offline.message), findsOneWidget);
    r.catalog.failures.clear();
    final pending = r.catalog.lateLogin = Completer<MusicResponse>();
    await r.press([ok, back]);
    pending.complete(
      response({
        'code': 200,
        'profile': {'userId': 2, 'nickname': '林夏'},
      }),
    );
    await t.pumpAndSettle();
    expect(r.methods.where((c) => c.method == 'pause'), isEmpty);
    final verify = MusicAccounts();
    await verify.restore();
    expect(verify.current?.id, 1);
    await r.close();
  });
  testWidgets('multiple A B A cycles persist the correct account, settings and queue without resuming', (t) async {
    final r = _Room(t);
    await r.start();
    await r.play();
    await r.signal('position', 7000);
    await r.press([back]);
    for (int i = 0; i < 5; i++) {
      await r.press([menu, right, ok]);
      expect(find.text('林夏'), findsOneWidget);
      await r.press([menu, left, ok]);
      expect(find.text('小满'), findsOneWidget);
    }
    final v = MusicAccounts();
    await v.restore();
    expect(v.current!.id, 1);
    expect(v.saved!['ms'], 7000);
    expect(r.catalog.resolves, 1);
    expect(find.text('继续收听'), findsOneWidget);
    await v.settings(lyrics: false, pinned: [const MusicShelf('p66', '安静')]);
    await v.select(account(2), () => true);
    expect(v.pins, isEmpty);
    expect(v.showLyrics, isTrue);
    await v.select(account(1), () => true);
    expect(v.pins.single.title, '安静');
    expect(v.showLyrics, isFalse);
    await r.close();
  });
  testWidgets('Phone controller and official TV fallback have distinct focus, back and click paths', (t) async {
    final r = _Room(t);
    const launch = MethodChannel('living/launch');
    final calls = <MethodCall>[];
    final messenger = t.binding.defaultBinaryMessenger;
    await r.start(users: 0);
    messenger.setMockMethodCallHandler(launch, (call) async {
      calls.add(call);
      return calls.length > 1;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(launch, null));
    await r.press([menu, right]);
    expect(find.text('手机触控'), findsOneWidget);
    expect(find.text('网易云 TV 版'), findsOneWidget);
    await r.snap('pad-accounts');
    await r.hold();
    expect(r.catalog.requests, isNot(contains('web-openPhone')));
    await r.press([ok]);
    expect(r.catalog.requests.where((s) => s == 'web-openPhone'), hasLength(1));
    expect(r.catalog.requests, isNot(contains('web-open')));
    await r.press([back]);
    expect(find.text('用手机相机扫码，遥控电视上的登录页'), findsOneWidget);
    await r.press([right]);
    expect(find.text('打开独立应用，用网易云音乐扫码。账号单独管理'), findsOneWidget);
    await r.hold();
    expect(calls, isEmpty);
    await r.press([ok]);
    expect(calls.single.method, 'open');
    expect(calls.single.arguments, 'com.netease.cloudmusic.tv');
    expect(find.text('请在电视应用商店安装或启用网易云音乐 TV 版'), findsOneWidget);
    await r.press([left, right, ok]);
    expect(calls, hasLength(2));
    expect(r.catalog.requests.where((s) => s == 'web-openPhone'), hasLength(1));
    expect(r.data[MusicAccounts.key], isNull);
    await r.close();
  });

  testWidgets('Many music accounts still expose both actions and keep the active account', (t) async {
    final r = _Room(t);
    await r.start(users: 5);
    await r.press([menu, right, right, right, right, right, right, right]);
    expect(find.text('打开独立应用，用网易云音乐扫码。账号单独管理'), findsOneWidget);
    await r.snap('pad-accounts-full');
    await r.press([left, ok, back, back]);
    final v = MusicAccounts();
    await v.restore();
    expect(v.current?.id, 1);
    expect(v.accounts, hasLength(5));
    await r.close();
  });

  testWidgets('OK opens the official mobile page, its own dialog focus survives, fresh grant verifies once', (t) async {
    final r = _Room(t);
    await r.start(users: 0);
    await r.press([menu]);
    expect(find.text('确定用手机号登录，长按确定扫码'), findsOneWidget);
    await r.press([ok]);
    expect(r.catalog.requests, contains('web-openPhone'));
    expect(r.catalog.requests, isNot(contains('web-open')));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    for (final code in [98, 99]) {
      r.catalog.code = code;
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      expect(find.byType(QrImageView), findsNothing);
      expect(r.data[MusicAccounts.key], isNull);
    }
    expect(find.text('请在网易云页面完成登录'), findsOneWidget);
    r.catalog.code = 803;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    final v = MusicAccounts();
    await v.restore();
    expect(v.current?.id, 2);
    expect(r.catalog.requests.where((s) => s == 'web-close'), hasLength(1));
    expect(r.catalog.requests.where((s) => s.startsWith('login/')), isEmpty);
    await r.close();
  });

  testWidgets('Mobile timeout retry stays mobile, actual pause cancels before a late grant', (t) async {
    final r = _Room(t);
    await r.start(users: 0);
    await r.press([menu, ok]);
    r.catalog.code = 103;
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(find.text('重新打开'), findsOneWidget);
    await r.press([ok]);
    expect(r.catalog.requests.where((s) => s == 'web-openPhone'), hasLength(2));
    final late = r.catalog.lateCheck = Completer<MusicResponse>();
    await t.pump(const Duration(seconds: 2));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await t.pump();
    late.complete(response({'state': 'approved'}, cookies: {'MUSIC_U': 'demo2'}));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(r.data[MusicAccounts.key], isNull);
    expect(r.catalog.requests.where((s) => s == 'web-close'), hasLength(2));
    await r.close();
  });

  test('Mobile login never falls through to QR, times out without sliding, and rejects an empty grant', () async {
    final direct = NetEaseCatalog.directProbe(request: (_, _, _) async => throw StateError('unexpected qr'));
    await expectLater(direct.begin(phone: true), throwsA(MusicFault.unavailable));
    var state = 'phone_ready';
    final api = NetEaseCatalog(browser: (op, id) async => response({'state': op == 'openPhone' ? 'open' : state}));
    final pair = await api.begin(phone: true);
    final end = pair.until;
    try {
      expect(pair.qrUrl, isNull);
      await api.check(pair);
      expect(pair.formReady, isTrue);
      expect(pair.until, end);
      for (final invalid in ['ready', 'scanned', 'scripts', 'approved']) {
        state = invalid;
        await expectLater(api.check(pair), throwsA(MusicFault.website));
        expect(pair.confirmed, isFalse);
      }
    } finally {
      pair.cancel();
      await Future<void>.delayed(Duration.zero);
    }
  });

  testWidgets('Official QR is offered only after layout, never on open or first commit', (t) async {
    final r = _Room(t);
    await r.start(users: 0);
    await r.press([menu]);
    await r.hold();
    for (final code in [100, 101, 104, 105, 102]) {
      r.catalog.code = code;
      await t.pump(const Duration(seconds: 2));
      await t.pump();
      expect(find.text('请用网易云音乐 App 扫码'), code == 102 ? findsOneWidget : findsNothing);
    }
    await r.press([back]);
    expect(find.text('请用网易云音乐 App 扫码'), findsNothing);
    expect(r.catalog.requests.where((s) => s == 'web-close'), hasLength(1));
    expect(r.data[MusicAccounts.key], isNull);
    await r.close();
  });

  testWidgets('Page timeout clears the visit, stops polling and OK starts just one new visit', (t) async {
    final r = _Room(t);
    await r.start(users: 0);
    await r.press([menu]);
    await r.hold();
    r.catalog.code = 103;
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(find.text(MusicFault.websiteTimeout.message), findsOneWidget);
    expect(find.text('重新打开'), findsOneWidget);
    expect(r.catalog.requests.where((s) => s == 'web-close'), hasLength(1));
    await t.pump(const Duration(seconds: 12));
    expect(r.catalog.checks, 1);
    r.catalog.code = 102;
    await r.press([ok]);
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(r.catalog.requests.where((s) => s == 'web-open'), hasLength(2));
    expect(find.text('请用网易云音乐 App 扫码'), findsOneWidget);
    expect(r.data[MusicAccounts.key], isNull);
    await r.press([back, back]);
    await r.close();
  });

  test('An uncropped official page is neither a measured crop nor a grant', () async {
    final rows = <Map<String, dynamic>>[];
    Trial.testSink = rows.add;
    addTearDown(Trial.reset);
    final catalog = _Catalog();
    final pair = await catalog.api.begin();
    addTearDown(pair.cancel);
    addTearDown(catalog.api.close);
    for (final code in [104, 105, 105]) {
      catalog.code = code;
      final result = await catalog.api.check(pair);
      expect(result.account, isNull);
      expect(result.scanned, isFalse);
      expect(pair.formReady || pair.confirmed, isFalse);
    }
    final scenes = rows.where((r) => r['event'] == 'auth').map((r) => (r['metrics'] as Map)['scene']);
    expect(scenes, [5, 12, 13, 13]);
    catalog.code = 803;
    final result = await catalog.api.check(pair);
    expect(result.account?.id, 2);
    expect(pair.confirmed, isTrue);
    expect(catalog.requests.where((s) => s == 'web-open'), hasLength(1));
    expect(jsonEncode(rows), isNot(matches('MUSIC_U|demo2')));
  });

  test('A slow website cannot consume or renew the phone scan window', () async {
    final c = _Catalog();
    final reply = <String, dynamic>{'state': 'login_frame'};
    final api = NetEaseCatalog(
      request: c.send,
      browser: (op, id) async {
        if (op == 'open') return response({'state': 'open'});
        if (op == 'close') return response({'state': 'closed'});
        return response({...reply});
      },
    );
    final pair = await api.begin();
    try {
      final initial = pair.until;
      expect(initial.difference(DateTime.now()).inSeconds, inInclusiveRange(145, 150));
      await api.check(pair);
      final outer = pair.until;
      expect(outer.difference(initial), const Duration(seconds: 310));
      await api.check(pair);
      expect(pair.until, outer);
      reply.addAll({'state': 'preparing', 'scanMs': 97000});
      await api.check(pair);
      final end = pair.until;
      expect(end.difference(DateTime.now()).inSeconds, inInclusiveRange(93, 97));
      reply.addAll({'state': 'ready', 'scanMs': 150000});
      expect((await api.check(pair)).account, isNull);
      expect(pair.until, end);
      expect(pair.formReady && !pair.confirmed, isTrue);
      reply
        ..remove('scanMs')
        ..['state'] = 'scripts';
      await api.check(pair);
      expect(pair.until, end);
      reply['scanMs'] = 0;
      await expectLater(api.check(pair), throwsA(MusicFault.expired));
    } finally {
      pair.cancel();
      await Future<void>.delayed(Duration.zero);
      api.close();
      c.api.close();
    }
  });

  test('Official login logs bounded phases and fails closed on a native timeout', () async {
    final rows = <Map<String, dynamic>>[];
    Trial.testSink = rows.add;
    addTearDown(Trial.reset);
    const bridge = MethodChannel('living/music-web');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final phases =
        ['clearing', 'connecting', 'document', 'assets', 'scripts', 'login_frame', 'rendering', 'timeout'].iterator;
    messenger.setMockMethodCallHandler(bridge, (call) async {
      if (call.method == 'open') return {'state': 'open'};
      if (call.method == 'close') return {'state': 'closed'};
      expect(phases.moveNext(), isTrue);
      return {
        'state': phases.current,
        'session': {'MUSIC_U': 'not-an-approval'},
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
    final api = NetEaseCatalog(request: (_, _, _) => throw StateError('unexpected identity'));
    final pair = await api.begin();
    try {
      for (var i = 0; i < 7; i++) {
        expect((await api.check(pair)).account, isNull);
        expect(pair.formReady, isFalse);
      }
      await expectLater(api.check(pair), throwsA(MusicFault.websiteTimeout));
      expect(pair.confirmed, isFalse);
      final events = rows.where((r) => r['event'] == 'auth');
      expect(events.map((r) => (r['metrics'] as Map)['scene']), [5, 9, 10, 14, 15, 16, 17, 11, 6]);
      expect(events.last['status'], 'timeout');
      expect((events.last['metrics'] as Map)['reason'], 12);
      expect(jsonEncode(rows), isNot(matches('MUSIC_U|not-an-approval')));
    } finally {
      pair.cancel();
      await Future<void>.delayed(Duration.zero);
    }
  });

  test('Website stage failures terminate the correct visit and never approve a session', () async {
    final rows = <Map<String, dynamic>>[];
    Trial.testSink = rows.add;
    addTearDown(Trial.reset);
    const bridge = MethodChannel('living/music-web');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
    final api = NetEaseCatalog(request: (_, _, _) => throw StateError('unexpected identity'));
    addTearDown(api.close);
    for (final (state, fault, code) in [
      ('connect_timeout', MusicFault.connectTimeout, 13),
      ('page_timeout', MusicFault.pageTimeout, 14),
      ('script_timeout', MusicFault.scriptTimeout, 15),
      ('form_timeout', MusicFault.formTimeout, 16),
      ('connect_error', MusicFault.connectError, 17),
      ('secure_error', MusicFault.secureError, 18),
    ]) {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(bridge, (call) async {
        calls.add(call.method);
        if (call.method == 'open') return {'state': 'open'};
        if (call.method == 'close') return {'state': 'closed'};
        return {
          'state': state,
          'session': {'MUSIC_U': 'not-an-approval'},
        };
      });
      final pair = await api.begin();
      await expectLater(api.check(pair), throwsA(fault));
      expect(pair.confirmed || pair.formReady, isFalse);
      expect(fault.reopen && !fault.resumable, isTrue);
      final event = rows.lastWhere((r) => r['event'] == 'auth');
      expect((event['metrics'] as Map)['reason'], code);
      expect(event['status'], code <= 16 ? 'timeout' : 'error');
      pair.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(calls, ['open', 'poll', 'close']);
    }
    expect(jsonEncode(rows), isNot(matches('MUSIC_U|not-an-approval')));
  });

  testWidgets('Diagnostic transport only: scan hides the key, grant verifies before commit', (t) async {
    final r = _Room(t);
    const key = 'isolated-key-for-fixture';
    var polls = 0;
    r.overrideApi = NetEaseCatalog.directProbe(
      request: (route, fields, session) async {
        if (route.startsWith('login/')) {
          expect(session, isEmpty);
          expect(fields['type'], '3');
          if (route == 'login/qrcode/unikey') {
            return response({'code': 200, 'unikey': key}, cookies: {'MUSIC_U': 'stale'});
          }
          expect(fields['key'], key);
          final status = [801, 802, 803][polls++];
          return response({'code': status}, cookies: {'MUSIC_U': status == 803 ? 'granted' : 'stale'});
        }
        if (route == 'nuser/account/get') {
          expect(session, {'MUSIC_U': 'granted'});
          return response({
            'code': 200,
            'account': {'id': 1},
            'profile': {'userId': 1, 'nickname': 'fixture'},
          });
        }
        return r.catalog.send(route, fields, session);
      },
    );
    await r.start(users: 0);
    await r.press([menu]);
    await r.hold();
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.text('请用网易云音乐 App 扫码'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await t.pump(const Duration(seconds: 2));
      await t.pump();
      if (i == 1) {
        expect(find.byType(QrImageView), findsNothing);
        expect(find.text('请在手机上确认'), findsOneWidget);
        expect(r.data.values.join(), isNot(contains('granted')));
      }
    }
    await t.pumpAndSettle();
    expect(polls, 3);
    expect(r.data[MusicAccounts.key], contains('granted'));
    expect(r.data.values.join(), isNot(contains(key)));
  });

  test('Direct QR expiration, refusal, absent grant and stale callbacks never switch accounts', () async {
    for (final entry
        in {800: MusicFault.expired, 8821: MusicFault.refused, 803: MusicFault.noGrant, 429: MusicFault.busy}.entries) {
      final api = NetEaseCatalog.directProbe(
        request: (route, fields, session) async {
          if (route.endsWith('unikey')) return response({'code': 200, 'unikey': 'isolated-test-only'});
          expect(route, 'login/qrcode/client/login');
          return response({'code': entry.key});
        },
      );
      final pair = await api.begin();
      await expectLater(api.check(pair), throwsA(entry.value));
      pair.cancel();
      expect(pair.qrUrl, isNull);
      await Future<void>.delayed(Duration.zero);
      await expectLater(api.check(pair), throwsA(MusicFault.cancelled));
      api.close();
    }
  });

  testWidgets('QR cancellation, expiration, renewal, deduplication and confirmed local removal', (t) async {
    final r = _Room(t);
    await r.start(users: 0);
    await r.press([menu]);
    await r.hold();
    expect(find.text('正在连接网易云音乐…'), findsOneWidget);
    r.catalog.code = 802;
    await t.pump(const Duration(seconds: 2));
    await t.pump();
    expect(find.text('请在手机上确认'), findsOneWidget);
    await r.press([back, back]);
    await t.pump(const Duration(seconds: 5));
    expect(r.catalog.checks, 1);
    r.catalog.code = 800;
    await r.press([menu]);
    await r.hold();
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(find.text('二维码已过期'), findsOneWidget);
    r.catalog.code = 803;
    await r.press([ok]);
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(find.text('林夏'), findsOneWidget);
    await r.press([menu, right]);
    await r.hold();
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    final v = MusicAccounts();
    await v.restore();
    expect(v.accounts, hasLength(1));
    await r.press([menu]);
    await r.hold();
    await r.press([right, ok]);
    await v.restore();
    expect(v.current, isNull);
    expect(v.accounts, isEmpty);
    await r.close();
  });
  testWidgets('QR retry keeps a phone confirmation through a failed profile request', (t) async {
    final r = _Room(t);
    await r.start(users: 0);
    await r.press([menu]);
    await r.hold();
    r.catalog.code = 802;
    await t.pump(const Duration(seconds: 2));
    await t.pump();
    expect(find.text('请在手机上确认'), findsOneWidget);
    r.catalog.code = 803;
    r.catalog.failures['nuser/account/get'] = MusicFault.offline;
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(r.data[MusicAccounts.key], isNull);
    r.catalog.failures.clear();
    await t.pump(const Duration(seconds: 4));
    await t.pumpAndSettle();
    expect(find.text('林夏'), findsOneWidget);
    expect(r.catalog.checks, 2);
    expect(r.catalog.requests.where((s) => s == 'web-open'), hasLength(1));
    await r.close();
  });

  test('Official browser only hands off a fresh grant, no direct QR API or private telemetry', () async {
    final rows = <Map<String, dynamic>>[];
    Trial.testSink = rows.add;
    addTearDown(Trial.reset);
    const bridge = MethodChannel('living/music-web');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final visits = <int>[], closed = <int>[];
    var probes = 0, identities = 0;
    messenger.setMockMethodCallHandler(bridge, (call) async {
      final id = call.arguments as int;
      if (call.method == 'open') {
        visits.add(id);
        return {
          'state': 'open',
          'session': {'MUSIC_U': 'unexpected'},
        };
      }
      expect(id, visits.last);
      if (call.method == 'close') {
        closed.add(id);
        return {'state': 'closed'};
      }
      expect(call.method, 'poll');
      if (++probes == 1) {
        return {
          'state': 'waiting',
          'session': {'MUSIC_U': 'unconfirmed'},
        };
      }
      if (probes == 2) return {'state': 'ready'};
      return {
        'state': 'approved',
        'session': {'MUSIC_U': 'test-only', 'NMTID': 'anon-$id', 'unrelated': 'other'},
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
    final api = NetEaseCatalog(
      request: (route, fields, session) async {
        identities++;
        expect(route, 'nuser/account/get');
        expect(session, {'MUSIC_U': 'test-only', 'NMTID': 'anon-${visits.last}'});
        return response({
          'code': '200',
          'account': {'id': 2},
          'profile': {'userId': 2, 'nickname': 'fixture-name'},
        });
      },
    );
    final first = await api.begin();
    await expectLater(api.begin(), throwsA(MusicFault.website));
    expect((await api.check(first)).account, isNull);
    expect(identities, 0);
    first.cancel();
    await expectLater(api.check(first), throwsA(MusicFault.cancelled));
    await Future<void>.delayed(Duration.zero);
    final second = await api.begin();
    expect((await api.check(second)).account, isNull);
    expect(identities, 0);
    expect((await api.check(second)).account!.id, 2);
    expect(visits.toSet(), hasLength(2));
    second.cancel();
    await Future<void>.delayed(Duration.zero);
    expect(closed, visits);
    expect(identities, 1);
    final events = rows.where((r) => r['event'] == 'auth');
    expect(events.map((r) => (r['metrics'] as Map<String, num>)['scene']), [5, 6, 5, 7, 8, 3]);
    expect(events.take(5).every((r) => !(r['metrics'] as Map).containsKey('code')), isTrue);
    expect(jsonEncode(rows), isNot(matches('demo-key|test-only|fixture-name|anon-|MUSIC_U|NMTID')));
  });

  test('Cancellation while opening releases the correct window only after cleanup', () async {
    final ready = Completer<MusicResponse>(), cleanup = Completer<MusicResponse>();
    final calls = <String>[];
    final api = NetEaseCatalog(
      browser: (op, id) async {
        calls.add(op);
        if (op == 'close') return cleanup.future;
        return ready.future;
      },
    );
    late MusicPair active;
    final pending = api.begin(onStarting: (pair) => active = pair);
    active.cancel();
    ready.complete(response({'state': 'open'}));
    await expectLater(pending, throwsA(MusicFault.cancelled));
    await expectLater(api.begin(), throwsA(MusicFault.website));
    expect(calls, ['open', 'close']);
    cleanup.complete(response({'state': 'closed'}));
    await Future<void>.delayed(Duration.zero);
    final next = await api.begin();
    next.cancel();
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['open', 'close', 'open', 'close']);
  });

  test('WebView errors and malformed grants are terminal and never reach a profile call', () async {
    var opens = 0, identities = 0;
    final api = NetEaseCatalog(
      browser: (op, id) async {
        if (op == 'open') return response({'state': ++opens == 1 ? 'error' : 'open'});
        if (op == 'close') return response({'state': 'closed'});
        return response({'state': 'approved'}, cookies: {'MUSIC_U': 'bad;value'});
      },
      request: (route, fields, session) async {
        identities++;
        throw MusicFault.different;
      },
    );
    await expectLater(api.begin(), throwsA(MusicFault.website));
    final pair = await api.begin();
    await expectLater(api.check(pair), throwsA(MusicFault.invalid));
    expect(identities, 0);
    pair.cancel();
  });

  test('QR cookies require valid scope and authorization', () {
    expect(
      MusicHttp.responseCookies([
        'other=broken; expires=not-a-date',
        'MUSIC_U=demo-session; Path=/; Domain=.music.163.com; Secure; HttpOnly',
        '__csrf=demo-csrf; Path=/; Domain=interface.music.163.com',
        'NMTID=bad; Domain=something.example',
        'MUSIC_A_T=expired; Max-Age=0',
        '__clientId=other-path; Path=/wrong',
      ], host: MusicHttp.clientHost),
      {'MUSIC_U': 'demo-session', '__csrf': 'demo-csrf'},
    );
  });

  test('QR waits for a full credential, then refuses mismatched account data', () async {
    int check = 0, profiles = 0;
    final api = NetEaseCatalog(
      browser: (op, id) async {
        if (op == 'open') return response({'state': 'open'});
        if (op == 'close') return response({'state': 'closed'});
        check++;
        return response({'state': 'approved'}, cookies: check == 1 ? {} : {'MUSIC_U': 'fixture'});
      },
      request: (route, fields, session) async {
        profiles++;
        return response({
          'code': 200,
          'account': {'id': 1},
          'profile': {'userId': 2, 'nickname': 'profile'},
        });
      },
    );
    final pair = await api.begin();
    await expectLater(api.check(pair), throwsA(MusicFault.pending));
    expect(profiles, 0);
    await expectLater(api.check(pair), throwsA(MusicFault.different));
    expect(check, 2);
    expect(profiles, 1);
  });

  testWidgets('QR challenge or denial stops polling and does not issue another code on OK', (t) async {
    final r = _Room(t);
    await r.start(users: 0);
    for (final code in [-462, 8821, 429]) {
      r.catalog.code = code;
      await r.press([menu]);
      await r.hold();
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      final label =
          code == -462
              ? MusicFault.challenge
              : code == 8821
              ? MusicFault.refused
              : MusicFault.busy;
      expect(find.text(label.message), findsOneWidget);
      expect(find.text(MusicFault.offline.message), findsNothing);
      expect(find.text('正在连接网易云音乐…'), findsNothing);
      final requests = r.catalog.requests.length;
      await t.pump(const Duration(seconds: 20));
      await r.press([ok]);
      expect(find.text('选择音乐账号'), findsOneWidget);
      expect(r.catalog.requests, hasLength(requests));
      await r.press([back]);
    }
    expect(r.data[MusicAccounts.key], isNull);
    await r.close();
  });

  testWidgets('QR unknown responses back off then one OK continues the same session', (t) async {
    final r = _Room(t);
    await r.start(users: 0);
    await r.press([menu]);
    await r.hold();
    r.catalog.code = 555;
    for (final seconds in [2, 2, 4, 8, 18]) {
      await t.pump(Duration(seconds: seconds));
      await t.pumpAndSettle();
    }
    expect(r.catalog.checks, 4);
    expect(find.text('继续登录'), findsOneWidget);
    r.catalog.code = 803;
    await r.press([ok]);
    await t.pumpAndSettle();
    expect(r.catalog.requests.where((s) => s == 'web-open'), hasLength(1));
    expect(r.catalog.checks, 5);
    expect(find.text('林夏'), findsOneWidget);
    await r.close();
  });

  testWidgets('QR confirmed then back, expiry or storage failure never adopts a stale account', (t) async {
    final r = _Room(t);
    await r.start(users: 0);
    r.catalog.code = 803;
    final waiting = r.catalog.lateLogin = Completer<MusicResponse>();
    await r.press([menu]);
    await r.hold();
    await t.pump(const Duration(seconds: 2));
    await t.pump();
    expect(find.text('正在核验账号…'), findsOneWidget);
    await r.press([back, back]);
    waiting.complete(
      response({
        'code': 200,
        'profile': {'userId': 2, 'nickname': 'fixture'},
      }),
    );
    await t.pumpAndSettle();
    expect(r.data[MusicAccounts.key], isNull);
    r.catalog.lateLogin = null;
    r.failWrite = true;
    await r.press([menu]);
    await r.hold();
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(find.text('继续登录'), findsOneWidget);
    expect(r.data[MusicAccounts.key], isNull);
    r.failWrite = false;
    await r.press([ok]);
    await t.pumpAndSettle();
    expect(find.text('林夏'), findsOneWidget);
    expect(r.catalog.checks, 2);
    final stale = r.catalog.lateCheck = Completer<MusicResponse>();
    await r.press([menu, right]);
    await r.hold();
    expect(find.text('正在连接网易云音乐…'), findsOneWidget);
    await t.pump(const Duration(seconds: 151));
    stale.complete(response({'state': 'approved'}, cookies: {'MUSIC_U': 'demo1'}));
    await t.pumpAndSettle();
    expect(find.text('二维码已过期'), findsOneWidget);
    final saved = MusicAccounts();
    await saved.restore();
    expect(saved.current?.id, 2);
    expect(saved.accounts, hasLength(1));
    await r.close();
  });

  testWidgets('late OAuth reply after dismiss cannot add an account', (t) async {
    final r = _Room(t);
    await r.start(users: 0);
    final reply = r.catalog.lateCheck = Completer<MusicResponse>();
    await r.press([menu, ok]);
    await t.pump(const Duration(seconds: 2));
    await r.press([back, back]);
    reply.complete(response({'state': 'approved'}, cookies: {'MUSIC_U': 'demo2'}));
    await t.pumpAndSettle();
    expect(r.data[MusicAccounts.key], isNull);
    await r.close();
  });
  testWidgets('offline and unreadable vault retain local access with no destructive write', (t) async {
    final r = _Room(t);
    await r.start(corrupt: true);
    await r.press([menu, right, right, ok]);
    expect(find.text('晨雾'), findsOneWidget);
    expect(r.data[MusicAccounts.key], 'broken');
    expect(r.catalog.requests, isEmpty);
    await r.close();
  });
  testWidgets('aborted switch and failed vault commit do not change active account', (t) async {
    final r = _Room(t);
    await r.start();
    r.failWrite = true;
    await r.press([menu, right, ok]);
    expect(find.text(MusicFault.storage.message), findsOneWidget);
    final v = MusicAccounts();
    await v.restore();
    expect(v.current?.id, 1);
    await expectLater(v.select(account(2), () => false), throwsA(MusicFault.cancelled));
    await r.close();
  });
  testWidgets('network retry, voice callback released once and teardown on page exit', (t) async {
    final r = _Room(t);
    await r.start();
    r.catalog.failures['v3/song/detail'] = MusicFault.offline;
    await r.press([right, ok]);
    expect(find.text(MusicFault.offline.message), findsOneWidget);
    r.catalog.failures.clear();
    await r.press([ok, ok]);
    await r.signal('updateStatus', 'playing');
    expect(r.catalog.resolves, 1, reason: r.catalog.requests.join(','));
    final v = t.widget<VoiceSurface>(find.byType(VoiceSurface)).capture();
    expect(v.music!.call('下一首'), isTrue);
    expect(v.music!.call('下一首'), isTrue);
    v.onVoiceEnd!(true);
    await t.pump();
    await t.pumpAndSettle();
    expect(r.catalog.resolves, 2, reason: r.catalog.requests.join(','));
    await r.mount(active: false);
    expect(find.byType(MusicOutput), findsNothing);
    v.onVoiceEnd!(true);
    await t.pumpAndSettle();
    expect(r.catalog.resolves, 2);
    await r.close();
  });
  testWidgets('authorization race, repeat protection, stalled playback retries only once', (t) async {
    final r = _Room(t);
    await r.start();
    await r.play();
    await r.signal('updateStatus', 'error');
    await t.pumpAndSettle();
    await r.signal('updateStatus', 'error');
    await t.pumpAndSettle();
    expect(r.catalog.resolves, 2);
    expect(find.text(MusicFault.offline.message), findsOneWidget);
    await r.press([ok]);
    expect(r.catalog.resolves, 3);
    await r.signal('updateStatus', 'playing');
    await t.sendKeyDownEvent(right);
    for (int i = 0; i < 25; i++) {
      await t.sendKeyRepeatEvent(right);
    }
    await t.sendKeyUpEvent(right);
    await t.pumpAndSettle();
    expect(r.catalog.resolves, 4);
    await r.close();
  });

  testWidgets('local entry and no-lyrics idle, soundtrack media key takes priority', (t) async {
    final r = _Room(t);
    await r.start(users: 0);
    r.key.currentState!.playLocal(r.lib.music.first, restart: true);
    await t.pumpAndSettle();
    await r.signal('duration', 65000);
    await r.signal('updateStatus', 'playing');
    for (int i = 1; i <= 12; i++) {
      await r.signal('position', 1000 * i);
    }
    expect(find.byKey(const ValueKey('music-immersive')), findsOneWidget);
    await r.snap('cover');
    expect(find.text('暂无歌词'), findsNothing);
    await r.press([LogicalKeyboardKey.mediaPlayPause]);
    expect(find.byKey(const ValueKey('music-playing')), findsOneWidget);
    expect(r.methods.map((c) => c.method), contains('pause'));
    expect(r.catalog.requests, isEmpty);
    await r.close();
  });
  testWidgets('pagination network loss retains 57 vetted songs and retry advances', (t) async {
    final r = _Room(t);
    await r.start();
    await r.press([right, right, right, right, ok]);
    expect(find.text('细雨时分'), findsOneWidget);
    r.catalog.failures['v3/song/detail'] = MusicFault.offline;
    await t.sendKeyDownEvent(down);
    for (int i = 0; i < 62; i++) {
      await t.sendKeyRepeatEvent(down);
      await t.pump(const Duration(milliseconds: 22));
    }
    await t.sendKeyUpEvent(down);
    await t.pumpAndSettle();
    expect(find.text('未命名 60'), findsOneWidget);
    expect(find.text('部分内容未加载'), findsOneWidget);
    r.catalog.failures.clear();
    await r.press([ok, down]);
    expect(find.text('未命名 61'), findsOneWidget);
    expect(r.catalog.resolves, 0);
    await r.close();
  });
  testWidgets('discovery and subscriptions are lazy, favorites are scoped by account', (t) async {
    final r = _Room(t);
    await r.start();
    expect(r.catalog.requests, isNot(contains('toplist')));
    await r.press([down]);
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(find.text('新歌榜'), findsOneWidget);
    expect(r.catalog.requests, contains('album/new'));
    await r.press([right, down]);
    await r.hold();
    await r.press([ok]);
    final a = MusicAccounts();
    await a.restore();
    expect(a.pins.single.id, 'p99');
    await r.press([back, down]);
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(r.catalog.requests, contains('artist/sublist'));
    await r.press([menu, right, ok]);
    await a.restore();
    expect(a.pins, isEmpty);
    await r.close();
  });
  testWidgets('search resolves by type without mixing trial-only songs or playing on focus', (t) async {
    final r = _Room(t);
    await r.start();
    r.key.currentState!.command('find:YS');
    await t.pumpAndSettle();
    expect(find.text('远山'), findsOneWidget);
    expect(find.text('需单独购买'), findsNothing);
    expect(r.catalog.resolves, 0);
    await r.press([back, down]);
    expect(find.text('花房'), findsOneWidget);
    await r.press([down, down]);
    expect(find.text('滨海乐团'), findsWidgets);
    await r.close();
  });
  testWidgets('all revocations stop at the bounded skip limit, no looping', (t) async {
    final r = _Room(t);
    r.catalog.denied.addAll(List.generate(10, (i) => i + 1));
    await r.start();
    await r.press([right, ok, ok]);
    await t.pump(const Duration(seconds: 20));
    expect(r.catalog.resolves, 5);
    expect(r.methods.map((c) => c.method), isNot(contains('play')));
    await r.close();
  });
  testWidgets('switching account while music is playing never stores the old queue in the new account', (t) async {
    final r = _Room(t);
    await r.start();
    await r.play();
    await r.signal('position', 9000);
    await r.press([back, menu, right, ok]);
    final v = MusicAccounts();
    await v.restore();
    expect(v.current?.id, 2);
    expect(v.saved, isNull);
    await r.press([right, ok, ok]);
    await r.signal('updateStatus', 'playing');
    await r.signal('position', 4000);
    await r.press([back, menu, left, ok]);
    await v.restore();
    expect(v.saved?['ms'], 9000);
    await v.select(account(2), () => true);
    expect(v.saved?['ms'], 4000);
    expect(v.saved?['ids'], [7, 8]);
    expect(r.methods.map((c) => c.method), containsAllInOrder(['play', 'pause', 'dispose', 'init', 'play']));
    await r.close();
  });
  testWidgets('account renewal rejects a different scanned identity and preserves old session', (t) async {
    final r = _Room(t);
    r.catalog.failures['nuser/account/get'] = MusicFault.expired;
    await r.start();
    await r.press([menu, ok]);
    expect(find.text('正在连接网易云音乐…'), findsOneWidget);
    r.catalog.failures.clear();
    r.catalog.code = 803;
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(find.text(MusicFault.different.message), findsOneWidget);
    final v = MusicAccounts();
    await v.restore();
    expect(v.current?.id, 1);
    await r.close();
  });
  testWidgets('buffer timeout, background canceled scan and stale events do not start a song', (t) async {
    final r = _Room(t);
    await r.start();
    await r.press([right, ok, ok]);
    await t.pump(const Duration(seconds: 19));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 19));
    await t.pumpAndSettle();
    expect(r.catalog.resolves, 2);
    expect(find.text(MusicFault.offline.message), findsOneWidget);
    await r.press([back, menu, right, right]);
    await r.hold();
    expect(find.text('正在连接网易云音乐…'), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    expect(find.text('正在连接网易云音乐…'), findsNothing);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await t.pump(const Duration(seconds: 5));
    expect(r.catalog.checks, 0);
    expect(find.text('正在连接网易云音乐…'), findsNothing);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.text('正在连接网易云音乐…'), findsNothing);
    expect(r.catalog.resolves, 2);
    await r.close();
  });
  testWidgets('media carousel and repeated keydowns never restart the current stream', (t) async {
    final r = _Room(t);
    await r.start();
    await r.play();
    await r.press([down, right, ok]);
    for (final k in [right, left, right]) {
      await t.sendKeyDownEvent(k);
      for (int i = 0; i < 18; i++) {
        await t.sendKeyRepeatEvent(k);
        await t.pump(const Duration(milliseconds: 17));
      }
      await t.sendKeyUpEvent(k);
    }
    expect(r.catalog.resolves, 1);
    await r.press([ok]);
    expect(r.catalog.resolves, 2);
    expect(r.methods.map((c) => c.method), containsAllInOrder(['play', 'dispose', 'init', 'play']));
    await r.close();
  });

  testWidgets('persist a long playlist by ID and check access again before restoring a paused queue', (t) async {
    final r = _Room(t);
    await r.start();
    await r.press([right, right, right, right, ok, ok]);
    await r.signal('updateStatus', 'playing');
    await r.signal('position', 16000);
    await r.mount(active: false);
    final account = MusicAccounts();
    await account.restore();
    expect(account.saved?['ids'], hasLength(170));
    expect(account.saved?['ms'], 16000);
    await r.mount();
    expect(find.text('继续收听'), findsOneWidget);
    expect(r.catalog.resolves, 1);
    await r.close();
  });

  test('the timestamp parser preserves source offsets, repeated lines and real word boundaries', () {
    final y = MusicWords.parse('[offset:+80]\r\n[3000,2000](3000,500,0)甲(3500,700,0)乙');
    expect(y.text, {3080: '甲乙'});
    expect(y.cues[3080]!.map((v) => (v.start, v.end, v.from, v.to)), [(3080, 3580, 0, 1), (3580, 4280, 1, 2)]);
    final l = MusicWords.parse('[ar:测试]\n[00:02.5]<00:02.50>AB <00:03.105>单元<00:04>\n[00:11.200][00:15.10]复用');
    expect(l.text, {2500: 'AB 单元', 11200: '复用', 15100: '复用'});
    expect(l.cues[2500]!.map((v) => (v.start, v.end, v.from, v.to)), [(2500, 3105, 0, 3), (3105, 4000, 3, 5)]);
    expect(l.cues.containsKey(11200), isFalse);
    expect(MusicWords.parse('[offset:-350]\n[00:00.10]起点').text[0], '起点');
  });
  test('invalid word timings fall back to line or plain text without fabricating timing', () async {
    const bad = '[3000,2400](2900,400,0)甲(2500,200,0)乙';
    final malformed = MusicWords.parse(bad);
    expect(malformed.text[3000], '甲乙');
    expect(malformed.cues, isEmpty);
    expect(MusicWords.parse('[by:demo]\n示例\n\n说明').plain, '示例\n说明');
    expect(MusicWords.parse('x' * 64001).plain, isEmpty);
    final c = _Catalog()..wordTrack = bad;
    expect((await c.api.lyrics(account(1), 1)).text[0], '序章');
  });
  testWidgets('one mounted artwork follows the gallery, album, player and lyrics, including a reversal', (t) async {
    final r = _Room(t);
    await r.start();
    await r.press([right]);
    await r.snap('shelf');
    final hero = find.byKey(const ValueKey('music-artwork'));
    Rect bounds() {
      final b = t.renderObject<RenderBox>(hero);
      return Rect.fromPoints(b.localToGlobal(Offset.zero), b.localToGlobal(b.size.bottomRight(Offset.zero)));
    }

    await t.sendKeyEvent(ok);
    await t.pump();
    final first = t.element(hero);
    expect(bounds().width, closeTo(160, .1));
    var previous = bounds();
    for (int i = 0; i < 26; i++) {
      await t.pump(const Duration(microseconds: 16667));
      final next = bounds();
      expect(next.width, greaterThanOrEqualTo(previous.width - .001));
      expect(next.width - previous.width, lessThan(16));
      previous = next;
    }
    expect(bounds().width, closeTo(283, .1));
    await r.press([ok]);
    await r.signal('updateStatus', 'playing');
    expect(bounds().left, closeTo(337, .1));
    await r.press([down]);
    await t.sendKeyEvent(ok);
    await t.pump();
    await t.pump(const Duration(milliseconds: 206));
    final mid = bounds();
    final opacity = find.ancestor(of: find.text('序章', findRichText: true), matching: find.byType(Opacity));
    expect(t.widget<Opacity>(opacity.first).opacity, 0);
    expect(mid.left, inExclusiveRange(85, 336));
    await t.sendKeyEvent(back);
    await t.pump();
    expect(bounds().left, closeTo(mid.left, .01));
    await t.pumpAndSettle();
    expect(t.element(hero), same(first));
    expect(bounds().left, closeTo(337, .1));
    expect(r.catalog.resolves, 1);
    await r.close();
  });
  testWidgets('reduced motion lands immediately, including in the lyrics view', (t) async {
    final r = _Room(t);
    await r.start();
    await r.lib.toggleMotion();
    await r.press([right]);
    final hero = find.byKey(const ValueKey('music-artwork'));
    await t.sendKeyEvent(ok);
    await t.pump();
    expect(t.getTopLeft(hero), const Offset(48, 48));
    await r.press([ok]);
    await r.signal('updateStatus', 'playing');
    await r.press([down]);
    await t.sendKeyEvent(ok);
    await t.pump();
    expect(t.getTopLeft(hero), const Offset(84, 68));
    await t.pumpAndSettle();
    await r.signal('position', 1200);
    await t.pump();
    expect(t.hasRunningAnimations, isFalse);
    await r.close();
  });

  testWidgets('a held wake key and its repeats cannot toggle, seek or skip', (t) async {
    final r = _Room(t);
    await r.start();
    await r.play();
    for (final key in [right, ok, down]) {
      final offset = r.methods.length;
      final step =
          key == right
              ? 0
              : key == ok
              ? 12
              : 24;
      for (int i = 1; i <= 12; i++) {
        await r.signal('position', (step + i) * 1000);
      }
      expect(find.byKey(const ValueKey('music-immersive')), findsOneWidget);
      await t.sendKeyDownEvent(key);
      await t.pump();
      await t.sendKeyRepeatEvent(key);
      await t.pump(const Duration(milliseconds: 640));
      await t.sendKeyUpEvent(key);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('music-playing')), findsOneWidget);
      expect(find.text('队列'), findsNothing);
      expect(r.methods.skip(offset).where((m) => ['play', 'pause', 'seekTo'].contains(m.method)), isEmpty);
    }
    expect(r.catalog.resolves, 1);
    await r.close();
  });
  testWidgets('delayed ranking insertion keeps focus on a new release through confirmation', (t) async {
    final r = _Room(t);
    r.catalog.lateRank = Completer<MusicResponse>();
    await r.start();
    await r.press([down]);
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    await r.press([right, down]);
    expect(find.text('新专辑测试'), findsOneWidget);
    await t.sendKeyDownEvent(ok);
    r.catalog.lateRank!.complete(
      response({
        'code': 200,
        'list': [
          {'id': 99, 'name': '稍后到达的排行'},
        ],
      }),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 90));
    await t.sendKeyUpEvent(ok);
    await t.pumpAndSettle();
    expect(find.text('新专辑测试'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-artwork')), findsOneWidget);
    expect(find.text('稍后到达的排行'), findsNothing);
    expect(r.catalog.resolves, 0);
    await r.close();
  });
  testWidgets('a timed wrapped phrase glows with the player signal, preview and seek are independent', (t) async {
    final r = _Room(t);
    const long = '西安博物院　大雁塔　大唐芙蓉园　陕西历史博物馆';
    r.catalog.wordTrack =
        '[0,4000](0,4000,0)西安北站\n[4000,4000](4000,4000,0)城墙南门\n'
        '[8000,8000](8000,3000,0)西安博物院　(11000,2400,0)大雁塔　(13400,1500,0)大唐芙蓉园　(14900,1100,0)陕西历史博物馆\n'
        '[16000,4000](16000,4000,0)曲江池\n[20000,3000](20000,3000,0)钟楼\n[23000,3000](23000,3000,0)鼓楼';
    await r.start();
    await r.play();
    for (int i = 1; i <= 12; i++) {
      await r.signal('position', i * 1000);
    }
    await t.pumpAndSettle();
    final words = find.text(long, findRichText: true);
    expect(words, findsNWidgets(2));
    final lines = t.getRect(words.first);
    expect(lines.height, greaterThan(60));
    expect(lines.bottom, lessThan(t.getTopLeft(find.text('曲江池', findRichText: true)).dy));
    final clip = find.ancestor(of: words.last, matching: find.byType(ClipPath)).first;
    Rect highlight() {
      final w = t.widget<ClipPath>(clip);
      return w.clipper!.getClip(t.getSize(clip)).getBounds();
    }

    final old = highlight();
    expect(old.width, greaterThan(0));
    await r.signal('position', 12800);
    expect(highlight().width, greaterThan(old.width));
    await r.snap('timed');
    await r.press([down, down, ok, down]);
    expect(find.text('0:16'), findsOneWidget);
    expect(r.methods.where((m) => m.method == 'seekTo'), isEmpty);
    await r.press([back]);
    expect(find.text('0:16'), findsNothing);
    await r.close();
  });
  testWidgets('quick queue reversals, info and top controls do not re-resolve media', (t) async {
    final r = _Room(t);
    await r.start();
    await r.play();
    await r.signal('position', 2000);
    await r.press([up, up]);
    await r.snap('top');
    await r.press([back, down, right, ok]);
    for (final key in [right, right, left, right, left, left]) {
      await t.sendKeyEvent(key);
      await t.pump(const Duration(milliseconds: 43));
    }
    await t.pumpAndSettle();
    await r.press([back, down, right, right, ok]);
    await r.snap('info');
    expect(find.text('完成'), findsOneWidget);
    expect(find.text('信息'), findsNothing);
    expect(find.text('晨雾'), findsNWidgets(2));
    await r.press([back, back, back, down]);
    await r.snap('list-focus');
    expect(r.catalog.resolves, 1);
    await r.close();
  });

  // Optional deterministic filmstrip of the real widgets. No provider,
  // audio, account or device. Its virtual clock is not a performance result.
  if (const bool.fromEnvironment('MUSIC_TOUR') && const bool.fromEnvironment('MUSIC_PREVIEW')) {
    testWidgets('music visual tour with simulated clock', (t) async {
      final r = _Room(t);
      r.catalog.wordTrack =
          '[0,1500](0,700,0)西安(700,800,0)北站\n'
          '[1500,1500](1500,650,0)城墙(2150,850,0)南门\n'
          '[3000,1500](3000,800,0)西安(3800,700,0)博物院\n'
          '[4500,1500](4500,450,0)大(4950,1050,0)雁塔\n'
          '[6000,1500](6000,900,0)曲江(6900,600,0)池\n'
          '[7500,1500](7500,800,0)钟(8300,700,0)楼';
      await r.start();
      int frame = 0, play = -1;
      Future<void> run(int count) async {
        for (int i = 0; i < count; i++) {
          if (play >= 0 && (frame - play) % 4 == 0) await r.signal('position', ((frame - play) * 1000 / 60).round());
          await t.pump(const Duration(microseconds: 16667));
          await r._saveFrame('build/music38-motion/$frame.png', 1);
          frame++;
        }
      }

      Future<void> tap(LogicalKeyboardKey key, int frames) async {
        await t.sendKeyDownEvent(key);
        await run(5);
        await t.sendKeyUpEvent(key);
        await run(frames - 5);
      }

      await run(36);
      await tap(menu, 50);
      await tap(back, 23);
      await tap(right, 32);
      await tap(right, 24);
      await tap(left, 24);
      await tap(ok, 50);
      await tap(down, 24);
      await tap(ok, 7);
      await r.signal('duration', 208000);
      await r.signal('updateStatus', 'playing');
      play = frame;
      await run(56);
      await tap(down, 28);
      await tap(ok, 230);
      await tap(back, 36);
      await tap(down, 18);
      await tap(right, 18);
      await tap(ok, 40);
      await tap(right, 31);
      await tap(right, 50);
      expect(find.text('播放队列'), findsOneWidget);
      expect(r.catalog.resolves, 1);
      expect(frame, 777);
      await r.close();
    }, timeout: const Timeout(Duration(minutes: 6)));
  }
}
