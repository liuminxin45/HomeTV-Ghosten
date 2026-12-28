import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema_catalog.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/media_search.dart';
import 'package:ghosten_player/pages_tv/living/search_provider.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Station implements SearchProvider<VodTitle> {
  final replies = StreamController<SearchBatch<VodTitle>>();
  @override
  Stream<SearchBatch<VodTitle>> search(String query, {required int page}) => replies.stream;
  @override
  void cancel() => unawaited(replies.close());
}

VodTitle _series(String origin, {String year = '2011', List<int> episodes = const [1, 3]}) => VodTitle(
  '甄嬛传',
  [
    for (final i in episodes)
      VodEpisode('第$i集', 'https://$origin.example.org/$i.m3u8', sourceId: origin, sourceName: origin),
  ],
  year: year,
  category: '剧集',
  id: '$origin:$year',
  origins: {origin: '$origin:$year'},
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const vault = MethodChannel('living/vault');
  final data = <String, String>{};
  late LivingLibrary library;
  late VodLibrary store;
  late MediaSearch engine;
  late SearchSession<Work> job;
  late _Station fast, slow;
  late Future<void> page;
  late Work item;
  Completer<void>? holdRead;
  var active = true;

  setUp(() async {
    data.clear();
    holdRead = null;
    active = true;
    SharedPreferences.setMockInitialValues({});
    library = LivingLibrary(await SharedPreferences.getInstance());
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'contains') return data.containsKey(call.arguments);
      if (call.method == 'read') {
        final snapshot = data[call.arguments];
        if ((call.arguments as String).startsWith('vod.pub.')) await holdRead?.future;
        return snapshot;
      }
      if (call.method == 'write') {
        final args = call.arguments as Map<Object?, Object?>;
        data[args['key']! as String] = args['value']! as String;
      }
      if (call.method == 'delete') data.remove(call.arguments);
      return null;
    });
    store = VodLibrary(library.member);
    for (final name in ['b', 'a', 'c']) {
      store.sources.add(
        VodSource.fromJson({
          'id': name,
          'name': name,
          'address': 'https://$name.example.org/',
          'titles': [],
          'pages': 1,
          'pageCount': 1,
          'cms': false,
        }),
      );
    }
    await store.saveSources();
    await library.refreshPublic();
    fast = _Station();
    slow = _Station();
    engine = MediaSearch(providers: [() => fast, () => slow]);
    job = engine.search(library, '甄嬛传');
    final first = Completer<Work>();
    page = job.next(() {
      if (!first.isCompleted && job.items.isNotEmpty) first.complete(job.items.first);
    });
    fast.replies.add(SearchBatch([_series('a')]));
    item = await first.future;
  });

  tearDown(() async {
    job.close();
    await page;
    if (holdRead != null && !holdRead!.isCompleted) holdRead!.complete();
    await library.pendingSearch(item);
    library.dispose();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, null);
  });

  Future<Work?> open() => engine.select(library, item, () => active, session: job);

  test('first detail never waits for vault or sites, late E02 preserves playing E03 and progress', () async {
    holdRead = Completer();
    expect(await open().timeout(const Duration(seconds: 1)), same(item));
    expect(library.resolve(item), same(item));
    expect(job.busy, isTrue);
    expect(library.pendingSearch(item), isNotNull);
    holdRead!.complete();
    await library.pendingSearch(item);
    expect(library.isSearchUpdate(job), isTrue);
    final before = library.resolve(item)!.online!;
    expect(before.episodes, hasLength(2));
    await library.recordCinema(before, 1, 0, const Duration(seconds: 40), const Duration(minutes: 45));
    final merged = Completer<VodTitle>();
    library.addListener(() {
      final next = library.resolve(item)?.online;
      if (!merged.isCompleted && next?.episodes.length == 3) merged.complete(next);
    });
    slow.replies.add(
      SearchBatch([
        _series('b', episodes: [1, 2, 3]),
        _series('c', year: '2024'),
      ]),
    );
    final title = await merged.future.timeout(const Duration(seconds: 4));
    expect(job.busy, isTrue, reason: 'a silent provider cannot delay route updates');
    expect(title.episodes.last.routes, hasLength(2));
    expect(title.episodes.last.position, 40000);
    final selected = CinemaProjection.remap(before, title, 1, 0)!;
    expect(selected.episode, 2);
    expect(title.episodes[2].routes[selected.route!].sourceId, 'a');
    await library.recordCinema(before, 1, 0, const Duration(seconds: 61), const Duration(minutes: 45));
    await store.loadSources();
    expect(store.online.map((t) => t.id), unorderedEquals(['a:2011', 'b:2011']));
    expect(store.online.firstWhere((t) => t.id == 'a:2011').episodes.last.position, 61000);
    expect(library.isSearchUpdate(job), isTrue);
    await library.refreshPublic();
    expect(library.isSearchUpdate(job), isFalse);
  });

  test('an already indexed result can accept a late station without a second initial write', () async {
    await open();
    await library.pendingSearch(item);
    job.close();
    await page;
    final cached = library.resolve(item)!;
    final source = _Station();
    engine = MediaSearch(providers: [() => source]);
    job = engine.search(library, '甄嬛传');
    page = job.next(() {});
    item = job.items.firstWhere((w) => w.id == cached.id);
    final revision = library.catalogRevision;
    await open();
    expect(library.pendingSearch(item), isNull);
    expect(library.catalogRevision, revision);
    final accepted = Completer<void>();
    library.addListener(() {
      if (library.resolve(item)?.online?.episodes.first.routes.length == 2 && !accepted.isCompleted) {
        accepted.complete();
      }
    });
    source.replies.add(SearchBatch([_series('b')]));
    await source.replies.close();
    await page;
    await accepted.future.timeout(const Duration(seconds: 5));
    expect(library.isSearchUpdate(job), isTrue);
  });

  test('late snapshots cannot recreate an unsubscribed site or spill private routes into the public vault', () async {
    store.sources.removeWhere((s) => s.id == 'a');
    await store.saveSources();
    final private = _series('b');
    private.episodes.first.routes.add(const VodRoute('云端', 'private:removed'));
    final saved = await store.editSources(() => store.retainSearch([_series('a'), private, _series('c')]));
    expect(saved, isTrue);
    await store.loadSources();
    expect(store.online.map((t) => t.id), ['c:2011']);
    expect(data.values.any((s) => s.contains('private:')), isFalse);
  });

  for (final reason in ['closed', 'member', 'cancelled', 'network']) {
    test('a $reason search cannot commit a pending read to any member', () async {
      holdRead = Completer();
      await open();
      final pending = library.pendingSearch(item)!;
      switch (reason) {
        case 'closed':
          job.close();
        case 'member':
          await library.switchMember('儿童');
        case 'cancelled':
          active = false;
        case 'network':
          await library.toggleNetwork();
      }
      holdRead!.complete();
      await pending;
      expect(library.resolve(item), isNull);
      await store.loadSources();
      expect(store.online, isEmpty);
    });
  }

  test('an overlapping vault edit cannot replace a newer favourite or pin', () async {
    holdRead = Completer();
    await open();
    await Future<void>.delayed(Duration.zero);
    final newer =
        _series('a')
          ..favorite = true
          ..updatedAt = 100;
    newer.episodes.first
      ..pinned = true
      ..position = 36000
      ..duration = 900000;
    store.sources.firstWhere((s) => s.id == 'a').titles.add(newer);
    await store.saveSources();
    holdRead!.complete();
    await library.pendingSearch(item);
    await store.loadSources();
    final saved = store.online.single;
    expect(saved.favorite, isTrue);
    expect(saved.episodes.first.position, 36000);
    expect(saved.episodes.first.pinned, isTrue);
  });
}
