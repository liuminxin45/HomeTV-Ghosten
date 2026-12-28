import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_living.dart' show loadLivingFonts;
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/trial.dart';
import 'package:ghosten_player/pages_tv/living/video_intent.dart';
import 'package:ghosten_player/pages_tv/living/video_room.dart';
import 'package:ghosten_player/pages_tv/living/video_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _id = 'jNQXAC9IVRw';
const _cid = 'UC1234567890123456789012';
const _cfg = {'configured': true, 'clientId': 'fixture', 'clientSecret': 'fixture'};

class _Fixture {
  String who = 'a';
  String? error;
  String? grantError;
  String? reason;
  bool allow = true;
  bool? kids = false;
  int renewals = 0;
  int searches = 0;
  int logins = 0;
  String? verification;
  final calls = <Uri>[];
  final auth = <String?>[];
  Completer<VideoMap>? pending;
  late final api = YouTubeVideo('family', link: YouTubeLink('family', readConfig: () async => _cfg), request: request);
  VideoMap get item => {
    'id': _id,
    'snippet': {
      'channelId': _cid,
      'channelTitle': '个人频道',
      'title': '动物园的一天',
      'description': '公开视频样例',
      'publishedAt': '2020-01-01T00:00:00Z',
    },
    'contentDetails': {'duration': 'PT19S'},
    'status': {'privacyStatus': 'public', 'embeddable': allow, 'madeForKids': kids},
  };
  Future<VideoMap> request(Uri uri, Map<String, String> headers, Map<String, String>? body) async {
    calls.add(uri);
    auth.add(headers['Authorization']);
    switch (uri.pathSegments.last) {
      case 'code':
        expect(body?['scope'], 'openid https://www.googleapis.com/auth/youtube.readonly');
        logins++;
        return {
          'device_code': 'fixture-device',
          'verification_url': verification ?? 'https://www.google.com/device',
          'user_code': 'TEST-ONLY',
          'expires_in': 600,
          'interval': 5,
        };
      case 'token':
        if (body?['grant_type'] == 'refresh_token') {
          renewals++;
          if (grantError != null) return {'error': grantError};
        } else {
          if (error != null) return {'error': error};
          if (pending != null) return pending!.future;
        }
        return {'access_token': 'ephemeral-$who', 'expires_in': 3600, 'refresh_token': 'secret-$who'};
      case 'userinfo':
        return {'sub': 'subject$who'};
      case 'channels':
        return {
          'items': [
            {
              'id': _cid,
              'snippet': {'title': '家庭成员 $who'},
              'contentDetails': {
                'relatedPlaylists': {'uploads': 'UU1234567890123456789012'},
              },
            },
          ],
        };
      case 'subscriptions':
        return {
          'items': [
            {
              'snippet': {
                'resourceId': {'channelId': _cid},
                'title': '个人频道',
              },
            },
          ],
        };
      case 'playlists':
        return {
          'items': [
            {
              'id': 'PL123456',
              'snippet': {'channelId': _cid, 'title': '我的清单'},
            },
          ],
        };
      case 'playlistItems':
        return {
          'items': [
            {
              'id': 'ignored',
              'snippet': {
                'resourceId': {'videoId': _id},
                'videoOwnerChannelId': _cid,
                'title': '动物园的一天',
              },
            },
          ],
        };
      case 'search':
        searches++;
        if (reason != null) {
          return {
            'error': {
              'code': 403,
              'errors': [
                {'reason': reason},
              ],
            },
          };
        }
        return {
          'items': [
            {
              ...item,
              'id': {'videoId': _id},
            },
          ],
          'nextPageToken': 'second',
        };
      case 'videos':
        return {
          'items': [item],
        };
    }
    throw StateError('unhandled');
  }

