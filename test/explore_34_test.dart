import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_living.dart';
import 'package:ghosten_player/pages_tv/living/explore_ui.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/motion.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/vod_quality.dart';
import 'package:ghosten_player/pages_tv/living/watch_hub.dart';
import 'package:ghosten_player/pages_tv/living/watch_intent.dart';
import 'package:ghosten_player/pages_tv/living/weekly.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Opt-in only for the isolated public catalogue preview. Normal tests stay offline.
class _PublicArtPreview extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  const online =
      bool.fromEnvironment('PREVIEW_PUBLIC_ART') &&
      String.fromEnvironment('EXPLORE_CATALOG') != '' &&
      String.fromEnvironment('EXPORT_EXPLORE') != '';
  final binding = online ? _PublicArtPreview() : TestWidgetsFlutterBinding.ensureInitialized();
  const vault = MethodChannel('living/vault');
  late Map<String, String> state;
  late LivingLibrary lib;
  late WatchHub hub;
  setUpAll(loadLivingFonts);
  setUp(() async {
    state = {};
    SharedPreferences.setMockInitialValues({});
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') {
        if (call.arguments.toString().startsWith('explore.cache.') && state.containsKey('public')) {
          return state['public'];
        }
        return state[call.arguments];
      }
      if (call.method == 'write') {
        if (state['fail-write'] == 'yes') throw PlatformException(code: 'disk-full');
        final arg = call.arguments as Map<Object?, Object?>;
        state[arg['key']! as String] = arg['value']! as String;
      }
      return null;
    });
    lib = LivingLibrary(await SharedPreferences.getInstance());
    hub = WatchHub.of(lib);
  });
  tearDown(() {
    hub.unmount();
    lib.dispose();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, null);
  });
  test('Release matching uses both names and episode labels survive gaps and extras', () {
    final d = hub.discovery;
    final release = DiscoverTitle({
      'id': 'maze.38052',
      'title': '末日地堡',
      'original': 'Silo',
      'year': 2023,
      'kind': 'series',
    });
    VodTitle series(String name, String year, List<String> episodes) => VodTitle(
      name,
      [for (final label in episodes) VodEpisode(label, 'fixture')],
      year: year,
      category: '剧集',
      id: 'fixture',
    );
    final original = series('Silo', '2023', ['花絮', '第 1 集', '第 3 集']);
    expect(d.matches(release, original), isTrue);
    expect(d.matches(release, series('末日地堡', '2023', ['第 1 集'])), isTrue);
    expect(d.matches(release, series('末日地堡', '2024', ['第 1 集'])), isFalse);
    expect(d.matches(release, series('Silo', '2023', [])), isFalse);
    expect(d.target(Work.result(original)), 1);
    expect(d.playbackLabel(Work.result(original)), '播放第 1 集');
    expect(d.playbackLabel(Work.result(series('Silo', '2023', ['预告片', '第 3 集']))), isEmpty);
  });
  test('The film has no player route before a real binding', () {
    final movie = DiscoverTitle.moon;
    expect(movie.tile.isDiscovery, isTrue);
    expect(movie.tile.online, isNull);
    expect(movie.tile.hasClip, isFalse);
    expect(movie.tile.movie, isNull);
    expect(DiscoverTitle.art('https://127.0.0.1/private.jpg'), isEmpty);
    expect(DiscoverTitle.art('https://image.tmdb.org@127.0.0.1/private.jpg'), isEmpty);
    expect(DiscoverTitle.art('https://image.tmdb.org/t/a.jpg'), isNotEmpty);
  });
  DiscoverTitle fixture(
    String id,
    int year, {
    String? score = '8.2',
    String source = 'TVmaze',
    int? rank,
    String? title,
    String? premiere,
    bool series = false,
  }) => DiscoverTitle({
    'id': id,
    'title': title ?? id,
    'kind': series ? 'series' : 'film',
    'year': year,
    'poster': 'https://image.tmdb.org/t/a.jpg',
    'text': '简介',
    'label': source,
    'score': score,
    'chartRank': rank,
    'premiere': premiere,
  });
  test('Freshness and rating floors survive daily rotation and a thin pool', () {
    final today = DateTime(2026, 3, 12);
    final all = [
      for (var i = 0; i < 12; i++) fixture('new$i', 2025 + i % 2),
      for (var i = 0; i < 5; i++) fixture('mid$i', 2022 + i % 3),
      for (var i = 0; i < 10; i++) fixture('old$i', 2000 + i, score: '9.5'),
      fixture('future', 2026, premiere: '2026-04-01', score: '9.9'),
      fixture('tooNew', 2027, score: '10'),
      fixture('unverified', 2026, source: '榜单', score: '10'),
      fixture('tooFew', 2026, source: 'TMDB', score: '10'),
      DiscoverTitle.moon,
    ];
    final items = DiscoverRanking.select(all, today: today);
    expect(items, hasLength(12));
    expect(items.take(8).every((r) => r.id.startsWith('new') && r.hero.isEmpty), isTrue);
    expect(items.skip(8).take(3).every((r) => r.id.startsWith('mid')), isTrue);
    expect(items.last.id, startsWith('old'));
    expect(DiscoverRanking.select(all.reversed, today: today), items);
    expect(DiscoverRanking.select(all, today: DateTime(2026, 3, 13)), isNot(equals(items)));
    final few = DiscoverRanking.select([
      for (var i = 0; i < 8; i++) fixture('hot$i', 2026, score: null, rank: i + 1),
      fixture('bad', 2026, score: '5.0', rank: 1),
      fixture('high', 2025, score: '8.5'),
      fixture('mislabel', 2026, score: 'NaN', rank: 1),
      fixture('classic', 2011, score: '8.4'),
      ...all.where((r) => r.year < 2010),
    ], today: today);
    expect(few.map((r) => r.id).take(3), ['high', 'hot0', 'hot1']);
    expect(few, hasLength(4));
    expect(few.last.id, startsWith('old'));
    expect(DiscoverRanking.browse(all, today: today).where((r) => r.open), hasLength(1));
  });
  test('Offline series identity restores local art, typed aliases and remake isolation', () async {
    state['public'] = jsonEncode({
      'items': [
        fixture('cn.same', 2011, series: true, title: '甄嬛传').record,
        fixture('cn.remake', 2026, series: true, title: '甄嬛传').record,
        fixture('cn.film', 2011, title: '甄嬛传').record,
      ],
    });
    final d = hub.discovery;
    await d.load(start: false);
    final original = d.catalog.singleWhere((r) => r.id == 'local.PbJuaKOnSzHmMX');
    expect(original.poster, 'assets/living/role-84bb73d2fc47cb28ce.jpg');
    expect((await rootBundle.load(original.poster)).lengthInBytes, greaterThan(1000));
    expect(original.names, contains('孙俪'));
    expect(d.catalog.where((r) => r.id == 'cn.same'), isEmpty);
    expect(d.catalog.where((r) => r.id == 'cn.film' || r.id == 'cn.remake'), hasLength(2));
    expect(
      d.picks(today: DateTime(2026, 12, 15), exclude: {'后宫甄嬛传'}).any((r) => r.nameKey == original.nameKey),
      isFalse,
    );
  });
  test('Only separate stalls on the same episode and route count', () {
    final p = BufferPressure();
    expect(p.record(1, 0, true, 5), isFalse);
    expect(p.record(1, 0, true, 7), isFalse);
    p.record(1, 0, false, 12);
    expect(p.record(1, 0, true, 17), isTrue);
    expect(p.record(2, 0, true, 33), isFalse);
    expect(p.record(2, 1, true, 41), isFalse);
    p.record(2, 1, false, 410);
    expect(p.record(2, 1, true, 660), isFalse);
  });
  test('Voice wish statements reject negation and ambiguous questions', () {
    for (final t in ['我想看', '这部我想看', '把这部加入想看', '找到了提醒我']) {
      expect(exploreIntent(t), 'want', reason: t);
    }
    for (final t in ['不要加入想看', '这部我想看吗', '这部我不想看', '这个不是我想看的', '我想看电视剧']) {
      expect(exploreIntent(t), isNull);
    }
    expect(exploreIntent('把这部准备好，晚上看'), 'night');
    expect(exploreIntent('看看最近的高分短片'), '短片');
  });
  test('Open edition is really associated with the verified title', () async {
    final d = Discovery(hub);
    await d.load(start: false);
    await lib.attachOpenEdition(() => true);
    final w = d.match(DiscoverTitle.moon);
    expect(w, isNotNull);
    expect(w!.online!.episodes.single.routes.first.url, LivingLibrary.moonUrl);
    d.close();
  });
  test('WebM probe requires the document and a video stream', () async {
    final uri = Uri.parse(LivingLibrary.moonUrl);
    for (final (body, expected) in [('webm V_VP9', true), ('webm A_OPUS', false), ('<html>429', false)]) {
      final bytes = Uint8List.fromList([26, 69, 223, 163, ...ascii.encode(body), ...List.filled(560, 0)]);
      expect(await VodHttpProbe.inspect(uri, (_, _) async => bytes), expected);
    }
  });
  test('The queue survives restart and cancelling wins over a late response', () async {
    final pending = Completer<Map<String, dynamic>>();
    final started = Completer<void>();
    int calls = 0;
    final d = Discovery(
      hub,
      rpc: (p, b) async {
        if (p == 'explore') return {};
        calls++;
        started.complete();
        return pending.future;
      },
    );
    await d.load(start: false);
    final film = DiscoverTitle.moon;
    expect(d.catalog.length, greaterThan(15));
    expect(d.picks().any((e) => e.open), isFalse);
    expect(d.catalog.any((e) => e.open), isTrue);
    await Future.wait(List.generate(10, (_) => d.want(film)));
    expect(d.wishes.length, 1);
    expect(calls, 0);
    d.close();
    await d.load(start: false);
    expect(d.wishes.length, 1);
    final task = d.tick();
    await started.future;
    await d.remove(film);
    pending.complete({
      'id': film.id,
      'status': 'verified',
      'url': LivingLibrary.moonUrl,
      'bytes': 1084977963,
      'duration': 842,
    });
    await task;
    expect(calls, 1);
    expect(d.wishes, isEmpty);
    expect(d.playable(film), isNull);
    d.close();
  });
  test(
    'An ordinary series queues exactly one paired search and does not mistake space exhaustion for playback',
    () async {
      final starts = <Map<String, dynamic>>[];
      const id = '1aa11111eeee222233334444aaaa5555';
      final d = Discovery(
        hub,
        rpc: (path, data) async {
          if (path == 'rescue/start') {
            starts.add(data!);
            return {'id': id, 'status': 'pending'};
          }
          if (path == 'rescue/poll') return {'id': id, 'status': 'no_space'};
          return {};
        },
      );
      await d.load(start: false);
      final r = d.catalog.firstWhere((e) => e.title == '绝命毒师');
      await d.tick();
      expect(starts, isEmpty);
      await Future.wait(List.generate(10, (_) => d.want(r)));
      await d.tick();
      expect(starts.single, containsPair('title', r.title));
      expect(starts.single, containsPair('year', 2008));
      expect(starts.single, containsPair('season', 1));
      expect(starts.single, containsPair('episode', 1));
      expect(starts.single, containsPair('save', true));
      expect(starts.single['ref'], matches(RegExp(r'^w_[0-9a-f]{32}$')));
      await d.tick();
      expect(d.status(r), 'space');
      expect(d.playable(r), isNull);
      d.close();
    },
  );
  test('A saved original keeps its ID and gets the Chinese release even if the older synopsis is longer', () async {
    final old = fixture('maze.38052', 2023, series: true, title: 'Silo');
    old.record['text'] = 'Older synopsis. ' * 80;
    final incoming = {...old.record, 'title': '末日地堡', 'original': 'Silo', 'text': '居民世代生活在地下。'};
    state['public'] = jsonEncode({
      'items': [old.record],
    });
    final d = Discovery(
      hub,
      rpc:
          (p, b) async =>
              p == 'explore'
                  ? {
                    'v': 1,
                    'items': [
                      incoming,
                      {...incoming, 'year': 2024, 'title': '同名翻拍', 'text': '错配'},
                    ],
                  }
                  : {'status': 'disabled'},
    );
    await d.load(start: false);
    await d.want(d.catalog.firstWhere((q) => q.id == old.id));
    await d.tick();
    expect(d.wishes.single.title, '末日地堡');
    expect(d.wishes.single.text('original'), 'Silo');
    expect(d.wishes.single.text('text'), '居民世代生活在地下。');
    expect(d.current(old).id, old.id);
    expect(d.catalog.where((r) => r.id == old.id), hasLength(1));
    expect(d.picks(today: DateTime(2025)).any((r) => r.id == old.id), isFalse);
    d.close();
  });
  test('A failed vault mutation restores hidden cards, queue state and retry eligibility', () async {
    final d = Discovery(hub, rpc: (p, b) async => p == 'explore' ? {} : {'id': DiscoverTitle.moon.id, 'status': 'bad'});
    await d.load(start: false);
    final movie = DiscoverTitle.moon;
    state['fail-write'] = 'yes';
    await expectLater(d.hide(movie), throwsA(isA<PlatformException>()));
    expect(d.catalog.any((r) => r.open), isTrue);
    await d.want(movie);
    expect(d.wishes, isEmpty);
    state.remove('fail-write');
    await d.want(movie);
    await d.tick();
    expect(d.status(movie), 'later');
    state['fail-write'] = 'yes';
    await expectLater(d.retry(movie), throwsA(isA<PlatformException>()));
    expect(d.status(movie), 'later');
    await expectLater(d.remove(movie), throwsA(isA<PlatformException>()));
    expect(d.wishes.single.id, movie.id);
    state.remove('fail-write');
    await d.retry(movie);
    expect(d.status(movie), 'queued');
    await d.remove(movie);
    expect(d.wishes, isEmpty);
    d.close();
  });
  test('A partial public check without the verified continuous source stays pending', () async {
    final d = Discovery(
      hub,
      rpc:
          (_, _) async => {
            'id': DiscoverTitle.moon.id,
            'status': 'verified',
            'duration': 842,
            'url': LivingLibrary.moonUrl,
            'bytes': 1084977963,
          },
    );
    await d.load(start: false);
    await d.want(DiscoverTitle.moon);
    await d.tick();
    expect(d.playable(DiscoverTitle.moon), isNull);
    expect(d.status(DiscoverTitle.moon), 'later');
    d.close();
  });
  test('A PC outage and an HTML result cannot fabricate a ready title', () async {
    for (final fault in [true, false]) {
      final d = Discovery(
        hub,
        rpc: (p, b) async {
          if (fault) throw const SocketException('offline');
          return {
            'id': DiscoverTitle.moon.id,
            'status': 'verified',
            'duration': 842,
            'bytes': 9999999,
            'url': 'https://example.org/not-a-film',
          };
        },
      );
      await d.load(start: false);
      await d.want(DiscoverTitle.moon);
      await d.tick();
      expect(d.status(DiscoverTitle.moon), fault ? 'queued' : 'later');
      expect(d.playable(DiscoverTitle.moon), isNull);
      await d.remove(DiscoverTitle.moon);
      d.close();
    }
  });
  testWidgets('Real Home, D-pad, detail, wish and information with the public record', (t) async {
    t.view.devicePixelRatio = 2;
    t.view.physicalSize = const Size(1920, 1080);
    addTearDown(t.view.reset);
    const preview = String.fromEnvironment('TV_PREVIEW_DIR');
    const explicit = String.fromEnvironment('EXPORT_EXPLORE');
    final dir = explicit.isNotEmpty ? explicit : preview;
    const published = String.fromEnvironment('EXPLORE_CATALOG');
    if (published.isNotEmpty) state['public'] = File(published).readAsStringSync();
    final key = GlobalKey();
    await t.pumpWidget(RepaintBoundary(key: key, child: LivingApp(library: lib)));
    Future<void> wait() async {
      for (var n = 0; n < 6; n++) {
        await t.pump(const Duration(milliseconds: 115));
      }
      expect(t.takeException(), isNull);
    }

    await wait();
    await t.runAsync(() => hub.discovery.load(start: false));
    await wait();
    Future<void> shot(String name) async {
      if (dir.isEmpty ||
          (preview.isNotEmpty && name == 'home') ||
          online && !const ['home', 'categories'].contains(name)) {
        return;
      }
      if (preview.isNotEmpty) name = name == 'explore' ? 'explore-focus' : 'explore-$name';
      await wait();
      int loaded(Type type) =>
          t
              .widgetList<RawImage>(find.descendant(of: find.byType(type), matching: find.byType(RawImage)))
              .where((img) => img.image != null)
              .length;
      final grid = name == 'categories';
      bool backdropReady() {
        if (grid) return loaded(ExploreStrip) >= 12;
        final scene = t.widget<ExploreScene>(find.byType(ExploreScene));
        if (scene.item.hero.isEmpty) return loaded(ExploreScene) > 0;
        return t
            .widgetList<RawImage>(find.descendant(of: find.byType(ExploreScene), matching: find.byType(RawImage)))
            .any((img) => img.image != null && img.fit == BoxFit.fill);
      }

      for (var i = 0; i < (online ? 600 : 24); i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 45)));
        await t.pump(const Duration(milliseconds: 50));
        if (online) {
          if (loaded(ExploreStrip) >= 6 && backdropReady()) break;
        } else if (t.widgetList<RawImage>(find.byType(RawImage)).every((img) => img.image != null)) {
          break;
        }
      }
      if (online) {
        debugPrint('Public preview $name: ${loaded(ExploreStrip)} posters, ${loaded(ExploreScene)} scene images');
        expect(loaded(ExploreStrip), greaterThanOrEqualTo(grid ? 12 : 6));
        if (!grid) expect(loaded(ExploreScene), greaterThanOrEqualTo(1));
      }
      final pending = exploreFrame(key);
      await t.pump();
      await t.runAsync(() async {
        final bytes = await pending;
        await Directory(dir).create(recursive: true);
        await File('$dir/$name.png').writeAsBytes(bytes!);
      });
    }

    Future<void> press(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await wait();
    }

    expect(hub.discovery.visible, isTrue);
    expect(find.byType(ExploreStrip), findsWidgets);
    await press(LogicalKeyboardKey.arrowDown);
    expect(find.byType(ExploreScene), findsOneWidget);
    if (explicit.isNotEmpty) {
      final rail = t.widget<ExploreStrip>(find.byType(ExploreStrip).first);
      debugPrint(
        'public count ${hub.discovery.catalog.length}, visible ${DiscoverRanking.browse(hub.discovery.catalog, today: hub.discovery.catalogDay).length}, local ${hub.discovery.catalog.where((r) => WeeklyArt.ready(r.poster)).length}',
      );
      expect(rail.items, hasLength(42));
      expect(rail.items.every((r) => WeeklyArt.ready(r.poster)), isTrue);
      debugPrint(
        'Public rail ${rail.items.map((r) => [r.title, r.year, r.rating, r.text("label"), r.hero.isNotEmpty]).toList()}',
      );
    }
    await shot('home');
    expect(await TvMotion.exploreReview!.call('locate'), isTrue);
    await wait();
    await shot('explore');
    await press(LogicalKeyboardKey.select);
    expect(find.byType(ExploreDetail), findsOneWidget);
    expect(find.text('想看'), findsWidgets);
    expect(await TvMotion.exploreReview!.call('state'), 'unsaved');
    await shot('before');
    await press(LogicalKeyboardKey.select);
    expect(hub.discovery.wishes.length, 1);
    expect(hub.discovery.status(DiscoverTitle.moon), anyOf('queued', 'finding', 'checking'));
    await shot('saved');
    await press(LogicalKeyboardKey.arrowUp);
    await press(LogicalKeyboardKey.select);
    expect(find.byType(Dialog), findsOneWidget);
    await shot('synopsis');
    await press(LogicalKeyboardKey.escape);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowDown);
    await shot('credits');
    await press(LogicalKeyboardKey.escape);
    await press(LogicalKeyboardKey.escape);
    await wait();
    expect(find.byType(ExploreDetail), findsNothing);

    expect(find.byType(ExploreShelfPage), findsOneWidget);
    final owner = FocusManager.instance.primaryFocus?.context;
    expect(owner, isNotNull);
    expect(ModalRoute.of(owner!)?.isCurrent, isTrue, reason: 'Back must restore input to the visible shelf');
    await press(LogicalKeyboardKey.escape);
    expect(find.byType(ExploreShelfPage), findsNothing);
    final nav = Navigator.of(t.element(find.byType(ExploreStrip).first));
    Future<void> show(Widget page) async {
      unawaited(nav.push<void>(MaterialPageRoute<void>(builder: (_) => page)));
      await wait();
    }

    await show(ExploreShelfPage(hub.discovery, (_) {}, mine: true));
    expect(find.text('等待准备'), findsOneWidget);
    await shot('mine');
    await press(LogicalKeyboardKey.gameButtonB);
    expect(find.byType(ExploreShelfPage), findsNothing);
    await show(ExploreShelfPage(hub.discovery, (_) {}, initial: '剧集'));
    expect(find.byType(ExploreShelfPage), findsOneWidget);
    await shot('categories');
    if (explicit.isNotEmpty && !online) {
      final strip = find.descendant(of: find.byType(ExploreShelfPage), matching: find.byType(ExploreStrip));
      final shows = t.widget<ExploreStrip>(strip).items;
      final pos = shows.indexWhere((r) => r.id == 'local.PbJuaKOnSzHmMX');
      expect(pos, greaterThanOrEqualTo(0));
      for (var n = 0; n < pos; n++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await t.pump(const Duration(milliseconds: 80));
      }
      await wait();
      expect(t.widget<ExploreStrip>(strip).index, pos);
      await shot('zhenhuan');
    }
    await press(LogicalKeyboardKey.escape);
    final showWithCast = hub.discovery.catalog.firstWhere((r) => r.title == '绝命毒师');
    await show(ExploreDetail(hub.discovery, showWithCast, play: (_, _) {}, open: (_) {}));
    expect(showWithCast.names.length, greaterThan(6));
    if (published.isNotEmpty) expect(showWithCast.text('text'), isNotEmpty);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowRight);
    await shot('ensemble');
    await press(LogicalKeyboardKey.select);
    expect(find.byType(Dialog), findsOneWidget);
    await press(LogicalKeyboardKey.escape);
    await press(LogicalKeyboardKey.arrowUp);
    await press(LogicalKeyboardKey.arrowUp);
    await press(LogicalKeyboardKey.select);
    expect(find.byType(Dialog), findsOneWidget);
    await shot('reading');
    await press(LogicalKeyboardKey.escape);
    await press(LogicalKeyboardKey.escape);
    await press(LogicalKeyboardKey.escape);
    await t.pumpWidget(const SizedBox.shrink());
    await wait();
    // Real NetworkImage clients retire their idle pooled connections after 15 seconds.
    if (online) await t.pump(const Duration(seconds: 16));
  });
}
