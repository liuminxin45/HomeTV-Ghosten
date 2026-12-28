import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cloud_dav.dart';
import 'package:ghosten_player/pages_tv/living/cloud_library.dart';
import 'package:ghosten_player/pages_tv/living/cloud_search.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/media_search.dart';
import 'package:ghosten_player/pages_tv/living/search_provider.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/vod_quality.dart';
import 'package:ghosten_player/pages_tv/living/vod_retry.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Timing implements VodProbe {
  @override
  Future<VodSample?> sample(Uri uri) async =>
      uri.host.startsWith('a.') ? const VodSample(90, 200) : const VodSample(130, 310);
  @override
  void cancel() {}
}

class _Provider implements SearchProvider<VodTitle> {
  _Provider(this.read);
  final Stream<SearchBatch<VodTitle>> Function(String, int) read;
  int requests = 0;
  bool cancelled = false;
  @override
  Stream<SearchBatch<VodTitle>> search(String query, {required int page}) {
    requests++;
    return read(query, page);
  }

  @override
  void cancel() => cancelled = true;
}

VodTitle _show(String source, {String version = 'v1'}) => VodTitle(
  source == 'a' ? '甄嬛传' : '后宫·甄嬛传',
  [
    for (final i in [1, 2])
      VodEpisode('第$i集', 'https://$source.example.org/$version/$i.m3u8', sourceId: source, sourceName: source),
  ],
  year: '2011',
  id: '$source:1',
  origins: {source: '$source:1'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LivingLibrary library;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    library = LivingLibrary(await SharedPreferences.getInstance());
  });
  tearDown(() => library.dispose());

  test('one card, only A has E01, playback failure on E02 advances from A to B at the same position', () async {
    final a = _show('a');
    final b = _show('b')..episodes.removeAt(0);
    final engine = MediaSearch(
      providers: [
        for (final t in [a, b]) () => _Provider((q, p) => Stream.value(SearchBatch([t]))),
      ],
    );
    final session = engine.search(library, '甄嬛传');
    await session.next(() {});
    final hit = session.items.single.online!;
    expect(hit.episodes.map((e) => e.routes.length), [1, 2]);
    final quality = VodQuality();
    VodRetry plan(int index) =>
        VodRetry(hit.episodes[index], race: VodRace(quality: quality, createProbe: _Timing.new));
    final first = plan(0);
    await first.prepare();
    expect(first.current.sourceId, 'a');
    first.started(const Duration(milliseconds: 350));
    first.confirm();
    final second = plan(1);
    await second.prepare();
    expect(second.current.sourceId, 'a');
    hit.episodes[1]
      ..duration = 2400000
      ..position = 46000;
    expect(second.advance(transient: false), isTrue);
    expect(second.current.sourceId, 'b');
    expect(second.current.url, endsWith('/2.m3u8'));
    expect(hit.startFor(1), const Duration(seconds: 46));
    second.confirm();
    expect(hit.episodes[1].url, second.current.url);
    expect(hit.episodes[0].url, first.current.url);
    session.close();
  });

  test('explicit resolve still waits for a full provider page for the subscription manager', () async {
    final slow = StreamController<SearchBatch<VodTitle>>();
    final first = Completer<Work>();
    final fast = _Provider((query, page) => Stream.value(SearchBatch([_show('a')])));
    final more = _Provider((query, page) => page == 1 ? slow.stream : Stream.value(SearchBatch([_show('c')])));
    final job = MediaSearch(providers: [() => fast, () => more]).search(library, '  甄嬛传  ');
    final done = job.next(() {
      if (!first.isCompleted && job.items.isNotEmpty) first.complete(job.items.first);
    });
    final choice = job.resolve(await first.future, () {});
    slow.add(SearchBatch([_show('b')], more: true));
    await slow.close();
    await done;
    expect((await choice)!.online!.episodes.first.routes, hasLength(2));
    expect(job.more, isTrue);
    await job.next(() {});
    expect(job.items.single.online!.episodes.last.routes, hasLength(3));
    expect(fast.requests, 1);
    expect(more.requests, 2);
    job.close();
    expect(more.cancelled && fast.cancelled, isTrue);
  });

  test('retains other cached stations when only one site refreshes its URLs', () {
    final old = VodBox.merge([_show('a'), _show('b')]).single;
    for (final station in ['a', 'b']) {
      final hit = MediaSearch.merge([Work.result(old), Work.result(_show(station, version: 'v2'))]).single;
      final lines = hit.online!.episodes.first.routes;
      expect(lines, hasLength(2));
      expect(lines.singleWhere((r) => r.sourceId == station).url, contains('/v2/'));
      expect(lines.singleWhere((r) => r.sourceId != station).url, contains('/v1/'));
    }
  });

  test('a synchronous provider failure and a silent provider cannot block another site', () async {
    final silent = StreamController<SearchBatch<VodTitle>>();
    final stuck = _Provider((q, p) => silent.stream);
    final job = SearchSession<VodTitle>(
      '甄嬛传',
      [],
      [
        _Provider((q, p) => throw StateError('offline')),
        stuck,
        _Provider((q, p) => Stream.value(SearchBatch([_show('a')]))),
      ],
      VodBox.merge,
      VodBox.sameWork,
      timeout: const Duration(milliseconds: 80),
    );
    final choice = await job.resolve(_show('a'), () {});
    expect(choice!.id, 'a:1');
    expect(job.failed, 2);
    expect(job.status, '部分来源未响应');
    expect(stuck.cancelled, isTrue);
    job.close();
    await silent.close();
  });

  test('leaving before replies cancels in-flight selection', () async {
    final late = StreamController<SearchBatch<VodTitle>>();
    final source = _Provider((q, p) => late.stream);
    final job = MediaSearch(providers: [() => source]).search(library, '甄嬛传');
    final choice = job.resolve(Work.result(_show('a')), () {});
    job.close();
    late.add(SearchBatch([_show('b')]));
    await late.close();
    expect(await choice, isNull);
    expect(source.cancelled, isTrue);
    expect(job.items, isEmpty);
  });
  test('private search and child profiles never construct a public provider', () async {
    final engine = MediaSearch(providers: [() => throw StateError('leaked query')]);
    expect(engine.search(library, '私有片名', localOnly: true).enabled, isFalse);
    await library.toggleNetwork();
    expect(engine.search(library, '已关闭联网').enabled, isFalse);
    await library.toggleNetwork();
    final cloud = CloudSearchProvider(
      CloudLibrary(CloudAccount('https://vault.example.org/dav/', 'sample', 'example-only'), const [
        CloudEntry('剧集/星球/星球.S01E01.mkv'),
        CloudEntry('剧集/星球/星球.S01E02.mkv'),
      ]),
    );
    final private = engine.search(library, '星球', privateIndex: cloud);
    expect(private.items.single.privatePath, isNotNull);
    expect(private.items.single.id, isNot(contains('星球')));
    expect(private.enabled, isFalse);
    await library.switchMember('儿童');
    expect(engine.search(library, '星球', privateIndex: cloud).items, isEmpty);
    expect(engine.search(library, '甄嬛传').enabled, isFalse);
  });
}