  Future<VideoSession> login(String name) async {
    who = name;
    final qr = await api.login();
    return (await api.poll(qr))!;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const vault = MethodChannel('living/vault'), native = MethodChannel('living/youtube');
  final memory = <String, String>{};
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _Fixture f;
  setUp(() {
    f = _Fixture();
    memory.clear();
    messenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return memory[call.arguments];
      if (call.method == 'write') {
        final args = call.arguments as Map;
        memory[args['key'] as String] = args['value'] as String;
      }
      return null;
    });
  });
  tearDown(() {
    f.api.close();
    Trial.reset();
    messenger.setMockMethodCallHandler(vault, null);
    messenger.setMockMethodCallHandler(native, null);
  });

  test('explicit video voice names preserve English spaces without hijacking film search', () {
    final ask = videoIntent('在 YouTube 搜 Deep Sky')!;
    expect(ask.service, 'youtube');
    expect(ask.query, 'Deep Sky');
    expect(videoIntent('切换油管账号')?.action, VideoAction.accounts);
    expect(videoIntent('YouTube 我的订阅')?.action, VideoAction.following);
    expect(videoIntent('打开YouTube播放列表')?.action, VideoAction.favorites);
    expect(videoIntent('打开B站')?.service, 'bili');
    expect(videoIntent('搜索动物园'), isNull);
    expect(videoIntent('不要打开YouTube'), isNull);
    expect(videoIntent('B站 YouTube 选一个'), isNull);
  });
  test('no wildcard destinations, bare suffixes, non-https or external images', () {
    expect(YouTubeLink.accepts('r4---sn-test.googlevideo.com'), isTrue);
    for (final s in [
      'youtube.com.bad.invalid',
      '127.0.0.1',
      'localhost',
      'www.youtube.com.',
      'a..ytimg.com',
      'fakegooglevideo.com',
      'www.youtube.com:80',
      '[::1]',
      'www.youtube.com\n',
    ]) {
      expect(YouTubeLink.accepts(s), isFalse, reason: s);
    }
    for (final url in [
      'http://i.ytimg.com/a',
      'https://user@i.ytimg.com/a',
      'https://i.ytimg.com:444/a',
      'https://www.google.com/a',
    ]) {
      expect(YouTubeVideo.image(url), isEmpty);
    }
  });
  test('OAuth unavailable, guest, slowdown, denied and malicious destination', () async {
    final notConfigured = YouTubeVideo('x', link: YouTubeLink('x', readConfig: () async => {}), request: f.request);
    await expectLater(notConfigured.login(), throwsA(VideoError.oauth));
    await expectLater(notConfigured.load(VideoLane.featured, null), throwsA(VideoError.oauth));
    notConfigured.close();
    expect(f.calls, isEmpty);
    final qr = await f.api.login();
    expect(qr.code, 'TEST-ONLY');
    expect(qr.url, 'https://www.google.com/device');
    expect(qr.interval, 5000);
    f.error = 'authorization_pending';
    expect(await f.api.poll(qr), isNull);
    f.error = 'slow_down';
    expect(await f.api.poll(qr), isNull);
    expect(qr.interval, 10000);
    f.error = 'access_denied';
    await expectLater(f.api.poll(qr), throwsA(VideoError.refused));
    f.error = 'expired_token';
    await expectLater(f.api.poll(qr), throwsA(VideoError.expired));
    f.verification = 'https://www.google.com.invalid/';
    await expectLater(f.api.login(), throwsA(VideoError.refused));
  });
  test('cancelling a device login drops late authorization and cannot write a vault', () async {
    final qr = await f.api.login();
    f.pending = Completer();
    final poll = f.api.poll(qr);
    await Future<void>.delayed(Duration.zero);
    qr.cancel();
    f.pending!.complete({'access_token': 'late', 'refresh_token': 'late'});
    await expectLater(poll, throwsA(VideoError.cancelled));
    expect(f.calls.map((u) => u.pathSegments.last), ['code', 'token']);
    expect(memory, isEmpty);
  });
  test('two Google subjects retain separate queues and progress even for the same channel', () async {
    final v = VideoVault('family', service: 'youtube');
    await v.restore();
    final a = await f.login('a');
    await v.select(a, () => true);
    final post = (await f.api.load(VideoLane.featured, a)).posts.single;
    await v.toggleGuest(post, true, true);
    await v.record(VideoMark(post, 1, 5, 19, DateTime.now().millisecondsSinceEpoch ~/ 1000));
    final b = await f.login('b');
    await v.select(b, () => true);
    expect(v.later, isEmpty);
    expect(v.mark(post), isNull);
    await v.record(VideoMark(post, 1, 12, 19, DateTime.now().millisecondsSinceEpoch ~/ 1000));
    final restored = VideoVault('family', service: 'youtube');
    await restored.restore();
    expect(restored.current!.key, b.key);
    expect(restored.mark(post)!.position, 12);
    expect(memory.values.single, isNot(contains('ephemeral-')));
    expect(memory.values.single, isNot(contains('fixture-device')));
    final another = VideoVault('family');
    await another.restore();
    expect(another.accounts, isEmpty);
    await expectLater(another.select(a, () => true), throwsA(VideoError.mismatch));
    await expectLater(f.api.verify(a), throwsA(VideoError.mismatch));
    f.who = 'a';
    await restored.select(await f.api.verify(a), () => true, remove: b);
    expect(restored.mark(post)!.position, 5);
    expect(restored.later.single.key, post.key);
    expect(memory.values.single, isNot(contains('secret-b')));
    expect(restored.accounts.length, 1);
    f.grantError = 'invalid_grant';
    await expectLater(f.api.verify(a), throwsA(VideoError.signedOut));
    await restored.select(null, () => true);
    expect(restored.history, isEmpty);
  });
  test('only official playable IDs and channel uploads, explicit quota and embedding failures', () async {
    final a = await f.login('a');
    final batch = await f.api.load(VideoLane.search, a, query: 'Deep Sky');
    final post = batch.posts.single;
    expect(post.seconds, 19);
    expect(f.auth.last, 'Bearer ephemeral-a');
    expect(f.calls.last.queryParameters, containsPair('videoEmbeddable', 'true'));
    expect(f.calls.last.queryParameters, containsPair('q', 'Deep Sky'));
    expect(batch.next, 'second');
    final channels = await f.api.load(VideoLane.following, a);
    expect(channels.posts.single.collection, 'channel');
    final creator = await f.api.load(VideoLane.creator, a, author: channels.posts.single.author);
    expect(creator.posts.single.id, post.id);
    expect(f.calls.last.queryParameters, containsPair('playlistId', 'UU1234567890123456789012'));
    final folders = await f.api.load(VideoLane.saved, a);
    expect(folders.posts.single.collection, 'playlist');
    expect((await f.api.load(VideoLane.related, a, post: folders.posts.single)).posts.single.id, post.id);
    expect((await f.api.detail(post, a)).title, '动物园的一天');
    f.allow = false;
    await expectLater(f.api.detail(post, a), throwsA(VideoError.noEmbed));
    f.allow = true;
    f.kids = true;
    await expectLater(f.api.detail(post, a), throwsA(VideoError.noEmbed));
    f.kids = null;
    await expectLater(f.api.detail(post, a), throwsA(VideoError.noEmbed));
    f.reason = 'quotaExceeded';
    await expectLater(f.api.load(VideoLane.search, a, query: '请求'), throwsA(VideoError.quota));
    await expectLater(f.api.load(VideoLane.following, null), throwsA(VideoError.authorize));
    expect(f.calls.every((u) => !u.toString().contains('ephemeral-')), isTrue);
  });

  test('YouTube queue retains provider order, filters restricted entries and clips requests to fifty', () async {
    final owner = await f.login('a');
    final post = (await f.api.load(VideoLane.search, owner, query: 'series')).posts.single;
    VideoPost item(String id) => VideoPost(service: 'youtube', id: id, aid: post.aid, title: id, author: post.author);
    var requested = <String>[];
    final api = YouTubeVideo(
      'family',
      link: _LocalLink(),
      request: (u, h, b) async {
        if (u.pathSegments.last != 'videos') return f.request(u, h, b);
        requested = u.queryParameters['id']!.split(',');
        return {
          'items': [
            for (final id in requested.reversed)
              if (id != requested.last)
                {
                  ...f.item,
                  'id': id,
                  if (id == requested.first) 'status': {'madeForKids': true, 'embeddable': true},
                },
          ],
        };
      },
    );
    addTearDown(api.close);
    final queue = await api.playQueue(post, [
      for (var i = 0; i < 45; i++) item('test${i.toString().padLeft(7, '0')}'),
      post,
      post,
      for (var i = 0; i < 40; i++) item('more${i.toString().padLeft(7, '0')}'),
    ], owner);
    expect(requested, hasLength(50));
    expect(queue.map((v) => v.id), requested.sublist(1, 49));
    expect(queue.where((v) => v.key == post.key), hasLength(1));
  });

  test('coalesced search and local pins are isolated from other subjects, guest and cloud lists', () async {
    final a = await f.login('a');
    final loads = await Future.wait([for (int i = 0; i < 4; i++) f.api.load(VideoLane.search, a, query: 'same')]);
    expect(f.searches, 1);
    expect(loads.last.posts.single.id, _id);
    final v = VideoVault('family', service: 'youtube');
    await v.restore();
    await v.select(a, () => true);
    final ch = (await f.api.load(VideoLane.following, a)).posts.single;
    await v.toggleGuest(ch, false, true);
    await v.restore();
    expect(v.saved.single.collection, 'channel');
    expect(v.saved.single.id, _cid);
    await v.select(null, () => true);
    expect(v.saved, isEmpty);
    await v.select(a, () => true);
    expect(v.saved.single.id, _cid);
    await v.toggleGuest(ch, false, false);
    expect(v.saved, isEmpty);
    final post = loads.last.posts.single;
    await v.toggleGuest(
      VideoPost(service: post.service, id: post.id, aid: post.aid, title: post.title, author: post.author),
      true,
      true,
    );
    await v.restore();
    expect(v.later, isEmpty);
  });
  testWidgets('focus only rebinds changed video tiles, actions always use current target', (t) async {
    const item = VideoPost(service: 'youtube', id: _id, aid: 1, title: '视频标题', author: VideoAuthor(7, '频道'));
    int last = -1;
    Future<void> draw(int pos, {bool focused = false, VideoMark? mark}) async {
      await t.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 180,
              height: 160,
              child: VideoTile(post: item, mark: mark, focused: focused, onTap: () => last = pos),
            ),
          ),
        ),
      );
    }

    await draw(1);
    final before = t.widget<Text>(find.text(item.title));
    await draw(7);
    expect(identical(t.widget<Text>(find.text(item.title)), before), isTrue);
    await t.tap(find.text(item.title));
    expect(last, 7);
    await draw(8, focused: true, mark: const VideoMark(item, 1, 21, 100, 42));
    expect(find.textContaining('看到 0:21'), findsNothing);
    expect(find.textContaining('看到 00:21'), findsOneWidget);
    expect(t.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, .21);
    await t.pumpAndSettle();
  });
  testWidgets('remote switches platforms and opens Google device dialog with a visible code', (t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final library = LivingLibrary(await SharedPreferences.getInstance());
    final node = FocusNode();
    final room = GlobalKey<VideoRoomState>();
    final target = GlobalKey();
    const export = bool.fromEnvironment('EXPORT_TV');
    const dir = String.fromEnvironment('TV_PREVIEW_DIR', defaultValue: 'build/preview399');
    if (export) {
      await t.runAsync(() async {
        await loadLivingFonts();
      });
    }
    Future<void> capture(String name) async {
      if (!export) return;
      await t.runAsync(() async {
        final frame = await (target.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(
          pixelRatio: 2,
        );
        final png = await frame.toByteData(format: ui.ImageByteFormat.png);
        await Directory(dir).create(recursive: true);
        await File('$dir/$name.png').writeAsBytes(png!.buffer.asUint8List());
        frame.dispose();
      });
    }

    Future<void> step([LogicalKeyboardKey? key]) async {
      if (key != null) await t.sendKeyEvent(key);
      await t.pump();
      await t.pump(const Duration(milliseconds: 20));
      await t.pump(const Duration(milliseconds: 480));
      await t.pump();
      expect(t.takeException(), isNull);
    }

    final v = VideoVault(library.member, service: 'youtube');
    await v.restore();
    final owner = await f.login('a');
    await v.select(owner, () => true);
    await v.select(null, () => true);
    await t.pumpWidget(
      RepaintBoundary(
        key: target,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData.dark(),
          home: Material(
            child: VideoRoom(
              key: room,
              library: library,
              active: true,
              panelFocus: node,
              onHeader: () {},
              onSearch: () {},
              source: f.api,
            ),
          ),
        ),
      ),
    );
    node.requestFocus();
    await step();
    expect(find.text('YouTube'), findsOneWidget);
    expect(t.getCenter(find.byKey(const ValueKey('video-platform-arrow'))).dx, closeTo(112, 1));
    room.currentState!.command(const VideoIntent(VideoAction.accounts, service: 'youtube'));
    await step();
    expect(find.text('选择 YouTube 账号'), findsOneWidget);
    await capture('youtube-accounts');
    await step(LogicalKeyboardKey.select);
    expect(find.text('TEST-ONLY'), findsOneWidget);
    expect(find.text('https://www.google.com/device'), findsOneWidget);
    await step(LogicalKeyboardKey.escape);
    await step(LogicalKeyboardKey.escape);
    await step(LogicalKeyboardKey.arrowUp);
    await step(LogicalKeyboardKey.arrowLeft);
    await step(LogicalKeyboardKey.select);
    expect(find.text('视频平台'), findsOneWidget);
    await capture('youtube-platform');
    await step(LogicalKeyboardKey.escape);
    await t.pumpWidget(const SizedBox());
    node.dispose();
    library.dispose();
  });
  test('embedded player failures, policy and transient tunnel errors are distinct', () {
    for (final pair
        in {
          101: VideoError.noEmbed,
          150: VideoError.noEmbed,
          100: VideoError.removed,
          153: VideoError.embedConfig,
          5: VideoError.unsupported,
          -3: VideoError.slow,
          -5: VideoError.embedBlocked,
          -1: VideoError.offline,
        }.entries) {
      expect(VideoError.embedded(pair.key), pair.value);
      expect(pair.value, isNot(VideoError.proxy));
    }
  });
  test('retry only transient reads, preserve authorization, do not retry quota or embedding policy', () async {
    final session = await f.login('a');
    for (final code in [503, 429, 403, 404]) {
      var calls = 0;
      final api = YouTubeVideo(
        'family',
        link: _LocalLink(),
        request: (u, h, b) async {
          if (u.pathSegments.last != 'videos') return f.request(u, h, b);
          if (++calls == 1) {
            return {
              'error': {'code': code},
            };
          }
          return {
            'items': [f.item],
          };
        },
      );
      addTearDown(api.close);
      final result = api.load(VideoLane.featured, session);
      if (code == 503) {
        expect((await result).posts.single.id, _id);
        expect(calls, 2);
      } else {
        await expectLater(
          result,
          throwsA({429: VideoError.busy, 403: VideoError.denied, 404: VideoError.removed}[code]),
        );
        expect(calls, 1);
      }
    }
  });
  test('release during the retry delay cancels pending catalog reads', () async {
    var calls = 0;
    final started = Completer<void>();
    final session = await f.login('a');
    final api = YouTubeVideo(
      'family',
      link: _LocalLink(),
      request: (u, h, b) async {
        if (u.pathSegments.last != 'videos') return f.request(u, h, b);
        if (++calls == 1) started.complete();
        throw VideoError.proxy;
      },
    );
    final waiting = expectLater(api.load(VideoLane.popular, session), throwsA(VideoError.cancelled));
    await started.future;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    api.close();
    await waiting;
    expect(calls, 1);
  });
  test('raw queue boundary ignores skipped rows but never repeats them', () {
    final rows = [
      for (var i = 0; i < 113; i++)
        VideoPost(
          service: 'youtube',
          id: 'a${i.toString().padLeft(10, "0")}',
          aid: 0,
          title: '$i',
          author: const VideoAuthor(1, 'x'),
        ),
    ];
    var pending = rows;
    final result = <String>[];
    while (pending.isNotEmpty) {
      final window = f.api.queueWindow(pending.first, pending);
      expect(window.length, inInclusiveRange(1, 50));
      result.addAll(window);
      pending = pending.skip(window.length).toList();
    }
    expect(result, rows.map((v) => v.id).toList());
  });
  for (final reason in ['advance', 'back', 'unverified', 'early', 'error']) {
    testWidgets('native page continuation $reason', (t) async {
      t.view.physicalSize = const Size(960, 540);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      SharedPreferences.setMockInitialValues({});
      final library = LivingLibrary(await SharedPreferences.getInstance());
      final node = FocusNode();
      final vault = VideoVault(library.member, service: 'youtube');
      await vault.restore();
      await vault.select(await f.login('a'), () => true);
      final launches = <Map<Object?, Object?>>[];
      const next = 'abcdefghijk';
      final api = YouTubeVideo(
        library.member,
        link: _LocalLink(),
        request: (uri, h, b) async {
          if (uri.pathSegments.last != 'videos') return f.request(uri, h, b);
          final id = uri.queryParameters['id'];
          if (id != null) {
            return {
              'items': [
                for (final i in id.split(',')) {...f.item, 'id': i},
              ],
            };
          }
          if (uri.queryParameters['pageToken'] == 'pg2') {
            return {
              'items': [
                {...f.item, 'id': next},
              ],
            };
          }
          return {
            'items': [f.item],
            'nextPageToken': 'pg2',
          };
        },
      );
      messenger.setMockMethodCallHandler(native, (c) async {
        launches.add(c.arguments as Map<Object?, Object?>);
        if (launches.length > 1) return {'code': 0, 'verified': false};
        return {
          'code': reason == 'error' ? 150 : 0,
          'verified': reason != 'unverified',
          'cursor': 0,
          'advance': reason != 'back',
          'full': true,
          'marks': [0, if (reason == 'early') 3 else 19, 19],
        };
      });
      await t.pumpWidget(
        MaterialApp(
          home: Material(
            child: VideoRoom(
              library: library,
              active: true,
              panelFocus: node,
              onHeader: () {},
              onSearch: () {},
              source: api,
            ),
          ),
        ),
      );
      node.requestFocus();
      Future<void> wait(int ms) async {
        await t.pump(Duration(milliseconds: ms));
        await t.pump();
        await t.pump();
        expect(t.takeException(), isNull);
      }

      await wait(20);
      await wait(1200);
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      for (var i = 0; i < 7; i++) {
        await wait(120);
      }
      expect(launches.first['id'], _id);
      expect(launches.first['more'], isTrue);
      expect(launches.length, reason == 'advance' ? 2 : 1);
      if (reason == 'advance') {
        expect(launches.last['id'], next);
        expect(launches.last['full'], isTrue);
        expect(launches.last['more'], isFalse);
      }
      await t.pumpWidget(const SizedBox());
      node.dispose();
      library.dispose();
    });
  }

  testWidgets('YouTube preview can be abandoned or upgraded to full during slow queue validation', (t) async {
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final library = LivingLibrary(await SharedPreferences.getInstance());
    final node = FocusNode();
    final vault = VideoVault(library.member, service: 'youtube');
    await vault.restore();
    await vault.select(await f.login('a'), () => true);
    final launches = <Map<Object?, Object?>>[];
    final checks = <Completer<VideoMap>>[];
    const id2 = 'abcdefghijk';
    final records = {
      'items': [
        f.item,
        {...f.item, 'id': id2},
      ],
    };
    final api = YouTubeVideo(
      library.member,
      link: _LocalLink(),
      request: (uri, h, b) async {
        if (uri.pathSegments.last != 'videos') return f.request(uri, h, b);
        if (!uri.queryParameters.containsKey('id')) return records;
        final delayed = Completer<VideoMap>();
        checks.add(delayed);
        return delayed.future;
      },
    );
    messenger.setMockMethodCallHandler(native, (c) async {
      launches.add(c.arguments as Map<Object?, Object?>);
      return {'verified': false, 'code': 0};
    });
    await t.pumpWidget(
      MaterialApp(
        home: Material(
          child: VideoRoom(
            library: library,
            active: true,
            panelFocus: node,
            onHeader: () {},
            onSearch: () {},
            source: api,
          ),
        ),
      ),
    );
    node.requestFocus();
    Future<void> wait(int ms) async {
      await t.pump(Duration(milliseconds: ms));
      await t.pump();
      await t.pump();
      expect(t.takeException(), isNull);
    }

    await wait(20);
    await wait(1200);
    expect(find.text('动物园的一天'), findsNWidgets(3));
    expect(checks, isEmpty);
    const up = LogicalKeyboardKey.arrowUp, down = LogicalKeyboardKey.arrowDown;
    await t.sendKeyEvent(down);
    await wait(999);
    expect(checks, isEmpty);
    await wait(1);
    expect(checks, hasLength(1));
    await t.sendKeyEvent(up);
    checks.first.complete(records);
    await wait(300);
    expect(launches, isEmpty);
    await wait(700);
    expect(checks, hasLength(2));
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await wait(5);
    expect(find.byKey(const ValueKey('video-full-preparing')), findsOneWidget);
    expect(checks, hasLength(2));
    checks.last.complete(records);
    await wait(100);
    expect(launches.single['full'], isTrue);
    expect(launches.single['id'], _id);
    await t.sendKeyEvent(down);
    await wait(1000);
    expect(checks, hasLength(3));
    checks.last.complete(records);
    await wait(80);
    expect(launches.last['full'], isFalse);
    expect(launches, hasLength(2));
    await t.pumpWidget(const SizedBox());
    node.dispose();
    library.dispose();
  });

  testWidgets('native player can only persist verified time, not launch or errors', (t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final library = LivingLibrary(await SharedPreferences.getInstance());
    final node = FocusNode();
    final v = VideoVault(library.member, service: 'youtube');
    await v.restore();
    final owner = await f.login('a');
    await v.select(owner, () => true);
    final starts = <int>[];
    messenger.setMockMethodCallHandler(native, (c) async {
      final args = c.arguments as Map;
      expect(args.keys, unorderedEquals(['id', 'port', 'start', 'silent', 'ids', 'titles', 'starts', 'full', 'more']));
      expect(args['more'], isFalse);
      expect(args['id'], _id);
      expect(args['full'], isTrue);
      starts.add(args['start'] as int);
      return {'verified': starts.length == 2, 'code': starts.length == 1 ? 150 : 0, 'position': 9, 'duration': 19};
    });
    final api = YouTubeVideo(library.member, link: _LocalLink(), request: f.request);
    await t.pumpWidget(
      MaterialApp(
        home: Material(
          child: VideoRoom(
            library: library,
            active: true,
            panelFocus: node,
            onHeader: () {},
            onSearch: () {},
            source: api,
          ),
        ),
      ),
    );
    node.requestFocus();
    await t.pump();
    await t.pump(const Duration(milliseconds: 510));
    for (var i = 0; i < 3; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await t.pump();
      await t.pump(const Duration(milliseconds: 550));
      await v.restore();
      expect(v.history.isNotEmpty, i > 0);
    }
    expect(starts, [0, 0, 9]);
    await t.pumpWidget(const SizedBox());
    node.dispose();
    library.dispose();
  });
}

class _LocalLink extends YouTubeLink {
  _LocalLink() : super('family', readConfig: () async => _cfg);
  @override
  Future<int> port() async => 11099;
}
