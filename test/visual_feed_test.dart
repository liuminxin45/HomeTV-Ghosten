import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema_metadata.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/release_visuals.dart';
import 'package:ghosten_player/pages_tv/living/series_images.dart';
import 'package:ghosten_player/pages_tv/living/visual_feed.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _id = 'catalog.360.2.PbZpb3OoRG8nM3';
Uint8List _encode(Object value) => utf8.encode(jsonEncode(value));
VodTitle _title({String year = '2003'}) => VodTitle(
  '金粉世家',
  [VodEpisode('第 1 集', 'https://example.org/a.mp4'), VodEpisode('第 2 集', 'https://example.org/b.mp4')],
  category: '剧集',
  year: year,
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late VisualFeed feed;
  late Map<String, Uint8List> blobs;
  late List<String> reads;
  late String record, image;
  late VodTitle title;
  void setupFeed({String description = '首播', String? path, String? actors}) {
    final row = _encode({
      'id': _id,
      'year': '2003',
      'title': '金粉世家',
      'fields': {'description': description, 'episodeTotal': '40', if (actors != null) 'actors': actors},
      'images': {if (path != null) 'still.1.1': path},
      'dead': ['still.1.2'],
    });
    record = '${sha256.convert(row)}.json';
    blobs[record] = row;
    blobs['index.json'] = _encode({
      'version': 1,
      'records': {_id: record},
    });
  }

  Future<Uint8List> read(String name, int limit) async {
    reads.add(name);
    final data = blobs[name]!;
    expect(data.length, lessThanOrEqualTo(limit));
    return data;
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('visual-test-');
    feed = VisualFeed(directory: dir);
    title = _title();
    reads = [];
    final img = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    image = '${sha256.convert(img)}.png';
    blobs = {image: img};
    setupFeed(path: image);
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  test('one rename migrates the old verified feed, a second launch keeps the persistent files', () async {
    final source = Directory('${dir.path}/legacy')..createSync();
    final destination = Directory('${dir.path}/persistent');
    final first = VisualFeed(directory: source);
    expect(await first.sync(read, {_id: title}, active: () => true), isTrue);
    expect(first.more, isFalse);
    final root = await moveVisualCache(source, destination);
    expect(source.existsSync(), isFalse);
    expect(root.path, destination.path);
    final restored = VisualFeed(directory: root);
    await restored.restore(first.snapshot);
    expect(restored.snapshot, first.snapshot);
    reads.clear();
    expect(await restored.sync(read, {_id: title}, active: () => true), isFalse);
    expect(reads, ['index.json']);
    source.createSync();
    File('${source.path}/old').writeAsStringSync('old');
    expect((await moveVisualCache(source, destination)).path, destination.path);
    expect(File('${destination.path}/old').existsSync(), isFalse);
    expect(File('${destination.path}/$record').existsSync(), isTrue);
  });

  test('a bounded idle slice continues without repeating complete blobs', () async {
    final images = <String, String>{};
    for (var i = 1; i <= 40; ++i) {
      final body = Uint8List.fromList([1, 2, 3, i]);
      final name = '${sha256.convert(body)}.jpg';
      blobs[name] = body;
      images['still.1.$i'] = name;
    }
    final row = _encode({
      'id': _id,
      'year': '2003',
      'title': '金粉世家',
      'fields': {'episodeTotal': '40'},
      'images': images,
      'dead': [],
    });
    record = '${sha256.convert(row)}.json';
    blobs[record] = row;
    blobs['index.json'] = _encode({
      'version': 1,
      'records': {_id: record},
    });
    expect(await feed.sync(read, {_id: title}, active: () => true), isTrue);
    expect(feed.more, isTrue);
    expect(await feed.sync(read, {_id: title}, active: () => true), isTrue);
    expect(feed.more, isFalse);
    expect(reads.where((s) => s.endsWith('.jpg')), unorderedEquals(images.values));
  });

  test('the 1948 original has a packaged IMDb poster and never supplies the remake', () async {
    final catalog = CinemaMetadata('家庭');
    await catalog.load();
    VodTitle movie(String year) =>
        VodTitle('小城之春', [VodEpisode('正片', 'https://example.org/sample')], category: '电影', year: year);
    final card = catalog.packaged(movie('1948'))!;
    expect(card.id, 'catalog.imdb.1.tt0189219');
    final poster = seriesImages[card.poster]!;
    expect(card.poster, releaseVisuals['小城之春']!['poster']);
    expect((await rootBundle.load(poster)).lengthInBytes, greaterThan(50000));
    expect(catalog.packaged(movie('2002')), isNull);
  });
  test('a reviewed single-file show gets artwork without a fabricated episode count', () async {
    final show = VodTitle('今天是太阳雨', [VodEpisode('正片', 'https://example.org/one')], category: '电影');
    final id = singleFileArtwork(show)!;
    expect(singleFileArtwork(VodTitle('今天是太阳雨', show.episodes, year: '2023')), isNull);
    expect(singleFileArtwork(VodTitle('今天是太阳雨续集', show.episodes)), isNull);
    final row = _encode({
      'id': id,
      'year': '2026',
      'title': show.name,
      'fields': {'episodeTotal': '24'},
      'images': {'hero': image, 'clearLogo': image, 'still.1.1': image},
      'monochrome': true,
      'dead': <String>[],
    });
    final file = '${sha256.convert(row)}.json';
    blobs[file] = row;
    blobs['index.json'] = _encode({
      'version': 1,
      'records': {id: file},
    });
    expect(await feed.sync(read, {id: show}, active: () => true), isTrue);
    final info = {'source.catalog': id};
    feed.apply(show, info);
    expect(info['hero'], 'visual-cache:$image');
    expect(info['monochrome'], '1');
    expect(info['episodeTotal'], isNull);
    expect(info['still.1.1'], isNull);
    expect(show.series, isFalse);
  });
  test('digest delta, offline restoration and an exact season key', () async {
    expect(await feed.sync(read, {_id: title}, active: () => true), isTrue);
    expect(reads, ['index.json', record, image]);
    final info = {'source.catalog': _id, 'still.1.2': 'https://example.org/dead'};
    feed.apply(title, info);
    expect(info['description'], '首播');
    expect(info['still.1.1'], 'visual-cache:$image');
    expect(info.containsKey('still.1.2'), isFalse);
    expect(info.containsKey('still.2.1'), isFalse);
    final next = VisualFeed(directory: dir);
    await next.restore(feed.snapshot);
    reads.clear();
    expect(await next.sync(read, {_id: title}, active: () => true), isFalse);
    expect(reads, ['index.json']);
    final changed = VisualFeed(directory: dir);
    await changed.restore(feed.snapshot);
    reads.clear();
    setupFeed(description: '更新', path: image);
    expect(await changed.sync(read, {_id: title}, active: () => true), isTrue);
    expect(reads, ['index.json', record]);
    changed.apply(title, info);
    expect(info['description'], '更新');
  });
  test('untrusted paths, stale generation and corrupted blobs cannot replace artwork', () async {
    expect(() => cachedVisualFile('visual-cache:../private.jpg'), throwsFormatException);
    setupFeed(path: '../private.jpg');
    expect(await feed.sync(read, {_id: title}, active: () => true), isFalse);
    expect(reads, ['index.json', record]);
    setupFeed(path: image);
    var active = true;
    expect(
      await feed.sync(
        (f, n) async {
          if (f == record) active = false;
          return read(f, n);
        },
        {_id: title},
        active: () => active,
      ),
      isFalse,
    );
    expect(feed.length, 0);
    active = true;
    expect(
      await feed.sync(
        (f, n) async {
          if (f == image) active = false;
          return read(f, n);
        },
        {_id: title},
        active: () => active,
      ),
      isFalse,
    );
    expect(feed.length, 0);
    blobs[image] = Uint8List.fromList([1, 2, 3]);
    expect(await feed.sync(read, {_id: title}, active: () => true), isTrue);
    final info = {'source.catalog': _id, 'still.1.1': 'https://example.org/good'};
    feed.apply(title, info);
    expect(info['still.1.1'], 'https://example.org/good');
    final remake = {'source.catalog': _id};
    feed.apply(_title(year: '2017'), remake);
    expect(remake.length, 1);
    final other = {'source.catalog': 'catalog.360.2.Other'};
    feed.apply(title, other);
    expect(other.length, 1);
  });
  test('An older partial feed keeps complete credited names and long synopsis for the same record', () async {
    final actors = [for (var i = 0; i < 51; i++) '演员$i'];
    final summary = '完整剧情介绍。' * 135;
    setupFeed(actors: actors.take(12).join(' / '), description: summary.substring(0, 280));
    expect(await feed.sync(read, {_id: title}, active: () => true), isTrue);
    final info = {
      'source.catalog': _id,
      'source.actors': _id,
      'source.description': _id,
      'actors': actors.join('、'),
      'description': summary,
    };
    feed.apply(title, info);
    expect(info['description'], summary);
    expect(info['actors'], actors.join('、'));
    expect(info['episodeTotal'], '40');
  });
  test('member projection preserves user selection, hide and child isolation', () async {
    const vault = MethodChannel('living/vault');
    final data = <String, String>{};
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return data[call.arguments];
      if (call.method == 'write') {
        final args = call.arguments as Map<Object?, Object?>;
        data[args['key']! as String] = args['value']! as String;
      }
      return null;
    });
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, null));
    SharedPreferences.setMockInitialValues({});
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    addTearDown(lib.dispose);
    final store = VodLibrary(lib.member);
    store.sources.add(
      VodSource.parse(
        '{"name":"样例","titles":[{"id":"story","name":"金粉世家","category":"剧集","year":"2003","url":"https://example.org/story.mp4"}]}',
        address: 'https://example.org/list.json',
        id: 'story',
      ),
    );
    store.sources.add(
      VodSource.parse(
        '{"name":"公开剧集","titles":[{"id":"palace","name":"甄嬛传","category":"剧集","year":"2011","url":"https://example.org/a.mp4"},{"id":"thrones","name":"权力的游戏","category":"剧集","year":"2011","url":"https://example.org/b.mp4"}]}',
        address: 'https://example.org/public.json',
        id: 'public',
      ),
    );
    await store.saveSources();
    await lib.refreshPublic();
    expect(lib.search('甄嬛传').single.castNames, hasLength(51));
    final thrones = lib.search('权力的游戏').single;
    expect(thrones.castNames, hasLength(42));
    expect(thrones.characterFor('Peter Dinklage'), 'Tyrion Lannister');
    Work work() => lib.search('金粉世家').single;
    expect(work().info['source.catalog'], _id);
    setupFeed();
    await lib.syncVisuals(read, active: () => true);
    expect(work().description, '首播');
    expect(data.keys.any((s) => s.startsWith('visuals.v1.')), isTrue);
    await lib.chooseMetadata(work(), _id);
    expect(work().description, isNot('首播'));
    await lib.chooseMetadata(work(), '');
    expect(work().description, isEmpty);
    await lib.chooseMetadata(work(), null);
    expect(work().description, '首播');
    await lib.switchMember('儿童');
    reads.clear();
    await lib.syncVisuals(read, active: () => true);
    expect(reads, isEmpty);
    expect(lib.search('金粉世家'), isEmpty);
  });
}
