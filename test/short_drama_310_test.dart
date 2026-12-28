import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/short_drama.dart';
import 'package:ghosten_player/pages_tv/living/trial.dart';
import 'package:ghosten_player/pages_tv/living/video_intent.dart';
import 'package:ghosten_player/pages_tv/living/video_room.dart';
import 'package:ghosten_player/pages_tv/living/video_source.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/vod_quality.dart';
import 'package:ghosten_player/pages_tv/living/watch_intent.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Probe implements VodProbe {
  _Probe(this.run);
  final Future<VodSample?> Function(Uri) run;
  bool stopped = false;
  @override
  void cancel() {
    stopped = true;
  }

  @override
  Future<VodSample?> sample(Uri uri) => run(uri);
}

String _response(String host, {int year = 2024, int count = 24, bool html = false}) => jsonEncode({
  'page': 1,
  'pagecount': 1,
  'total': 1,
  'list': [
    {
      'vod_id': 62,
      'vod_name': '执笔',
      'vod_year': '$year',
      'type_name': '国产剧',
      'vod_play_from': 'hls',
      'vod_play_url': [
        for (int i = 1; i <= count; i++) '第$i集${i == count ? "完结" : ""}\$https://$host/$i.${html ? "html" : "m3u8"}',
      ].join('#'),
    },
  ],
});
VodTitle _show(String name, int length, {String year = '2024', int skip = 0, String category = '短剧'}) => VodTitle(
  name,
  [for (int i = 1; i <= length; i++) VodEpisode('第${i == skip ? i + 1 : i}集', 'https://sample.test/$i.m3u8')],
  year: year,
  category: category,
  id: 'curated:$name',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const vault = MethodChannel('living/vault');
  final data = <String, String>{};
  late LivingLibrary lib;
  setUp(() async {
    data.clear();
    SharedPreferences.setMockInitialValues({});
    lib = LivingLibrary(await SharedPreferences.getInstance());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return data[call.arguments];
      if (call.method == 'write') {
        final args = call.arguments as Map;
        data[args['key'] as String] = args['value'] as String;
      }
      return null;
    });
  });
  tearDown(() {
    lib.dispose();
    Trial.reset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(vault, null);
  });
  test('regional short series, no fake episodes or different cuts', () {
    expect(shortPremieres.fold(0, (n, e) => n + e.count), 242);
    final ed = shortPremieres.first;
    expect(ed.matches(_show('执笔', 24)), isTrue);
    expect(ed.matches(_show('执笔', 24, year: '2025')), isFalse);
    expect(ed.matches(_show('执笔', 24, skip: 7)), isFalse);
    expect(ed.matches(_show('执笔', 23)), isFalse);
    expect(ed.matches(_show('执笔', 24, category: '花絮')), isFalse);
    final duplicate = _show('执笔', 24)..episodes[4] = VodEpisode('第5集', 'https://sample.test/1.m3u8');
    expect(ed.matches(duplicate), isFalse);
    expect(isShortDrama(_show('其他', 1)), isFalse);
    expect(isShortDrama(_show('其他', 120, category: '微短剧')), isTrue);
    expect(isShortDrama(_show('其他', 20, category: '国产剧')), isFalse);
    expect(episodeNumber('第24集 完结')?.number, 24);
    expect(episodeNumber('第24集花絮'), isNull);
    expect(episodeNumber('全集完结'), isNull);
    expect(episodeNumber('第2集上大结局'), isNull);
    expect(_show('连续剧', 24).canAdvance(22), isTrue);
  });
  test('resume sorts to top and preserves ordinal and title identity', () {
    final t =
        _show('盲心千金', 30, year: '2023')
          ..updatedAt = 30
          ..last = 24;
    t.episodes[24]
      ..position = 120000
      ..duration = 120000;
    final cards = dramaShelf([Work.result(t), Work.result(_show('单条', 1)), Work.result(_show('短篇', 120))]);
    expect(cards.length, 11);
    expect(cards.first.edition.name, '盲心千金');
    expect(cards.first.resume, 25);
    expect(cards.first.matches('MXQJ'), isTrue);
    expect(cards.first.continuing, isTrue);
    t.last = 29;
    t.episodes[29]
      ..position = 60000
      ..duration = 60000;
    expect(cards.first.continuing, isFalse);
    expect(dramaShelf(const []).first.stamp, 0);
  });
  test('voice routing keeps brands, negative commands and player scope distinct', () {
    expect(videoIntent('打开短剧')?.action, VideoAction.drama);
    expect(videoIntent('接着看短剧')?.action, VideoAction.dramaResume);
    final v = videoIntent('帮我播放短剧《执笔》第十二集');
    expect(v?.query, '执笔');
    expect(v?.action, VideoAction.dramaPlay);
    expect(v?.index, 12);
    expect(videoIntent('跳到第26集', inDrama: true)?.index, 26);
    expect(videoIntent('跳到第26集'), isNull);
    expect(videoIntent('别播放短剧执笔'), isNull);
    expect(videoIntent('不要打开短剧'), isNull);
    expect(videoIntent('播放短剧执笔第0集'), isNull);
    expect(videoIntent('B站搜索短剧')?.action, isNot(VideoAction.dramaPlay));
  });
  test('short episode prefetch is bounded, never competes with starvation', () {
    int depth(int at, int buffer, {bool starving = false}) => prefetchDepth(
      Duration(seconds: at),
      const Duration(seconds: 90),
      Duration(seconds: buffer),
      starving,
      shortDrama: true,
    );
    expect(depth(5, 50), 0);
    expect(depth(35, 5), 0);
    expect(depth(35, 20, starving: true), 0);
    expect(depth(35, 20), 1);
    expect(depth(90, 20), 0);
  });
  test('approval, selected episode probe, save to vault, real projection and re-open', () async {
    final options = await DramaLookup.options(lib);
    expect(options.length, 3);
    expect(data, isEmpty);
    expect(await DramaLookup.enable(lib, options, () => false), isFalse);
    expect(await DramaLookup.enable(lib, options, () => true), isTrue);
    expect(await DramaLookup.options(lib), isEmpty);
    expect(lib.providers.length, 3);
    final seen = <String>[];
    final lookup = DramaLookup(
      read: (uri) async {
        expect(uri.queryParameters['wd'], '执笔');
        if (uri.host == options.last.origin) throw const FormatException();
        return _response(uri.host == options.first.origin ? 'failed.test' : 'healthy.test');
      },
      probe:
          () => _Probe((uri) async {
            seen.add(uri.path);
            return uri.host == 'healthy.test' ? const VodSample(23, 134) : null;
          }),
    );
    final work = await lookup.resolve(lib, DramaCard(shortPremieres.first), 6, () => true);
    expect(seen, isNotEmpty);
    expect(seen.toSet(), {'/7.m3u8'});
    expect(work, isNotNull);
    expect(work!.online!.episodes.length, 24);
    expect(work.online!.episodes[6].url, 'https://healthy.test/7.m3u8');
    expect(work.online!.canAdvance(22), isTrue);
    expect(lib.resolve(work), isNotNull);
    expect((await VodLibrary.publicTitles(lib.member)).length, 1);
    expect(await VodLibrary.publicTitles('另一个成员'), isEmpty);
    expect(dramaShelf(lib.agentWorks).first.work?.id, work.id);
  });
  test('cancellation interrupts slow media and prevents writes or late handover', () async {
    final options = await DramaLookup.options(lib);
    final ready = Completer<void>();
    final delayed = Completer<VodSample?>();
    final probe = _Probe((_) async {
      ready.complete();
      return delayed.future;
    });
    final request = DramaLookup(read: (_) async => _response('late.test'), probe: () => probe);
    final answer = request.find(shortPremieres.first, options.take(1), episode: 1);
    await ready.future.timeout(const Duration(seconds: 4));
    request.cancel();
    expect(await answer, isNull);
    expect(probe.stopped, isTrue);
    delayed.complete(const VodSample(3, 10));
    await Future<void>.delayed(Duration.zero);
    expect(data, isEmpty);
  });
  test('incomplete, unavailable, HTML and denied sources never start', () async {
    final options = await DramaLookup.options(lib);
    for (final payload in [
      _response('a.test', html: true),
      _response('a.test', year: 2025),
      _response('a.test', count: 22),
    ]) {
      final request = DramaLookup(read: (_) async => payload);
      expect(await request.find(shortPremieres.first, options), isNull);
    }
    final failed = DramaLookup(read: (_) async => throw const FormatException());
    expect(await failed.find(shortPremieres.first, options), isNull);
    expect(failed.unavailable, isTrue);
    expect(await DramaLookup().find(shortPremieres.first, const []), isNull);
  });
  testWidgets('real TV panel selects 1/25/26/80/120 in a long library series and restores the item', (t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    final source = BiliVideo(
      http:
          (p, q, c, w) async => (
            body: <String, dynamic>{
              'code': 0,
              'data': {'item': <dynamic>[]},
            },
            cookies: <String, String>{},
          ),
    );
    final node = FocusNode();
    final room = GlobalKey<VideoRoomState>();
    final played = <int>[];
    final invoked = <String>[];
    final profile = _Profile(await SharedPreferences.getInstance());
    await t.pumpWidget(
      MaterialApp(
        home: Material(
          child: VideoRoom(
            key: room,
            library: profile,
            active: true,
            panelFocus: node,
            onHeader: () {},
            onSearch: () {},
            source: source,
            onPlayDrama: (work, index) async {
              invoked.add(work.title);
              played.add(index + 1);
            },
          ),
        ),
      ),
    );
    node.requestFocus();
    Future<void> tick() async {
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      await t.pump();
      expect(t.takeException(), isNull);
    }

    Future<void> key(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await tick();
    }

    await tick();
    const down = LogicalKeyboardKey.arrowDown,
        right = LogicalKeyboardKey.arrowRight,
        ok = LogicalKeyboardKey.select,
        exit = LogicalKeyboardKey.escape;
    final state = room.currentState!;
    state.command(videoIntent('播放短剧样例长篇第一集')!);
    await tick();
    final visible = t.widgetList<Text>(find.byType(Text)).map((w) => w.data).toList();
    expect(played, [1], reason: visible.toString());
    expect(invoked.single, '样例长篇');
    await key(down); // ranges
    await key(down); // first episode
    for (int i = 0; i < 4; i++) {
      await key(down);
      await key(right);
    }
    expect(find.text('播放 第 25 集'), findsOneWidget);
    await key(ok);
    await key(right);
    await key(ok);
    expect(played, [1, 25, 26]);
    await key(exit);
    expect(find.text('样例长篇'), findsNWidgets(2));
    for (final ordinal in [80, 120]) {
      state.command(videoIntent('播放短剧样例长篇第$ordinal集')!);
      await tick();
      expect(find.text('播放 第 $ordinal 集'), findsOneWidget);
    }
    expect(played, [1, 25, 26, 80, 120]);
    state.command(videoIntent('播放短剧样例长篇第121集')!);
    await tick();
    expect(played, [1, 25, 26, 80, 120]);
    expect(find.text('这部剧没有这一集'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    profile.dispose();
    node.dispose();
  });
}

class _Profile extends LivingLibrary {
  _Profile(super.prefs);
  final item = Work.result(_show('样例长篇', 120));
  @override
  List<Work> get agentWorks => [item];
  @override
  Work? resolve(Work w) => identical(item, w) ? item : null;
}
