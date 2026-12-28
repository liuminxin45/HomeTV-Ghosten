import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_living.dart' show loadLivingFonts;
import 'package:ghosten_player/pages_tv/living/art.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/media_stream.dart';
import 'package:ghosten_player/pages_tv/living/search.dart';
import 'package:ghosten_player/pages_tv/living/trial.dart';
import 'package:ghosten_player/pages_tv/living/video_intent.dart';
import 'package:ghosten_player/pages_tv/living/video_room.dart';
import 'package:ghosten_player/pages_tv/living/video_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ShortChart extends HongGuoVideo {
  _ShortChart(this.enter);
  final int Function() enter;
  @override
  Future<VideoBatch> load(
    VideoLane lane,
    VideoSession? account, {
    String cursor = '',
    String query = '',
    VideoAuthor? author,
    VideoPost? post,
  }) async {
    final cards = await AiShorts.starter(at: 1798196400);
    final selected = cards.singleWhere((p) => p.id == 'BV11CU8zNEWD');
    final seeds = [selected, ...cards.where((p) => p.id != selected.id && !p.title.contains('星河外卖员'))];
    return VideoBatch([
      for (final (i, p) in seeds.indexed)
        VideoPost(
          service: 'short',
          id: '${7700000000000000000 + i}',
          aid: 0,
          title: p.title,
          cover: p.cover,
          author: const VideoAuthor(0, 'AI 漫剧 · 全68集'),
          episodeCount: 68,
        ),
    ]);
  }

  @override
  Future<VideoPost> detail(VideoPost post, VideoSession? account) async {
    final combined = enter() == 2;
    return VideoPost(
      service: 'short',
      id: post.id,
      aid: 0,
      title: post.title,
      cover: post.cover,
      author: post.author,
      episodeCount: 68,
      available: combined ? 1 : 68,
      parts:
          combined
              ? const [VideoPart(HongGuoVideo.combinedId, '全集版', 0)]
              : [for (var i = 1; i <= 68; i++) VideoPart(i, '第$i集', 0)],
    );
  }

  @override
  Future<VideoStream> resolve(VideoPost post, VideoPart part, VideoSession? account, int quality) async =>
      throw VideoError.denied;
}

const _session = VideoSession(42, '测试成员', {'SESSDATA': 'test-only', 'bili_jct': 'csrf-test'});
const _user = VideoAuthor(7, '山野放映室');
const _post = VideoPost(
  service: 'bili',
  id: 'BV1000000000',
  aid: 400,
  title: '晨曦',
  author: _user,
  parts: [VideoPart(43, '出发', 210), VideoPart(45, '回家', 305)],
);
VideoReply _ok(dynamic data, {int code = 0, Map<String, String> cookies = const {}}) => (
  body: {'code': code, 'data': data},
  cookies: cookies,
);
const _titles = [
  '等一场日照金山',
  '一台相机的前世今生',
  '开往春天的列车',
  '小城的烟火',
  '猫咪的一天',
  '太阳系的秘密',
  '雨中的城市',
  '鲸的旅行',
  '我的桌面',
  '沙漠拉力赛',
  '光的方向',
];
VideoMap _item(int i) => {
  'bvid': 'BV${1000000000 + i}',
  'aid': 400 + i,
  'title': _titles[i % _titles.length],
  'owner': {'mid': i + 7, 'name': i == 0 ? '山野放映室' : '创作者 $i'},
  'duration': 1080 + i,
  'stat': {'view': 123456 + i},
};

// Keep the real ClipPlayer and its remote callbacks. Only the platform and
// Bilibili transport are replaced. No request can reach a media host.
class _OfflineSource extends BiliVideo {
  _OfflineSource()
    : super(
        http:
            (p, q, c, w) async => _ok({
              'item': [_item(0), _item(1)],
            }),
      );
  @override
  Future<VideoPost> detail(VideoPost post, VideoSession? account) async {
    details.add(post.id);
    return _post;
  }

  final details = <String>[];
  @override
  Future<VideoStream> resolve(VideoPost post, VideoPart part, VideoSession? user, int quality) async =>
      VideoStream(['https://sample.bilivideo.com/${part.id}.mp4'], 64, const {64: '720P', 16: '360P'}, const {});
}

class _PagedSource extends _OfflineSource {
  int loads = 0;
  VideoPost row(int i) => VideoPost(service: 'bili', id: 'BV100000000$i', aid: 400 + i, title: '系列$i', author: _user);
  @override
  Future<VideoBatch> load(
    VideoLane lane,
    VideoSession? account, {
    String cursor = '',
    String query = '',
    VideoAuthor? author,
    VideoPost? post,
  }) async {
    loads++;
    return cursor.isEmpty ? VideoBatch([row(0), row(1)], next: '2') : VideoBatch([row(1), row(2)]);
  }

  @override
  Future<VideoPost> detail(VideoPost post, VideoSession? account) async {
    details.add(post.id);
    return VideoPost(
      service: post.service,
      id: post.id,
      aid: post.aid,
      title: post.title,
      author: _user,
      parts: _post.parts,
      siblings: post.id == _post.id ? [row(0), row(5), row(6)] : const [],
    );
  }
}

class _PlayableShorts extends _ShortChart {
  _PlayableShorts() : super(() => 1);
  @override
  Future<VideoStream> resolve(VideoPost post, VideoPart part, VideoSession? user, int quality) async =>
      VideoStream(['https://sample.bilivideo.com/${part.id}.mp4'], 64, const {64: '720P'}, const {});
}

