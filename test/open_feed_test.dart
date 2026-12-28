import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/open_feed.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

void main() {
  const nasaId = 'GSFC_20170905_Solar_m12639_System';
  const filmId = '264ff760-803e-430e-8d81-15648e904183';
  const cdn = 'https://storage.googleapis.com/cpe-sample-media/content/big_buck_bunny';
  final nasa = openFeeds['星空影院 · NASA']!;
  final blender = openFeeds['Blender 开放电影']!;
  final cast = openFeeds['Google Cast 试映']!;
  final space = jsonEncode({
    'collection': {
      'items': [
        {
          'data': [
            {'nasa_id': nasaId, 'media_type': 'video', 'date_created': '2017-09-17T00:00:00Z'},
          ],
        },
        {
          'data': [
            {'nasa_id': nasaId, 'media_type': 'video', 'date_created': '2017'},
          ],
        },
        {
          'data': [
            {'nasa_id': '298_MU69', 'media_type': 'image'},
          ],
        },
        {
          'data': [
            {'nasa_id': '../../untrusted', 'media_type': 'video'},
          ],
        },
      ],
    },
  });
  final movie = jsonEncode({
    'data': [
      {'uuid': filmId, 'previewPath': '/lazy-static/thumbnails/$filmId.jpg'},
      {'uuid': '7b2eff2a-35f2-4403-9d88-d0dd6e4b5ba1', 'isLive': true},
      {'uuid': 'unverified', 'previewPath': '//example.org/poster.jpg'},
    ],
  });
  final sample = jsonEncode({
    'bbb': {
      'prog': '$cdn/prog/movie.mp4',
      'poster': '$cdn/images/poster.png',
      'stream': {'hls': '$cdn/stream.m3u8', 'hls_ts': '$cdn/stream_ts.m3u8'},
    },
    'chromecast_ad': {'prog': '$cdn/prog/ad.mp4'},
    'ed': {'prog': 'https://example.org/redirect.mp4'},
    'tos': {'prog': '$cdn/../../unrelated.mp4'},
    'sintel': {'prog': '$cdn/video.mp4?auth=token'},
  });

  test('only the three exact public subscription URLs activate the adapters', () {
    expect(openFeeds.length, 3);
    for (final address in openFeeds.values) {
      expect(parseVodSourceAddress(address), address);
      expect(normalizeOpenFeed('untouched', '$address&bad=1'), 'untouched');
      expect(() => normalizeOpenFeed('[]', address), throwsFormatException);
      expect(() => normalizeOpenFeed('{}', address), throwsFormatException);
      expect(() => normalizeOpenFeed('not JSON', address), throwsFormatException);
    }
    expect(normalizeOpenFeed(space, 'https://example.org/other'), space);
  });
  test('NASA selections retain the ID, year, poster and two quality options', () {
    final item = VodSource.parse(space, address: nasa, id: 'source').titles.single;
    expect(item.name, '太阳系的边界在哪里');
    expect(item.year, '2017');
    expect(item.id, 'source:$nasaId');
    expect(item.poster, endsWith('~large.jpg'));
    expect(item.episodes.single.routes.map((r) => r.url), [
      'https://images-assets.nasa.gov/video/$nasaId/$nasaId~medium.mp4',
      'https://images-assets.nasa.gov/video/$nasaId/$nasaId~small.mp4',
    ]);
  });
  test('Blender uses known renditions and ignores untrusted poster URLs', () {
    final item = VodSource.parse(movie, address: blender, id: 'source').titles.single;
    expect(item.name, contains('327'));
    expect(item.episodes.single.routes.first.url, endsWith('$filmId-720.mp4'));
    expect(item.episodes.single.routes.last.url, endsWith('$filmId-480.mp4'));
    expect(item.poster, 'https://video.blender.org/lazy-static/thumbnails/$filmId.jpg');
    final invalid = movie.replaceAll('/lazy-static/thumbnails/', '//example.org/');
    expect(VodSource.parse(invalid, address: blender, id: 'src').titles.single.poster, isNull);
  });
  test('Google Cast excludes ads and unknown hosts and prefers the verified HLS TS stream', () {
    final item = VodSource.parse(sample, address: cast, id: 'source').titles.single;
    expect(item.name, '大雄兔');
    expect(item.episodes.single.routes.last.url, '$cdn/stream_ts.m3u8');
    expect(item.episodes.single.routes.length, 2);
  });
  test('one-click collection combines imported feeds, skips existing addresses and isolates failures', () async {
    final feeds = {nasa: space, blender: movie, cast: sample};
    Future<String> read(Uri uri) async => feeds[uri.toString()]!;
    final report = await VodBox.openCinema(read: read);
    expect(report.sources.map((s) => s.address), openFeeds.values);
    expect(report.sources.map((s) => s.name), openFeeds.keys);
    expect(report.failed, 0);
    feeds[blender] = '{"data":[]}';
    final retry = await VodBox.openCinema(existing: [report.sources.first], read: read);
    expect(retry.skipped, 1);
    expect(retry.failed, 1);
    expect(retry.sources.single.address, cast);
  });
  test('exported collection is importable as a TVBox address and cannot duplicate subscriptions', () async {
    const address = 'https://example.org/ghosten-open-feeds.json';
    final feeds = {
      address: await File('docs/living/v131/ghosten-open-feeds.json').readAsString(),
      nasa: space,
      blender: movie,
      cast: sample,
    };
    Future<String> read(Uri uri) async => feeds[uri.toString()]!;
    final imported = await VodBox.importAddress(address, read: read);
    expect(imported.failed, 0);
    expect(imported.sources.map((source) => source.address), openFeeds.values);
    expect(imported.sources.map((source) => source.name), openFeeds.keys);
    final retry = await VodBox.importAddress(address, existing: imported.sources, read: read);
    expect(retry.sources, isEmpty);
    expect(retry.skipped, 3);
  });
  if (const bool.fromEnvironment('VERIFY_PUBLIC_FEEDS')) {
    test('live public URL collection resolves all three catalogues', () async {
      final report = await VodBox.openCinema();
      expect(report.failed, 0);
      expect(report.sources.map((s) => s.address), openFeeds.values);
      for (final source in report.sources) {
        expect(source.titles, isNotEmpty);
        expect(source.titles.every((title) => title.episodes.single.routes.length >= 2), isTrue);
      }
    }, timeout: const Timeout(Duration(seconds: 55)));
  }
  test('each public subscription uses the same import and refresh path as other feeds', () async {
    for (final pair in {nasa: space, blender: movie, cast: sample}.entries) {
      final visited = <String>[];
      Future<String> read(Uri uri) async {
        visited.add(uri.toString());
        return pair.value;
      }

      final report = await VodBox.importAddress(pair.key, read: read);
      final source = report.sources.single;
      expect(source.cms, isFalse);
      expect(source.address, pair.key);
      source.titles.single.favorite = true;
      final next = await source.refresh(read: read);
      expect(next.titles.single.favorite, isTrue);
      expect(visited, [pair.key, pair.key]);
    }
  });
}
