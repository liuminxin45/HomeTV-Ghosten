import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_living.dart';
import 'package:ghosten_player/pages_tv/living/art.dart';
import 'package:ghosten_player/pages_tv/living/cinema.dart';
import 'package:ghosten_player/pages_tv/living/cloud_dav.dart';
import 'package:ghosten_player/pages_tv/living/cloud_library.dart';
import 'package:ghosten_player/pages_tv/living/initials.dart';
import 'package:ghosten_player/pages_tv/living/legacy_index.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const vault = MethodChannel('living/vault');
  final data = <String, String>{};
  final reads = <String>[];
  late LivingLibrary lib;
  late SharedPreferences prefs;
  late VodLibrary store;
  final sample = File('assets/living/cinema.json').readAsStringSync();

  setUp(() async {
    data.clear();
    reads.clear();
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    lib = LivingLibrary(prefs);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'contains') return data.containsKey(call.arguments);
      if (call.method == 'read') {
        reads.add(call.arguments as String);
        return data[call.arguments];
      }
      if (call.method == 'write') {
        final args = call.arguments as Map<Object?, Object?>;
        data[args['key']! as String] = args['value']! as String;
      }
      if (call.method == 'delete') data.remove(call.arguments);
      return null;
    });
    store = VodLibrary(lib.member);
    final source = VodSource.parse(sample, address: 'assets/living/cinema.json', id: 'cinema');
    store.sources.add(source);
    await store.saveSources();
    store.titles.add(parseVod('私人影片 https://media.example.org/film.mp4'));
    await store.save();
    reads.clear();
  });
  tearDown(() {
    lib.dispose();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, null);
  });
  test(
    'Subscriptions project into home, local pinyin search and favorites, never read manual playback links or unselected account contents',
    () async {
      expect(titleInitials('大象之梦 2026: IMAX'), 'dxzm2026imax');
      await lib.refreshPublic();
      expect(lib.groups.keys, containsAll(['今日推荐', '电影', '动漫']));
      expect(lib.groups['今日推荐']!.length, store.online.length);
      expect(lib.search('私 人'), isEmpty);
      expect(lib.search('D X Z M').single.title, '大象之梦');
      expect(lib.search('剧集').single.online!.episodes, hasLength(4));
      expect(lib.search('春').where((i) => i.online != null).single.title, '开放动画短片集');
      final movie = lib.search('dxzm').single;
      await lib.toggle(movie);
      expect(lib.saved(movie), isTrue);
      await lib.toggle(lib.films.first);
      expect(lib.favorites, hasLength(2));
      expect(prefs.getStringList('living.bundled.v1.saved'), ['sintel']);
      expect(
        reads.every((key) => key.startsWith('vod.pub.') || key.startsWith('cinema.v1.') || key == 'qi.directories.v1'),
        isTrue,
      );
      await lib.switchMember('儿童');
      await lib.refreshPublic();
      expect(lib.groups, isEmpty);
      expect(lib.search('dxzm'), isEmpty);
      expect(lib.favorites, isEmpty);
      expect(lib.resolve(movie), isNull);
      await lib.switchMember('家人');
      await lib.refreshPublic();
      expect(lib.groups, isEmpty);
      await lib.switchMember('家庭');
      await lib.refreshPublic();
      expect(lib.saved(movie), isTrue);
      expect(lib.groups['今日推荐'], isNotEmpty);
    },
  );
  test('the same film on the bundled shelf and online has one card and still offers its local sample', () async {
    final full = store.online.singleWhere((t) => t.name == '辛特尔');
    full.episodes.first
      ..position = 3000
      ..duration = 80000;
    await store.saveSources();
    await lib.refreshPublic();
    await lib.record(lib.films.first, const Duration(seconds: 7), const Duration(seconds: 28));
    final card = lib.shelfWorks.singleWhere((w) => w.title == '辛特尔');
    expect(card.online, isNotNull);
    expect(lib.search('辛特尔').where((w) => w.title == '辛特尔'), hasLength(1));
    expect(lib.recent.where((w) => w.title == '辛特尔'), hasLength(1));
    expect(lib.position(card).inSeconds, 3);
    expect(lib.position(lib.bundledClip(card)!).inSeconds, 7);
  });

  test('a local biography matches both readings of 传 and its alternate title', () async {
    store.sources.add(
      VodSource.parse(
        '{"name":"样例","titles":[{"id":"story","name":"甄嬛传","category":"剧集","year":"2011","url":"https://example.org/story.mp4"}]}',
        address: 'https://example.org/list.json',
        id: 'drama',
      ),
    );
    await store.saveSources();
    await lib.refreshPublic();
    for (final term in ['ZHZ', 'ZHC', '后宫·甄嬛传', '甄嬛传']) {
      expect(lib.search(term).single.title, '甄嬛传', reason: term);
    }
    expect(lib.shelfWorks.any((w) => w.title == '甄嬛传'), isFalse);
  });

  test('shelf excludes private labels even after a favorite and resume, keeping the underlying records', () async {
    final account = CloudAccount('https://example.org/movies', 'user', 'test-password');
    await CloudLibrary(account, const [CloudEntry('Proxies.mkv'), CloudEntry('兰香如故.mkv')]).save();
    await LegacyIndex.setEnabled(lib.member, true);
    await lib.refreshPublic();
    final label = lib.search('Proxies').single;
    expect(lib.artworkReport(label)['shelfReason'], 'label');
    await lib.toggle(label);
    await lib.recordCinema(label.online!, 0, 0, const Duration(minutes: 5), const Duration(minutes: 45));
    await lib.refreshPublic();
    expect(lib.favorites.map((w) => w.title), contains('Proxies'));
    expect(lib.recent.map((w) => w.title), contains('Proxies'));
    expect(lib.shelfWorks.map((w) => w.title), isNot(contains('Proxies')));
    expect(lib.shelfWorks.map((w) => w.title), contains('兰香如故'));
  });

  test('private home hides samples until the current profile explicitly enables them', () async {
    final account = CloudAccount('https://example.org/movies', 'user', 'test-password');
    final old = lib.films.first;
    await lib.toggle(old);
    await CloudLibrary(account, const [CloudEntry('明日之约.mkv')]).save();
    await LegacyIndex.setEnabled(lib.member, true);
    await lib.refreshPublic();
    expect(lib.hasPrivateLibrary, isTrue);
    expect(lib.films, isEmpty);
    expect(lib.shelfWorks.map((w) => w.title), ['明日之约']);
    expect(lib.homeRows().values.expand((row) => row).where((w) => !w.isMusic).map((w) => w.title), ['明日之约']);
    await lib.toggleSamples();
    expect(lib.films, isNotEmpty);
    expect(lib.saved(old), isTrue);
    await lib.toggleSamples();
    expect(lib.shelfWorks.map((w) => w.title), ['明日之约']);
    await lib.switchMember('儿童');
    expect(lib.hasPrivateLibrary, isFalse);
    expect(lib.films, isNotEmpty);
  });

  test('A late subscription read cannot cross a member change', () async {
    final delayed = Completer<String?>();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) => delayed.future);
    final stale = lib.refreshPublic();
    await lib.switchMember('儿童');
    delayed.complete(data.entries.singleWhere((e) => e.key.startsWith('vod.pub.')).value);
    await stale;
    expect(lib.groups, isEmpty);
    expect(lib.search('大象之梦'), isEmpty);
  });
  test(
    'Public and bundled progress remain separate, can resume next episode and clear without changing private lists',
    () async {
      final movie = store.online.first;
      movie.episodes.first
        ..position = 4000
        ..duration = 10000;
      final series = store.online.firstWhere((v) => v.series);
      series.episodes.first
        ..position = 9000
        ..duration = 9000;
      series
        ..favorite = true
        ..updatedAt = 500;
      await store.saveSources();
      await lib.refreshPublic();
      expect(lib.recent.first.continuing, isTrue);
      expect(lib.progress(lib.recent.last), .4);
      await lib.record(lib.films.first, const Duration(seconds: 4), const Duration(seconds: 25));
      expect(prefs.getStringList('living.bundled.v1.recent'), ['sintel']);
      expect(lib.search('追剧').single.title, series.name);
      final privateRecord = data[store.key];
      await lib.clearHistory();
      expect(lib.recent, isEmpty);
      expect(lib.favorites.single.title, series.name);
      expect(data[store.key], privateRecord);
    },
  );
  test('Every item in the local catalog has packaged art and a valid HTTPS route', () {
    expect(store.online.length, greaterThanOrEqualTo(7));
    for (final title in store.online) {
      expect(File(title.poster!).existsSync(), isTrue);
      expect(File(heroProvider(title.poster!).assetName).existsSync(), isTrue);
      for (final episode in title.episodes) {
        expect(episode.routes, isNotEmpty);
        for (final route in episode.routes) {
          expect(Uri.parse(route.url).scheme, 'https');
        }
      }
    }
    expect(store.online.any((t) => t.episodes.first.routes.length > 1), isTrue);
  });

  testWidgets('Daily and category rows respond to remote navigation after restoring public subscriptions', (
    tester,
  ) async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    if (!manifest.listAssets().contains('assets/living/hero-sintel.webp')) return;
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(LivingApp(library: lib));
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(tester.takeException(), isNull);
    }

    await settle();
    expect(find.text('今日推荐'), findsOneWidget);
    for (final key in [LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowRight, LogicalKeyboardKey.arrowDown]) {
      await tester.sendKeyEvent(key);
      await settle();
    }
    final rows = tester.widgetList<Shelf>(find.byType(Shelf));
    expect(rows.singleWhere((s) => s.selected >= 0).label, '电影');
    expect(find.text('私人影片'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('returning from a subscription search restores the sidebar before entering the first shelf', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(LivingApp(library: lib));
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(tester.takeException(), isNull);
    }

    await settle();
    Future<void> key(LogicalKeyboardKey event) async {
      await tester.sendKeyEvent(event);
      await settle();
    }

    const right = LogicalKeyboardKey.arrowRight;
    const down = LogicalKeyboardKey.arrowDown;
    await key(LogicalKeyboardKey.arrowLeft);
    await key(LogicalKeyboardKey.arrowUp);
    await key(right);
    for (final event in [
      LogicalKeyboardKey.keyX,
      LogicalKeyboardKey.keyT,
      LogicalKeyboardKey.keyE,
      right,
      right,
      right,
      LogicalKeyboardKey.enter,
    ]) {
      await key(event);
    }
    expect(find.byType(CinemaDetail), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle();
    await key(LogicalKeyboardKey.arrowUp);
    await key(LogicalKeyboardKey.escape);
    await key(down);
    final rows = tester.widgetList<Shelf>(find.byType(Shelf));
    expect(rows.singleWhere((s) => s.selected >= 0).label, '今日推荐');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