void main() {
  test('B站仅在本次会话内调后故障线路，保留唯一线路和来源校验', () {
    final api = BiliVideo();
    addTearDown(api.close);
    const a = 'https://slow.bilivideo.com/a', b = 'https://fast.bilivideo.cn/b', c = 'https://other.bilivideo.com/c';
    api.reportEdgeFailure('$a?session=test');
    expect(api.preferHealthy([a, b, c, b, 'https://evil.invalid/']), [b, c, a]);
    expect(api.preferHealthy([a]), [a]);
    final fresh = BiliVideo();
    addTearDown(fresh.close);
    expect(fresh.preferHealthy([a, b]), [a, b]);
  });
  TestWidgetsFlutterBinding.ensureInitialized();
  const vault = MethodChannel('living/vault');
  final memory = <String, String>{};
  setUp(() {
    memory.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return memory[call.arguments];
      if (call.method == 'write') {
        final args = call.arguments as Map;
        memory[args['key'] as String] = args['value'] as String;
      }
      return null;
    });
  });
  tearDown(() {
    Trial.reset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(vault, null);
  });
  test('AI drama ranking excludes stale and future releases, tutorials, duplicate episodes and unrelated clips', () {
    const now = 1798196400;
    VideoMap make(int id, String title, int days, int views) => {
      ..._item(id),
      'title': title,
      'tag': 'AI漫剧',
      'pic': 'https://i2.hdslb.com/a.jpg',
      'pubdate': now - days * 86400,
      'stat': {'view': views},
    };
    final rows = [
      make(0, '《远山》第一集', 18, 300000),
      make(1, '《云海》', 1, 5000),
      {...make(2, '《远山》第二集', 2, 2000), 'owner': _item(0)['owner']},
      make(3, 'AI漫剧制作教程', 0, 900000),
      make(4, '《旧作》', 91, 1000000),
      make(5, '《明天》', -1, 999999),
      make(6, '《小雨》', 20, 10),
      {...make(7, '普通作品', 1, 10000), 'tag': '生活'},
      {...make(8, '《雾》', 1, 900000), 'is_pay': 1},
    ];
    expect(AiShorts.rank(rows, now: now).map((p) => p.aid), [400, 401]);
    expect(AiShorts.rank(rows, now: now, newest: true).map((p) => p.aid), [401, 402]);
    expect(AiShorts.rank(rows, now: now, query: '云海').single.aid, 401);
    expect(videoIntent('打开AI短剧')?.action, VideoAction.drama);
    expect(videoIntent('打开红果短剧')?.action, VideoAction.drama);
  });
  test(
    'Short drama uses guest requests, refresh keeps the last good list on failure and never shares history',
    () async {
      final api = BiliVideo(
        http: (path, fields, cookies, write) async {
          expect(cookies, isEmpty);
          expect(write, isFalse);
          return _ok({}, code: -412);
        },
      );
      addTearDown(api.close);
      final vault = VideoVault('family', service: 'short');
      await vault.restore();
      const short = VideoPost(
        service: 'short',
        id: '7700000000000000000',
        aid: 0,
        title: '山河',
        author: _user,
        episodeCount: 68,
        available: 3,
      );
      await expectLater(vault.toggleGuest(_post, true, true), throwsA(VideoError.invalid));
      await vault.toggleGuest(short, true, true);
      await vault.record(const VideoMark(short, 1, 30, 210, 4));
      final bili = VideoVault('family');
      await bili.restore();
      expect(bili.later, isEmpty);
      expect(bili.history, isEmpty);
      final again = VideoVault('family', service: 'short');
      await again.restore();
      expect(again.history.single.key, short.key);
      expect(again.later.single.key, short.key);
      final s =
          VideoShelf(VideoLane.search)
            ..items = [_post]
            ..loaded = true;
      await s.more(
        api,
        null,
        refresh: true,
        valid: () => true,
        feed: (c) => AiShorts.discover(api, newest: false, query: '没有此作品', cursor: c),
      );
      expect(s.error, VideoError.blocked);
      expect(s.current?.key, _post.key);
    },
  );
  test('independent adult destination, no child entry or legacy tab reorder', () {
    expect(TvPage.adult.map((p) => p.label), ['搜索', '首页', '影视库', '视频', '直播', '音乐', '我的']);
    expect(TvPage.children, isNot(contains(TvPage.video)));
  });
  test('intent routing never sends an ordinary movie or a negative write to video', () {
    expect(videoIntent('在 B 站搜川西摄影')?.query, '川西摄影');
    expect(videoIntent('帮我看看B站影视飓风最近更新了什么')?.query, '影视飓风');
    expect(videoIntent('看看这个UP主最新一期', inVideo: true)?.action, VideoAction.latest);
    expect(videoIntent('把这个视频加入稍后看', inVideo: true)?.action, VideoAction.later);
    expect(videoIntent('不要把这个视频加入稍后看', inVideo: true), isNull);
    expect(videoIntent('帮我找聪明镇'), isNull);
    expect(videoIntent('找几个讲宇宙黑洞的高质量视频')?.action, VideoAction.find);
    expect(videoIntent('把这个 UP 主最新的三期加入稍后看', inVideo: true)?.index, 3);
    expect(videoIntent('不要把这个 UP 主最新三期加入稍后看', inVideo: true), isNull);
    expect(videoIntent('搜现在就出发'), isNull);
    expect(videoIntent('打开我的收藏', inVideo: true)?.action, VideoAction.favorites);
    expect(videoIntent('播放第三个视频', inVideo: true)?.index, 3);
    expect(videoIntent('去哔哩哔哩找几个关于宇宙黑洞的视频')?.query, '宇宙黑洞');
  });
  test('scan, confirmed, lost response at verification, verify once again, no QR replay', () async {
    int count = 0, reads = 0;
    final logs = <VideoMap>[];
    Trial.testSink = logs.add;
    final api = BiliVideo(
      http: (path, q, s, post) async {
        if (path.endsWith('generate')) {
          return _ok({'url': 'https://account.bilibili.com/scan?qrcode_key=sample-key', 'qrcode_key': 'sample-key'});
        }
        if (path.endsWith('poll')) {
          count++;
          if (count < 3) return _ok({'code': count == 1 ? 86101 : 86090});
          return _ok(
            {'code': 0, 'url': 'https://passport.bilibili.com/cross?DedeUserID=42&bili_jct=csrf-test'},
            cookies: {'SESSDATA': 'test-only', 'unwanted': 'abc'},
          );
        }
        expect(s.keys, unorderedEquals(['DedeUserID', 'SESSDATA', 'bili_jct']));
        if (++reads == 1) throw TimeoutException('test');
        return _ok({'isLogin': true, 'mid': 42, 'uname': '测试成员'});
      },
    );
    addTearDown(api.close);
    final code = await api.login();
    expect(await api.poll(code), isNull);
    expect(await api.poll(code), isNull);
    expect(code.scanned, isTrue);
    await expectLater(api.poll(code), throwsA(isA<TimeoutException>()));
    expect((await api.poll(code))!.uid, 42);
    expect(count, 3);
    code.cancel();
    await expectLater(api.poll(code), throwsA(VideoError.cancelled));
    expect(logs, isNotEmpty);
    expect(jsonEncode(logs), isNot(matches('sample-key|test-only|csrf-test|测试成员|bilibili')));
  });
  test('expired or mismatched identity cannot become an account', () async {
    final api = BiliVideo(
      http:
          (path, q, s, post) async =>
              _ok(path.endsWith('poll') ? {'code': 86038} : {'mid': 1, 'uname': '其他', 'isLogin': true}),
    );
    addTearDown(api.close);
    await expectLater(api.verify(_session), throwsA(VideoError.signedOut));
    await expectLater(api.poll(VideoQr('', 'a')), throwsA(VideoError.expired));
  });
  test('encrypted session switches isolate local lists, members and part bookmarks', () async {
    final store = VideoVault('甲');
    await store.restore();
    await store.toggleGuest(_post, true, true);
    await store.select(_session, () => true);
    expect(store.later, isEmpty);
    await store.record(const VideoMark(_post, 43, 100, 210, 200));
    await store.record(const VideoMark(_post, 45, 250, 305, 210));
    store.merge([const VideoMark(_post, 45, 123, 305, 120)]);
    expect(store.mark(_post)?.resume.inSeconds, 250);
    expect(store.mark(_post, 43)?.resume.inSeconds, 100);
    expect(store.history, hasLength(1));
    const next = VideoSession(66, '乙', {'SESSDATA': 'dummy', 'bili_jct': 'form'});
    await expectLater(store.select(next, () => false), throwsA(VideoError.cancelled));
    expect(store.current?.uid, 42);
    await store.select(next, () => true);
    expect(store.marks, isEmpty);
    final again = VideoVault('甲');
    await again.restore();
    expect(again.current?.uid, 66);
    await again.select(again.accounts.first, () => true, remove: next);
    expect(again.mark(_post)?.cid, 45);
    expect(again.accounts.single.uid, 42);
    await again.select(null, () => true);
    expect(again.later.single.key, _post.key);
    final other = VideoVault('乙');
    await other.restore();
    expect(other.accounts, isEmpty);
    expect(other.later, isEmpty);
    memory[other.key] = '{';
    await expectLater(other.restore(), throwsA(VideoError.storage));
    expect(other.writable, isFalse);
  });
  test('switch requests only open the chooser and never treat a nickname as authorization', () {
    for (final phrase in ['切换B站账号', '帮我换个哔哩哔哩账号', '打开 B 站账号', '登录B站', '添加哔哩哔哩账号']) {
      expect(videoIntent(phrase)?.action, VideoAction.accounts);
    }
    expect(videoIntent('切换账号', inVideo: true)?.action, VideoAction.accounts);
    expect(videoIntent('切换账号'), isNull);
    expect(videoIntent('不要切换B站账号'), isNull);
    expect(videoIntent('移除B站账号'), isNull);
    expect(videoIntent('在B站搜登录教程')?.action, VideoAction.find);
  });

  test('old v39 documents renew by UID while preserving same-video per-account progress, order and guest', () async {
    final v = VideoVault('共同使用');
    final logs = <VideoMap>[];
    Trial.testSink = logs.add;
    memory[v.key] = jsonEncode({
      'accounts': [
        {
          'uid': 42,
          'name': '山野',
          'cookies': {'SESSDATA': 'first-id', 'bili_jct': 'first-token'},
        },
        {
          'uid': 43,
          'name': '山野',
          'cookies': {'SESSDATA': 'second-id', 'bili_jct': 'second-token'},
        },
      ],
      'active': 42,
      'profiles': {},
    });
    await v.restore();
    expect(v.current?.avatar, isEmpty);
    await v.record(const VideoMark(_post, 43, 66, 210, 1));
    final second = v.accounts.last;
    await v.select(second, () => true);
    await v.record(const VideoMark(_post, 43, 155, 210, 2));
    final api = BiliVideo(
      http: (p, q, s, w) async => _ok({'mid': 42, 'uname': '改名之后', 'isLogin': true, 'face': '//i1.hdslb.com/user.jpg'}),
    );
    addTearDown(api.close);
    final renewed = await api.verify(_session);
    await v.select(renewed, () => true);
    await v.restore();
    expect(v.accounts.map((a) => a.uid), [42, 43]);
    expect(v.current?.name, '改名之后');
    expect(v.current?.avatar, 'https://i1.hdslb.com/user.jpg');
    expect(v.mark(_post, 43)?.position, 66);
    expect(memory[v.key], isNot(contains('first-id')));
    final g = v.generation;
    v.merge([const VideoMark(_post, 45, 110, 305, 8)]);
    await v.select(v.current, () => true, remove: second);
    expect(v.generation, g);
    expect(v.mark(_post, 45)?.position, 110);
    await v.select(second, () => true);
    expect(v.history, isEmpty);
    await v.select(null, () => true, remove: v.current);
    await v.restore();
    expect(v.current, isNull);
    expect(v.accounts.single.uid, 42);
    expect(v.marks, isEmpty);
    expect(jsonEncode(logs), isNot(matches('first-token|second-token|test-only|山野|改名之后|hdslb|SESSDATA|csrf-test')));
  });

  test('a delayed guest write, invalid cookies and a cancelled save cannot cross a switch', () async {
    final v = VideoVault('共用');
    await v.restore();
    await v.toggleGuest(_post, false, true);
    final change = v.select(_session, () => true);
    final pending = expectLater(v.toggleGuest(_post, false, false), throwsA(VideoError.cancelled));
    await change;
    await pending;
    expect(v.saved, isEmpty);
    const bad = VideoSession(43, '失配', {'SESSDATA': 'unused', 'bili_jct': 'test', 'DedeUserID': '44'});
    await expectLater(v.select(bad, () => true), throwsA(VideoError.mismatch));
    var checks = 0;
    await expectLater(v.select(null, () => ++checks < 2), throwsA(VideoError.cancelled));
    await v.restore();
    expect(v.current?.uid, 42);
    expect(v.accounts.single.name, '测试成员');
    expect(v.saved, isEmpty);
    await v.select(null, () => true);
    expect(v.saved.single.key, _post.key);
    expect(v.later, isEmpty);
  });

  test('storage errors leave the active identity and its previous document unchanged', () async {
    final v = VideoVault('写入失败');
    await v.restore();
    await v.select(_session, () => true);
    await v.record(const VideoMark(_post, 43, 67, 210, 1));
    final original = memory[v.key];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'write') throw PlatformException(code: 'full');
      return memory[call.arguments];
    });
    await expectLater(v.select(null, () => true, remove: v.current), throwsA(VideoError.storage));
    expect(v.current?.uid, 42);
    expect(v.mark(_post)?.position, 67);
    expect(memory[v.key], original);
  });

  test('a full household can renew a session without evicting any other login', () async {
    final v = VideoVault('容量');
    await v.restore();
    VideoSession entry(int i) => VideoSession(i, '账号$i', {'SESSDATA': 'test-$i', 'bili_jct': 'local'});
    for (int i = 1; i <= 10; i++) {
      await v.select(entry(i), () => true);
    }
    await expectLater(v.select(entry(11), () => true), throwsA(VideoError.limit));
    expect(v.current?.uid, 10);
    await v.select(entry(1), () => true);
    await v.restore();
    expect(v.current?.uid, 1);
    expect(v.accounts.map((v) => v.uid), List.generate(10, (i) => i + 1));
  });
  testWidgets('switch transaction rejects an offline or expired identity and discards old profile responses', (
    t,
  ) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    final v = VideoVault(lib.member);
    await v.restore();
    VideoSession entry(int id) =>
        VideoSession(id, '成员$id', {'SESSDATA': 'test-$id', 'bili_jct': 'form-$id', 'DedeUserID': '$id'});
    await v.select(entry(12), () => true);
    await v.select(entry(11), () => true);
    final node = FocusNode();
    final room = GlobalKey<VideoRoomState>();
    final oldHistory = Completer<VideoReply>();
    final started = t.binding.clock.now();
    final delayed = Completer<VideoReply>();
    var checks = 0, scanAs = 99;
    final requests = <(String, String)>[];
    final api = BiliVideo(
      http: (path, q, s, write) async {
        final id = s['DedeUserID'] ?? 'guest';
        final tail = path.split('/').last;
        requests.add((tail, id));
        VideoMap item(String title) => {..._item(0), 'title': '$title-$id'};
        if (tail == 'nav') {
          if (s['SESSDATA'] == 'test-12') {
            checks++;
            if (checks == 1) throw TimeoutException('offline');
            if (checks == 2) return delayed.future;
            if (checks == 3) return _ok(null, code: -101);
          }
          return _ok({'isLogin': true, 'mid': int.parse(id), 'uname': '成员$id'});
        }
        if (tail == 'generate') {
          return _ok({'url': 'https://account.bilibili.com/scan?qrcode_key=local', 'qrcode_key': 'local'});
        }
        if (tail == 'poll') {
          return _ok(
            {'code': 0},
            cookies: {'DedeUserID': '$scanAs', 'bili_jct': 'scan-csrf', 'SESSDATA': 'renew-$scanAs'},
          );
        }
        if (tail == 'rcmd') {
          return _ok({
            'item': [item('精选'), _item(1)],
          });
        }
        if (tail == 'cursor' && id == '11' && !oldHistory.isCompleted) return oldHistory.future;
        if (tail == 'cursor') {
          return _ok({
            'list': [
              {
                ...item('历史'),
                'history': {'business': 'archive', 'cid': 31},
                'progress': 108,
                'view_at': 44,
              },
            ],
          });
        }
        if (tail == 'list-all') {
          return _ok({
            'list': [
              {'id': id},
            ],
          });
        }
        if (tail == 'list') {
          return _ok({
            'medias': [item('收藏')],
          });
        }
        if (tail == 'web') {
          return _ok({
            'list': [item('排队')],
          });
        }
        if (tail == 'all') {
          return _ok({
            'items': [
              {
                'modules': {
                  'module_author': {'mid': 23, 'name': '创作人$id'},
                  'module_dynamic': {
                    'major': {'archive': item('动态')},
                  },
                },
              },
            ],
          });
        }
        return _ok({});
      },
    );
    Future<void> tick() async {
      await t.pump();
      await t.pump(const Duration(milliseconds: 10));
      await t.pump(const Duration(milliseconds: 218));
      await t.pump();
      expect(t.takeException(), isNull);
    }

    Future<void> key(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await tick();
    }

    Future<void> command(VideoAction action) async {
      room.currentState!.command(VideoIntent(action));
      await tick();
    }

    const right = LogicalKeyboardKey.arrowRight,
        up = LogicalKeyboardKey.arrowUp,
        back = LogicalKeyboardKey.escape,
        ok = LogicalKeyboardKey.select;
    await t.pumpWidget(
      MaterialApp(
        home: Material(
          child: VideoRoom(
            key: room,
            library: lib,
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
    await tick();
    expect(find.text('精选-11'), findsWidgets);
    for (final (action, title) in [
      (VideoAction.following, '动态'),
      (VideoAction.queue, '排队'),
      (VideoAction.favorites, '收藏'),
    ]) {
      await command(action);
      expect(find.text('$title-11'), findsWidgets);
    }
    await command(VideoAction.open);
    await key(up);
    await key(up);
    await key(ok);
    expect(find.text('选择哔哩哔哩账号'), findsOneWidget);
    await key(LogicalKeyboardKey.arrowLeft);
    expect(checks, 0);
    await key(ok);
    expect(find.text(VideoError.offline.message), findsOneWidget);
    await v.restore();
    expect(v.current?.uid, 11);
    await key(ok);
    expect(checks, 2);
    await key(ok);
    expect(checks, 2);
    await key(back);
    delayed.complete(_ok({'isLogin': true, 'mid': 12, 'uname': '成员12'}));
    await tick();
    await v.restore();
    expect(v.current?.uid, 11);
    await command(VideoAction.accounts);
    await key(LogicalKeyboardKey.arrowLeft);
    await key(ok);
    expect(find.text('重新登录 成员12'), findsOneWidget);
    await t.pump(const Duration(seconds: 2));
    await tick();
    expect(find.text(VideoError.mismatch.message), findsOneWidget);
    await v.restore();
    expect(v.accounts.map((v) => v.uid), [12, 11]);
    expect(v.current?.uid, 11);
    scanAs = 12;
    await key(ok);
    await t.pump(const Duration(seconds: 2));
    await t.pump();
    expect(find.text('精选-11'), findsNothing);
    await tick();
    await v.restore();
    expect(v.current?.uid, 12);
    expect(v.accounts.map((v) => v.uid), [12, 11]);
    expect(find.text('精选-12'), findsWidgets);
    final start = requests.length;
    expect(t.binding.clock.now().difference(started), lessThan(const Duration(seconds: 9)));
    oldHistory.complete(
      _ok({
        'list': [
          {
            ..._item(0),
            'title': '旧账号历史',
            'history': {'business': 'archive', 'cid': 31},
            'progress': 10,
            'view_at': 999,
          },
        ],
      }),
    );
    await tick();
    for (final (action, title) in [
      (VideoAction.history, '历史'),
      (VideoAction.following, '动态'),
      (VideoAction.queue, '排队'),
      (VideoAction.favorites, '收藏'),
    ]) {
      await command(action);
      expect(find.text('$title-12'), findsWidgets);
      expect(find.text('$title-11'), findsNothing);
      expect(find.text('旧账号历史'), findsNothing);
    }
    expect(requests.skip(start).map((r) => r.$2), everyElement('12'));
    await command(VideoAction.accounts);
    await t.sendKeyDownEvent(ok);
    await t.pump(const Duration(milliseconds: 540));
    await t.sendKeyUpEvent(ok);
    await tick();
    await key(right);
    await key(ok);
    await tick();
    await v.restore();
    expect(v.current, isNull);
    expect(v.accounts.single.uid, 11);
    expect(find.text('精选-guest'), findsWidgets);
    await command(VideoAction.accounts);
    await key(ok);
    expect(find.text('登录哔哩哔哩'), findsOneWidget);
    await lib.switchMember('另一位');
    await tick();
    await t.pump(const Duration(seconds: 3));
    expect(find.text('登录哔哩哔哩'), findsNothing);
    expect(find.text('成员11'), findsNothing);
    await v.restore();
    expect(v.current, isNull);
    final other = VideoVault(lib.member);
    await other.restore();
    expect(other.accounts, isEmpty);
    await t.pumpWidget(const SizedBox());
    lib.dispose();
    node.dispose();
  });
  test('strict origin and identity, no auth headers in media, unsupported preview and split stream', () async {
    int count = 0;
    final api = BiliVideo(
      http: (path, q, s, post) async {
        expect(q['cid'], '45');
        expect(q['qn'], '64');
        count++;
        return _ok({
          'quality': 64,
          'accept_quality': [64, 16],
          'accept_description': ['720P', '360P'],
          'is_preview': count == 2 ? 1 : 0,
          'durl': [
            {
              'url': 'https://edge.bilivideo.com/test',
              'backup_url': ['https://edge.bilivideo.com.evil.invalid/', 'https://user@edge.bilivideo.com/x'],
            },
            if (count == 3) {'url': 'https://edge.bilivideo.com/two'},
          ],
        });
      },
    );
    addTearDown(api.close);
    Future<VideoStream> play() => api.resolve(_post, _post.parts.last, _session, 64);
    final response = await play();
    expect(response.headers.keys, unorderedEquals(['User-Agent', 'Referer']));
    expect(response.urls, hasLength(1));
    expect(response.qualities.length, 2);
    await expectLater(play(), throwsA(VideoError.denied));
    await expectLater(play(), throwsA(VideoError.unsupported));
    await expectLater(api.resolve(_post, const VideoPart(7, '', 4), _session, 64), throwsA(VideoError.invalid));
    expect(isBiliCdn(Uri.parse('https://a.bilivideo.com/v')), isTrue);
    for (final u in [
      'http://a.bilivideo.com/v',
      'https://a.bilivideo.com.bad/v',
      'https://user@a.bilivideo.cn/v',
      'https://127.0.0.1/v',
    ]) {
      expect(isBiliCdn(Uri.parse(u)), isFalse);
    }
  });
  test('pagination, identical titles and stale responses do not move the selection', () async {
    final late = Completer<VideoReply>();
    final api = BiliVideo(
      http: (p, q, s, w) async {
        switch (q['page']) {
          case '1':
            return _ok({
              'numPages': 3,
              'result': [_item(1), _item(2)],
            });
          case '2':
            return _ok({
              'numPages': 3,
              'result': [_item(2), _item(12)],
            });
          default:
            return late.future;
        }
      },
    );
    addTearDown(api.close);
    final shelf = VideoShelf(VideoLane.search, query: '风景');
    await shelf.more(api, null, valid: () => true);
    shelf.index = 1;
    await shelf.more(api, null, valid: () => true);
    expect(shelf.items, hasLength(3));
    expect(shelf.current?.aid, 402);
    final task = shelf.more(api, null, valid: () => true);
    shelf.cancel();
    late.complete(
      _ok({
        'result': [_item(3)],
      }),
    );
    await task;
    expect(shelf.items, hasLength(3));
  });
  test('membership writes use CSRF, folder, item and part identity with no ambiguous retries', () async {
    final writes = <Map<String, String>>[];
    final api = BiliVideo(
      http: (p, q, s, w) async {
        if (!w) {
          return _ok({
            'list': [
              {'id': 81, 'attr': 0},
            ],
          });
        }
        expect(q['csrf'], 'csrf-test');
        writes.add(q);
        if (writes.length == 4) throw TimeoutException('test');
        return _ok(null);
      },
    );
    addTearDown(api.close);
    await api.later(_session, _post, true);
    await api.save(_session, _post, true);
    await api.history(_session, const VideoMark(_post, 45, 30, 100, 3));
    await expectLater(api.later(_session, _post, false), throwsA(VideoError.uncertain));
    expect(writes, hasLength(4));
    expect(writes[1]['add_media_ids'], '81');
    expect(writes[2]['cid'], '45');
  });

  test('only the selected CDN edge can serve the identical resource', () {
    final src = Uri.parse('https://upos-sz-mirrorhw.bilivideo.com/video.mp4?test=1');
    final edge = src.replace(host: 'zz12.yirujs.com');
    expect(biliMediaRedirect(src, edge), isTrue);
    expect(isBiliCdn(edge), isFalse);
    for (final bad in [
      edge.replace(scheme: 'http'),
      edge.replace(port: 8080),
      edge.replace(userInfo: 'test'),
      edge.replace(path: '/other'),
      edge.replace(query: 'test=2'),
      edge.replace(host: 'zz12.yirujs.com.invalid'),
    ]) {
      expect(biliMediaRedirect(src, bad), isFalse);
    }
    expect(biliMediaRedirect(edge, src), isFalse);
  });
  test('close revokes an in-flight load without waiting for a network timeout', () async {
    final slow = Completer<VideoReply>();
    final api = BiliVideo(http: (path, q, c, w) => slow.future);
    final request = api.load(VideoLane.featured, null);
    api.close();
    await expectLater(request, throwsA(VideoError.cancelled));
    slow.complete(
      _ok({
        'item': [_item(1)],
      }),
    );
  });
  test('匿名空间不可见时只列出同一 UID 的公开搜索结果', () async {
    final api = BiliVideo(
      http: (path, q, c, w) async {
        if (path.startsWith('/x/space/')) return _ok(null, code: -403);
        expect(q['keyword'], _user.name);
        return _ok({
          'result': [
            for (final id in [8, 7])
              {'author': _user.name, 'mid': id, 'title': '公开投稿', 'aid': id, 'bvid': 'BV100000000$id'},
          ],
        });
      },
    );
    addTearDown(api.close);
    final batch = await api.load(VideoLane.creator, null, author: _user);
    expect(batch.posts.single.author.id, _user.id);
  });
  test('history accepts only archive items and dynamic feed keeps creator ID', () async {
    final api = BiliVideo(
      http: (path, q, c, w) async {
        if (path.contains('dynamic')) {
          return _ok({
            'items': [
              {
                'modules': {
                  'module_author': {'mid': 17, 'name': '甲'},
                  'module_dynamic': {
                    'major': {
                      'archive': {'aid': '400', 'bvid': _post.id, 'title': '日出', 'duration_text': '11:00'},
                    },
                  },
                },
              },
            ],
          });
        }
        return _ok({
          'list': [
            {
              'history': {'business': 'archive', 'oid': 400, 'bvid': _post.id, 'cid': 43},
              'progress': 120,
              'title': '日出',
              'duration': 240,
              'view_at': 101,
            },
            {
              'history': {'business': 'live', 'oid': 400, 'bvid': _post.id, 'cid': 43},
              'title': '直播',
            },
          ],
        });
      },
    );
    addTearDown(api.close);
    final history = await api.load(VideoLane.history, _session);
    expect(history.marks.single.fraction, .5);
    final feed = await api.load(VideoLane.following, _session);
    expect(feed.posts.single.author.id, 17);
    expect(feed.posts.first.seconds, 660);
  });
  testWidgets('video home D-pad, separate profiles, favorite, part list and cancel', (t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final library = LivingLibrary(await SharedPreferences.getInstance());
    final node = FocusNode();
    await t.runAsync(() async {
      final starters = await AiShorts.starter(at: 1798196400);
      expect(starters, hasLength(28));
      if (const bool.fromEnvironment('EXPORT_TV')) {
        for (final p in starters) {
          final asset = AssetImage(AiShorts.asset(p.cover)!);
          final key = await asset.obtainKey(ImageConfiguration.empty);
          final codec = await ui.instantiateImageCodec(await File(asset.assetName).readAsBytes());
          final frame = await codec.getNextFrame();
          PaintingBinding.instance.imageCache.putIfAbsent(
            key,
            () => OneFrameImageStreamCompleter(Future.value(ImageInfo(image: frame.image))),
          );
          codec.dispose();
        }
      }
    });
    final target = GlobalKey();
    final room = GlobalKey<VideoRoomState>();
    int back = 0, loginUid = 41, shortDetails = 0;
    const export = bool.fromEnvironment('EXPORT_TV');
    const dir = String.fromEnvironment('TV_PREVIEW_DIR', defaultValue: 'build/preview394');
    const path = 'https://i0.hdslb.com/video39-illustration';
    if (export) {
      await t.runAsync(() async {
        await loadLivingFonts();
        final bytes = await File('docs/living/video-hub/art/summit.png').readAsBytes();
        final image = await ui.instantiateImageCodec(bytes, targetWidth: 1600);
        final first = await image.getNextFrame();
        final key = await const ResizeImage(
          NetworkImage(path, headers: BiliVideo.headers),
          width: 1600,
        ).obtainKey(ImageConfiguration.empty);
        PaintingBinding.instance.imageCache.putIfAbsent(
          key,
          () => OneFrameImageStreamCompleter(Future.value(ImageInfo(image: first.image))),
        );
        final thumb = await const ResizeImage(
          NetworkImage(path, headers: BiliVideo.headers),
          width: 360,
        ).obtainKey(ImageConfiguration.empty);
        PaintingBinding.instance.imageCache.putIfAbsent(
          thumb,
          () => OneFrameImageStreamCompleter(Future.value(ImageInfo(image: first.image.clone()))),
        );
        image.dispose();
        final codec = await ui.instantiateImageCodec(await File('docs/living/video-hub/art/films.png').readAsBytes());
        final atlas = (await codec.getNextFrame()).image;
        final w = atlas.width / 3, h = atlas.height / 3;
        for (var i = 0; i < 9; i++) {
          final recorder = ui.PictureRecorder();
          final canvas = Canvas(recorder);
          canvas.drawImageRect(
            atlas,
            Rect.fromLTWH(i % 3 * w, i ~/ 3 * h, w, h).deflate(2),
            const Rect.fromLTWH(0, 0, 360, 203),
            Paint()..filterQuality = FilterQuality.medium,
          );
          final pic = recorder.endRecording();
          final tile = await pic.toImage(360, 203);
          pic.dispose();
          final big = await ResizeImage(
            NetworkImage('$path-$i', headers: BiliVideo.headers),
            width: 1024,
          ).obtainKey(ImageConfiguration.empty);
          PaintingBinding.instance.imageCache.putIfAbsent(
            big,
            () => OneFrameImageStreamCompleter(Future.value(ImageInfo(image: tile.clone()))),
          );
          final tileKey = await ResizeImage(
            NetworkImage('$path-$i', headers: BiliVideo.headers),
            width: 360,
          ).obtainKey(ImageConfiguration.empty);
          PaintingBinding.instance.imageCache.putIfAbsent(
            tileKey,
            () => OneFrameImageStreamCompleter(Future.value(ImageInfo(image: tile))),
          );
        }
        codec.dispose();
        atlas.dispose();
      });
    }
    final api = BiliVideo(
      http: (p, q, s, w) async {
        final list = [
          for (var i = 0; i < 19; i++) {..._item(i), if (export) 'pic': i == 0 ? path : '$path-${(i - 1) % 9}'},
        ];
        if (p.endsWith('poll')) {
          return _ok(
            {'code': 0},
            cookies: {'SESSDATA': 'local-$loginUid', 'bili_jct': 'local-token', 'DedeUserID': '$loginUid'},
          );
        }
        if (p.endsWith('nav')) {
          final uid = int.parse(s['DedeUserID']!);
          return _ok({'mid': uid, 'uname': uid == 41 ? '山野' : '小满', 'isLogin': true});
        }
        if (p.endsWith('rcmd')) return _ok({'item': list});
        if (p.endsWith('popular')) return _ok({'list': list});

        if (p.endsWith('view')) {
          return _ok({
            ..._item(1),
            'pages': [
              {'cid': 21, 'part': '夏'},
              {'cid': 22, 'part': '秋'},
            ],
          });
        }
        if (p.endsWith('playurl')) return _ok({}, code: -10403);
        if (p.endsWith('generate')) {
          return _ok({'url': 'https://account.bilibili.com/scan?qrcode_key=fake', 'qrcode_key': 'fake'});
        }
        return _ok({'result': list});
      },
    );
    Future<void> settle() async {
      await t.pump();
      await t.pump(const Duration(milliseconds: 20));
      await t.pump(const Duration(milliseconds: 480));
      await t.pump();
      expect(t.takeException(), isNull);
    }

    Future<void> key(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await settle();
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

    await t.pumpWidget(
      RepaintBoundary(
        key: target,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData.dark(),
          home: Material(
            child: VideoRoom(
              key: room,
              shortClock: 1798196400,
              shortSource: () => _ShortChart(() => ++shortDetails),
              library: library,
              active: true,
              panelFocus: node,
              onHeader: () => back++,
              onSearch: () {},
              source: api,
            ),
          ),
        ),
      ),
    );
    node.requestFocus();
    await settle();
    expect(find.text('等一场日照金山'), findsNWidgets(2));
    final arrow = find.byKey(const ValueKey('video-platform-arrow'));
    final arrowX = t.getCenter(arrow).dx;
    expect(arrowX, closeTo(112, 1));
    await capture('video-featured');
    const right = LogicalKeyboardKey.arrowRight,
        down = LogicalKeyboardKey.arrowDown,
        up = LogicalKeyboardKey.arrowUp,
        left = LogicalKeyboardKey.arrowLeft,
        ok = LogicalKeyboardKey.select,
        exit = LogicalKeyboardKey.escape;
    room.currentState!.command(const VideoIntent(VideoAction.later));
    await settle();
    expect(find.text('已加入稍后看'), findsWidgets);
    await t.pump(const Duration(seconds: 4));
    await key(down);
    await key(down);
    expect(find.text('开往春天的列车'), findsNWidgets(2));
    await t.pump();
    await capture('video-grid');
    await key(down);
    expect(find.text('小城的烟火'), findsNWidgets(2));
    await key(up);
    await key(up);
    expect(find.text('一台相机的前世今生'), findsNWidgets(2));
    await key(ok);
    await settle();
    expect(find.text('当前账号没有播放权限'), findsOneWidget);
    await key(exit);
    expect(find.text('当前账号没有播放权限'), findsOneWidget);
    await key(exit);
    await settle();
    expect(find.text('一台相机的前世今生'), findsNWidgets(2));
    await key(up);
    await key(up);
    await key(right);
    await key(right);
    await key(down);
    expect(find.textContaining('登录哔哩哔哩'), findsOneWidget);
    await key(up);
    await key(right);
    await key(down);
    expect(find.text('等一场日照金山'), findsNWidgets(2));
    await key(up);
    await key(right);
    await key(right);
    expect(find.text('搜短剧'), findsNothing);
    await key(ok);
    expect(find.text('扫码添加账号'), findsOneWidget);
    await key(exit);
    await settle();
    for (var i = 0; i < 6; i++) {
      await key(left);
    }
    await key(ok);
    expect(find.text('视频平台'), findsOneWidget);
    final pickerPosition = t.getTopLeft(find.text('视频平台'));
    expect(pickerPosition.dx, lessThan(260));
    expect(pickerPosition.dy, inInclusiveRange(72, 154));
    expect(find.text('短剧'), findsOneWidget);
    await key(down);
    await key(down);
    await key(ok);
    await settle();
    expect(find.text('AI 漫剧'), findsOneWidget);
    expect(find.text('执笔'), findsNothing);
    expect(find.text('星河外卖员：智械危机'), findsWidgets);
    expect(t.getTopLeft(find.text('短剧')).dx, lessThan(t.getTopLeft(find.text('AI 漫剧')).dx));
    expect(t.getCenter(arrow).dx, closeTo(arrowX, .01));
    await capture('short-drama');
    await key(up);
    await key(right);
    await key(down);
    expect(find.text('星河外卖员：智械危机'), findsNWidgets(2));
    // The channel-to-list down key has already settled for 500ms.
    await t.pump(const Duration(milliseconds: 499));
    expect(shortDetails, 0);
    await t.pump(const Duration(milliseconds: 1));
    await settle();
    expect(shortDetails, 1);
    expect(find.text('当前账号没有播放权限'), findsOneWidget);
    expect(find.text('播放列表'), findsOneWidget);
    await key(exit);
    await settle();
    room.currentState!.command(videoIntent('播放短剧星河外卖员第七集')!);
    await settle();
    expect(find.text('手机扫码打开红果作品页'), findsNothing);
    expect(find.text(VideoError.shortCombined.message), findsOneWidget);
    expect(find.text('播放全集版'), findsOneWidget);
    expect(find.byType(ClipPlayer), findsNothing);
    await key(ok);
    await settle();
    expect(find.text('当前账号没有播放权限'), findsOneWidget);
    expect(shortDetails, 2);
    await key(exit);
    await settle();
    await key(exit); // Close the failed combined preview.
    await settle();
    await key(exit); // Leave the first voice search before requesting a new edition.
    await settle();
    room.currentState!.command(videoIntent('播放短剧星河外卖员第七集')!);
    await settle();
    expect(find.text(VideoError.shortCombined.message), findsNothing);
    expect(find.text('当前账号没有播放权限'), findsOneWidget);
    await key(exit);
    await settle();
    await key(right);
    expect(find.text('选集'), findsOneWidget);
    expect(find.text('1 / 68'), findsOneWidget);
    await capture('short-chapters');
    await key(down);
    await t.pump(const Duration(milliseconds: 1300));
    expect(find.text('2 / 68'), findsOneWidget);
    expect(shortDetails, 3);
    await key(exit); // Close the episode picker, keeping the failed preview navigable.
    await settle();
    await key(exit);
    await settle();
    await key(exit);
    await settle();
    await key(up);
    await key(left);
    await key(left);
    await key(left);
    await key(ok);
    expect(find.text('搜索红果短剧'), findsOneWidget);
    await key(exit);
    await settle();
    room.currentState!.command(const VideoIntent(VideoAction.open, service: 'bili'));
    await settle();
    expect(find.text('哔哩哔哩'), findsOneWidget);
    expect(find.text('AI 漫剧'), findsNothing);
    room.currentState!.command(const VideoIntent(VideoAction.find, query: '山路'));
    await settle();
    expect(find.textContaining('山路'), findsWidgets);
    await key(exit);
    await key(exit);
    expect(back, 1);
    Future<void> picker() async {
      room.currentState!.command(const VideoIntent(VideoAction.accounts));
      await settle();
      expect(find.text('选择哔哩哔哩账号'), findsOneWidget);
    }

    Future<void> scan() async {
      await key(ok);
      expect(find.text('登录哔哩哔哩'), findsOneWidget);
      await t.pump(const Duration(seconds: 2));
      await settle();
      await settle();
      expect(find.text('选择哔哩哔哩账号'), findsNothing);
    }

    await picker();
    await scan();
    expect(find.text('山野'), findsOneWidget);
    loginUid = 42;
    await picker();
    await key(right);
    await scan();
    expect(find.text('小满'), findsOneWidget);
    await picker();
    await key(left);
    expect(find.text('使用中'), findsOneWidget);
    await capture('video-accounts');
    await key(ok);
    await settle();
    expect(find.text('山野'), findsOneWidget);
    expect(find.text('小满'), findsNothing);
    await picker();
    await key(right);
    await t.sendKeyDownEvent(ok);
    await t.pump(const Duration(milliseconds: 600));
    await t.sendKeyUpEvent(ok);
    await settle();
    expect(find.text('从本机移除'), findsOneWidget);
    await key(ok); // default action is cancel
    expect(find.text('小满'), findsOneWidget);
    await t.sendKeyDownEvent(ok);
    await t.pump(const Duration(milliseconds: 600));
    await t.sendKeyUpEvent(ok);
    await settle();
    await key(right);
    await key(ok);
    await settle();
    final store = VideoVault(library.member);
    await store.restore();
    expect(store.accounts.single.uid, 41);
    expect(store.current?.uid, 41);
    await picker();
    await key(right);
    await key(right);
    await key(ok);
    await settle();
    await store.restore();
    expect(store.current, isNull);
    expect(store.later.single.aid, 400);
    expect(store.accounts.single.name, '山野');
    await t.pumpWidget(const SizedBox());
    library.dispose();
    node.dispose();
  });
  for (final mode in ['feed', 'parts', 'season', 'back', 'hold', 'recovery', 'short', 'short parts']) {
    testWidgets('Remote playback order and confirmed end: $mode', (t) async {
      t.view.physicalSize = const Size(960, 540);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      SharedPreferences.setMockInitialValues({});
      final lib = LivingLibrary(await SharedPreferences.getInstance());
      final focus = FocusNode();
      final shorts = mode.startsWith('short');
      final api = _PagedSource();
      final bridge = t.binding.defaultBinaryMessenger;
      const channel = MethodChannel('com.ghosten.player/player');
      final sources = <MethodCall>[];
      bridge.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'setSource') sources.add(call);
        return call.method == 'canPip' ? false : null;
      });
      addTearDown(() => bridge.setMockMethodCallHandler(channel, null));
      await t.pumpWidget(
        MaterialApp(
          home: Material(
            child: VideoRoom(
              library: lib,
              active: true,
              panelFocus: focus,
              source: api,
              shortClock: 1798196400,
              shortSource: _PlayableShorts.new,
              onHeader: () {},
              onSearch: () {},
            ),
          ),
        ),
      );
      focus.requestFocus();
      Future<void> wait(int ms) async {
        await t.pump(Duration(milliseconds: ms));
        await t.pump();
        await t.pump();
        expect(t.takeException(), isNull);
      }

      ClipPlayer clip() => t.widget<ClipPlayer>(find.byType(ClipPlayer));
      const down = LogicalKeyboardKey.arrowDown,
          up = LogicalKeyboardKey.arrowUp,
          ok = LogicalKeyboardKey.select,
          back = LogicalKeyboardKey.escape;
      Future<void> hit(LogicalKeyboardKey key) async {
        await t.sendKeyEvent(key);
        await wait(500);
      }

      Future<void> event(String method, Object value) async {
        await bridge.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall(method, value)),
          null,
        );
        await t.pump();
      }

      Future<void> nativeEnd() async {
        final before = sources.length;
        await event('duration', 210000);
        await event('updateStatus', 'playing');
        await event('position', 1000);
        // A desktop test has no Android surface. Model only the separate
        // rendered-frame acknowledgement, then drive the actual status channel.
        clip().onVerified!();
        await event('position', 203000);
        expect(sources.length, before);
        await event('position', 209000);
        await event('updateStatus', 'ended');
      }

      void finish() {
        final player = clip();
        player.onVerified!();
        player.onEnded!();
      }

      const right = LogicalKeyboardKey.arrowRight,
          left = LogicalKeyboardKey.arrowLeft,
          menu = LogicalKeyboardKey.contextMenu;
      await wait(20);
      await wait(600);
      if (shorts) {
        await hit(up);
        await hit(left);
        await hit(ok);
        expect(find.text('视频平台'), findsOneWidget);
        await hit(down);
        await hit(down);
        await hit(ok);
        await wait(600);
        expect(find.text('AI 漫剧'), findsOneWidget);
        await hit(up);
        await hit(right);
        await hit(down);
        await wait(1000);
      } else {
        await hit(down);
        await hit(up);
        await wait(1000);
      }
      await wait(100);
      expect(clip().videoSplit, isTrue);
      final first = clip();
      first.onEnded!();
      await wait(100);
      expect(sources, hasLength(1), reason: 'unverified EOF must not switch');
      if (mode == 'feed') {
        await hit(ok);
        await nativeEnd();
        await wait(200);
        expect(clip().videoSplit, isFalse);
        expect(api.details, ['BV1000000000', 'BV1000000001']);
        expect(clip().asset, endsWith('43.mp4'));
        first.onEnded!();
        await wait(50);
        expect(api.details, hasLength(2));
        finish();
        await wait(200);
        expect(api.details.last, 'BV1000000002');
        expect(clip().onEnded, isNull);
        expect(api.loads, 2);
      } else if (mode == 'hold') {
        await hit(ok);
        await t.sendKeyDownEvent(ok);
        await wait(550);
        await t.sendKeyUpEvent(ok);
        await wait(380);
        expect(find.text('选择分 P'), findsWidgets);
        await hit(back);
        expect(clip().videoSplit, isFalse);
      } else if (mode == 'recovery') {
        await event('updateStatus', 'error');
        await wait(200);
        expect(find.text('更改清晰度'), findsWidgets);
        await hit(right);
        await hit(ok);
        expect(find.text('清晰度'), findsWidgets);
        await hit(back);
        await hit(left);
        await hit(ok);
        expect(sources, hasLength(2));
        expect(api.details, hasLength(1));
      } else if (mode == 'short') {
        await nativeEnd();
        await wait(200);
        expect(clip().asset, endsWith('1.mp4'));
        expect(clip().title, isNot(first.title));
      } else {
        await hit(right);
        if (mode == 'season') await hit(menu);
        if (mode == 'back') {
          finish();
          await wait(200);
          expect(api.details, hasLength(1));
          await hit(back);
          expect(api.details.last, 'BV1000000001');
        } else {
          await hit(ok);
          finish();
          await wait(200);
          expect(clip().videoSplit, isTrue);
          if (mode == 'season') {
            expect(api.details.last, 'BV1000000005');
            finish();
            await wait(200);
            expect(api.details.last, 'BV1000000006');
            expect(clip().onEnded, isNull);
          } else {
            expect(clip().asset, endsWith(shorts ? '2.mp4' : '45.mp4'));
            if (!shorts) expect(clip().onEnded, isNull);
          }
        }
      }
      await t.pumpWidget(const SizedBox());
      focus.dispose();
      lib.dispose();
    });
  }

  testWidgets('Only settled video rows preview, OK goes straight to full and never opens a duplicate player', (
    t,
  ) async {
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    final focus = FocusNode();
    final api = _OfflineSource();
    final bridge = t.binding.defaultBinaryMessenger;
    const channel = MethodChannel('com.ghosten.player/player');
    final sources = <MethodCall>[];
    bridge.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setSource') sources.add(call);
      return call.method == 'canPip' ? false : null;
    });
    addTearDown(() => bridge.setMockMethodCallHandler(channel, null));
    await t.pumpWidget(
      MaterialApp(
        home: Material(
          child: VideoRoom(
            library: lib,
            active: true,
            panelFocus: focus,
            source: api,
            onHeader: () {},
            onSearch: () {},
          ),
        ),
      ),
    );
    focus.requestFocus();
    Future<void> wait(int ms) async {
      await t.pump(Duration(milliseconds: ms));
      await t.pump();
      await t.pump();
      expect(t.takeException(), isNull);
    }

    ClipPlayer clip() => t.widget<ClipPlayer>(find.byType(ClipPlayer));
    const down = LogicalKeyboardKey.arrowDown,
        up = LogicalKeyboardKey.arrowUp,
        ok = LogicalKeyboardKey.select,
        back = LogicalKeyboardKey.escape;
    await wait(10);
    await wait(1500);
    expect(api.details, isEmpty);
    await t.sendKeyEvent(down);
    await wait(700);
    await t.sendKeyEvent(up);
    await wait(999);
    expect(api.details, isEmpty);
    await wait(1);
    await wait(120);
    expect(api.details, ['BV1000000000']);
    expect(clip().videoSplit, isTrue);
    final first = sources.length;
    expect(first, 1);
    await t.sendKeyEvent(ok);
    await wait(150);
    expect(clip().videoSplit, isFalse);
    expect(sources, hasLength(first));
    await t.sendKeyEvent(down);
    await wait(480);
    expect(clip().videoSplit, isTrue);
    expect(api.details, hasLength(1));
    await t.sendKeyEvent(ok);
    await wait(120);
    expect(clip().videoSplit, isFalse);
    expect(api.details.last, 'BV1000000001');
    await wait(1200);
    expect(api.details, hasLength(2));
    expect(sources, hasLength(2));
    await t.sendKeyEvent(up);
    await wait(999);
    expect(api.details, hasLength(2));
    await wait(1);
    await wait(120);
    expect(api.details, hasLength(3));
    expect(clip().videoSplit, isTrue);
    await t.sendKeyEvent(up);
    await wait(120);
    expect(find.byType(ClipPlayer), findsNothing);
    await t.sendKeyEvent(down);
    await wait(700);
    await t.sendKeyEvent(back);
    await wait(1200);
    expect(api.details, hasLength(3));
    await t.sendKeyEvent(down);
    await wait(600);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await wait(1500);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await wait(80);
    expect(api.details, hasLength(3));
    await t.pumpWidget(const SizedBox());
    focus.dispose();
    lib.dispose();
  });

  testWidgets('video player binds real part IDs, discards false progress and resumes at last verified point', (
    t,
  ) async {
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    final node = FocusNode();
    final bridge = t.binding.defaultBinaryMessenger;
    const player = MethodChannel('com.ghosten.player/player');
    final calls = <MethodCall>[];
    bridge.setMockMethodCallHandler(player, (call) async {
      calls.add(call);
      return call.method == 'canPip' ? false : null;
    });
    addTearDown(() => bridge.setMockMethodCallHandler(player, null));
    await t.pumpWidget(
      MaterialApp(
        home: Material(
          child: VideoRoom(
            library: lib,
            active: true,
            panelFocus: node,
            onHeader: () {},
            onSearch: () {},
            source: _OfflineSource(),
          ),
        ),
      ),
    );
    node.requestFocus();
    Future<void> settle() async {
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 70));
      }
      expect(t.takeException(), isNull);
    }

    ClipPlayer clip() => t.widget<ClipPlayer>(find.byType(ClipPlayer));
    await settle();
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await settle();
    expect(clip().asset, endsWith('43.mp4'));
    expect(clip().playbackList!().names, hasLength(2));
    expect(calls.where((v) => v.method == 'setSource'), hasLength(1));
    expect(clip().videoSplit, isFalse);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pump(const Duration(milliseconds: 120));
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle();
    expect(calls.where((v) => v.method == 'setSource'), hasLength(1));
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await settle();
    expect(clip().videoSplit, isFalse);
    await t.binding.handlePopRoute();
    await settle();
    expect(clip().videoSplit, isTrue);
    expect(calls.where((v) => v.method == 'setSource'), hasLength(1));
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle();
    expect(find.text('分 P'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle();
    await t.pump(const Duration(milliseconds: 1100));
    expect(clip().asset, endsWith('43.mp4'));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle();
    expect(calls.where((v) => v.method == 'setSource'), hasLength(1));
    clip().onProgress(const Duration(seconds: 20), const Duration(seconds: 210));
    await settle();
    expect(memory, isEmpty);
    clip().onVerified!();
    clip().onCheckpoint!(const Duration(seconds: 44), const Duration(seconds: 210));
    await settle();
    expect(memory, isNotEmpty);
    final old = clip();
    old.onChannel!(1);
    await settle();
    expect(clip().asset, endsWith('45.mp4'));
    expect(clip().start, Duration.zero);
    old.onProgress(const Duration(seconds: 200), const Duration(seconds: 210));
    clip().onChannel!(-1);
    await settle();
    expect(clip().start.inSeconds, 44);
    expect(clip().onFailure!(ClipProblem.denied), isFalse);
    await t.binding.handlePopRoute();
    await settle();
    expect(find.byType(ClipPlayer), findsNothing);
    expect(find.text('全屏续播'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    for (var i = 0; i < 4; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    }
    await settle();
    expect(find.text('晨曦'), findsNWidgets(2));
    await t.pumpWidget(const SizedBox());
    node.dispose();
    lib.dispose();
  });
  testWidgets('global search separates ordinary submissions into a reachable group', (t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    final seen = <VideoIntent>[];
    final api = BiliVideo(
      http:
          (p, q, c, w) async => _ok({
            'result': [_item(1), _item(2), _item(3)],
          }),
    );
    addTearDown(api.close);
    await t.pumpWidget(
      MaterialApp(home: Material(child: SearchPage(library: lib, onOpen: (_) {}, onVideo: seen.add, videoSource: api))),
    );
    await t.pump();
    for (final k in [LogicalKeyboardKey.keyX, LogicalKeyboardKey.keyY, LogicalKeyboardKey.browserSearch]) {
      await t.sendKeyEvent(k);
      await t.pump();
    }
    await t.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('哔哩哔哩'), findsOneWidget);
    expect(find.byType(VideoTile), findsNWidgets(3));
    await t.tap(find.byType(VideoTile).first);
    expect(seen.single.batch!.posts.first.aid, 401);
    await t.tap(find.text('在 YouTube 搜索'));
    expect(seen.last.service, 'youtube');
    expect(seen.last.batch, isNull);
    expect(seen.last.query, seen.first.query);
    await t.pumpWidget(const SizedBox());
    lib.dispose();
  });
}
