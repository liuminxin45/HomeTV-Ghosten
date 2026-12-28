import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

const root = 'https://example.org/box.json';
const remote = 'https://media.example.org/api.php/provide/vod?tag=one&tag=two';
const direct = '{"titles":[{"id":"a","name":"云","url":"https://movie.example.org/a.mp4"}]}';
const blank = '{"list":[]}';

String cmsPage(String movie, {int count = 1, String year = '2026', int pages = 1, String host = 'a', int id = 3}) =>
    jsonEncode({
      'list': [
        {
          'vod_id': id,
          'vod_name': movie,
          'vod_year': year,
          'vod_play_from': '高清',
          'vod_play_url': [for (var i = 1; i <= count; i++) '第$i集\$https://$host.example.org/$i.mp4'].join('#'),
        },
      ],
      'pagecount': pages,
    });

VodSource site(String id) => VodSource.parse(cmsPage('电影'), address: 'https://$id.example.org/provide/vod', id: id);
VodSource reload(VodSource x) => VodSource.fromJson(jsonDecode(jsonEncode(x)) as Map<String, dynamic>);

void main() {
  test('bundled urls collection checks live catalogues, skips existing feeds and isolates bad responses', () async {
    final visited = <String>[];
    Future<String> read(Uri uri) async {
      visited.add(uri.host);
      return switch (uri.host) {
        'images-api.nasa.gov' => '{"collection":{"items":[{"data":[{"nasa_id":"298_MU69","media_type":"video"}]}]}}',
        'video.blender.org' => '{"data":[{"uuid":"bf1f3fb5-b119-4f9f-9930-8e20e892b898"}]}',
        'storage.googleapis.com' => throw const HttpException('Unreachable'),
        _ => throw StateError('unexpected host'),
      };
    }

    final report = await VodBox.openCinema(read: read);
    expect(visited.length, 3);
    expect(report.failed, 1);
    expect(report.sources.length, 2);
    expect(report.sources.first.titles.first.name, '飞越太阳系的过去');
    final retry = await VodBox.openCinema(existing: report.sources, read: read);
    expect(retry.skipped, 2);
    expect(retry.failed, 1);
    expect(visited.length, 4);
    expect(visited.last, 'storage.googleapis.com');
  });

  if (const bool.fromEnvironment('VOD_BOX_ONLINE')) {
    test('network smoke check for the built-in TVBox collection', () async {
      final result = await VodBox.openCinema();
      for (final site in result.sources) {
        stdout.writeln('${site.name} ${site.titles.length} titles');
      }
      stdout.writeln(result.summary);
      expect(result.sources, isNotEmpty);
    }, timeout: const Timeout(Duration(minutes: 1)));
  }
  test('comments, relative paths and trailing commas preserve URLs and escaped names', () async {
    final report = await VodBox.importAddress(
      root,
      read: (u) async {
        if (u.path == '/films.json') return direct;
        return r'''
      # local collection
      { "urls":[ /* comment */
        {"name":"\"https://example.org\" #1", "url":"films.json", }, // comment
      ], }
      ''';
      },
    );
    expect(report.sources.single.name, '"https://example.org" #1');
    expect(report.sources.single.titles.single.name, '云');
    await expectLater(VodBox.importAddress(root, read: (u) async => '{/* unclosed'), throwsFormatException);
  });

  test('CMS with web-only results is not counted as a working source', () async {
    await expectLater(
      VodBox.importAddress(remote, read: (u) async => cmsPage('无法播放').replaceAll('https:', 'file:')),
      throwsFormatException,
    );
  });

  test('fresh search updates a cached local hit and respects the bookmark on selection', () async {
    final a = VodSource.parse(cmsPage('星云 第二季', count: 2), address: remote, id: 'cms');
    final old =
        a.titles.first
          ..favorite = true
          ..seenEpisodes = 2;
    old.episodes.first.position = 555;
    final engine = VodBoxSearch(read: (uri) async => cmsPage('星云 第2季', host: 'new', count: 3));
    final snapshot = await engine.search([a], '星云').single;
    final merged = VodBox.merge([old, ...snapshot.titles]).single;
    expect(merged.hasUpdate, isTrue);
    expect(merged.episodes.first.url, contains('new.example.org'));
    expect(old.episodes.length, 2);
    VodBox.retain([a], merged);
    expect(a.titles.single.episodes.first.position, 555);
    expect(a.titles.single.episodes.length, 3);
  });

  test('first level site errors preserve all working sources and disable repeated probes briefly', () async {
    var tries = 0;
    final search = VodBoxSearch(
      read: (uri) async {
        tries++;
        throw const HttpException('no response');
      },
    );
    for (final term in ['a', 'b', 'c']) {
      expect((await search.search([site('a')], term).single).failed, 1);
    }
    expect(tries, 2);
  });

  test('single, nested and cyclic collections are bounded and never run plugins', () async {
    final calls = <Uri>[];
    final report = await VodBox.importAddress(
      root,
      read: (url) async {
        calls.add(url);
        return switch (url.path) {
          '/box.json' => jsonEncode({
            'storeHouse': [
              {'sourceUrl': './ware.json'},
            ],
          }),
          '/ware.json' => jsonEncode({
            'urls': {'分站': '/profile.json', '循环': root, '片单': '/films.json'},
          }),
          '/profile.json' => jsonEncode({
            'spider': 'https://example.org/never.jar',
            'sites': [
              {'type': 1, 'api': remote, 'name': '公开站', 'searchable': 0},
              {'type': 1, 'api': remote},
              {'type': 1, 'api': 'https://localhost/internal'},
              {'type': 1, 'api': 'https://192.168.0.2/cgi'},
              {'type': 1, 'api': 'https://example.org/?token=no'},
              {'type': 1, 'api': '/dead'},
              {'type': 3, 'api': 'csp_Player'},
              {'type': 3, 'api': 'https://example.org/runner.js'},
              {'type': 1, 'api': 'https://example.org/bad', 'playUrl': 'parse:xyz'},
              {'type': 0, 'api': 'https://example.org/a.xml'},
            ],
            'lives': [
              {'name': '频道', 'url': '/channels.m3u', 'epg': './guide.xml'},
              {'url': '/channels.m3u'},
              {'url': 'http://example.org/insecure'},
            ],
          }),
          '/films.json' => direct,
          '/dead' => throw const HttpException('timeout'),
          '/api.php/provide/vod' => blank,
          _ => throw StateError('unexpected request $url'),
        };
      },
    );
    expect(calls.length, 6);
    expect(report.sources.map((s) => s.name), ['片单', '公开站']);
    expect(report.lives.single.url, 'https://example.org/channels.m3u');
    expect(report.lives.single.epg, 'https://example.org/guide.xml');
    expect(report.plugins, 3);
    expect(report.failed, 1);
    expect(report.skipped, 11);
    final cms = reload(report.sources.last);
    expect(cms.searchable, isFalse);
    expect(cms.cms, isTrue);
    expect(cms.titles, isEmpty);
    final result = await VodBoxSearch().search(report.sources, '测试').single;
    expect(result.total, 0);
    expect((await VodBox.importAddress(remote, existing: report.sources)).skipped, 1);
  });

  test('direct CMS can have zero titles locally, search gets details on demand and pages', () async {
    final seen = <Uri>[];
    Future<String> read(Uri uri) async {
      seen.add(uri);
      if (uri.queryParameters['ids'] == '3') return cmsPage('星 云');
      if (uri.queryParameters['wd'] == '星 云') {
        if (uri.queryParameters['pg'] == '2') return cmsPage('星 云 第二季', id: 5, pages: 2);
        return '{"list":[{"vod_name":"星 云","vod_id":3}],"pagecount":"2"}';
      }
      return blank;
    }

    final report = await VodBox.importAddress(remote, read: read);
    final source = reload(report.sources.single);
    final engine = VodBoxSearch(read: read);
    final result = await engine.search([source], '星 云').single;
    expect(result.titles.single.name, '星 云');
    expect(result.hasNext, isTrue);
    expect(source.titles, isEmpty);
    final page2 = await engine.search([source], '星 云', page: 2).single;
    expect(page2.hasNext, isFalse);
    expect(page2.titles.single.name, '星 云 第二季');
    expect(seen.length, 4);
    for (final uri in seen) {
      expect(uri.queryParametersAll['tag'], ['one', 'two']);
      expect(uri.queryParameters['ac'], 'detail');
    }
    expect(seen[2].queryParameters.containsKey('wd'), isFalse);
    VodBox.retain([source], result.titles.single);
    final refreshed = await reload(source).refresh(read: read);
    expect(refreshed.titles.single.name, '星 云');
  });

  test('favorites outside page one refresh their episode count and keep progress', () async {
    final source = VodSource.parse(cmsPage('剧', count: 3), address: remote, id: 'cms');
    final title =
        source.titles.first
          ..favorite = true
          ..last = 1
          ..updatedAt = 103;
    title.episodes[1]
      ..position = 12111
      ..duration = 45000
      ..pinned = true;
    final fresh = await source.refresh(
      read: (uri) async => uri.queryParameters['ids'] == '3' ? cmsPage('剧', count: 5) : blank,
    );
    final saved = fresh.titles.single;
    expect(saved.seenEpisodes, 3);
    expect(saved.hasUpdate, isTrue);
    expect(saved.episodes[saved.last].position, 12111);
    expect(saved.episodes[saved.last].pinned, isTrue);
    expect(saved.updatedAt, 103);
    final next = await fresh.refresh(read: (uri) async => cmsPage('剧', count: 6));
    expect(next.titles.single.seenEpisodes, 3);
    final outage = await next.refresh(
      read: (uri) async => uri.queryParameters.containsKey('ids') ? throw const HttpException('bad') : blank,
    );
    expect(outage.titles.single.episodes.length, 6);
  });

  test('same film merges routes without leaking local items, seasons or years', () {
    VodTitle item(String id, String title, String year) =>
        VodSource.parse(cmsPage(title, host: id, year: year, count: 3), address: remote, id: id).titles.first;
    final a =
        item('a', '流星 第二季', '2026')
          ..favorite = true
          ..seenEpisodes = 2;
    final b = item('b', '流星第二季 [1080p]', '2026');
    final c = item('c', '流星第三季', '2026');
    final d = item('d', '流星第二季', '2001');
    final e = item('e', '流星 S02', '2026');
    expect(VodBox.merge([a, b, e]).single.episodes.first.routes.length, 3);
    final list = VodBox.merge([a, b, c, d, parseVod('流星 第二季 https://example.org/private.mp4')]);
    expect(list.length, 4);
    expect(list.first.episodes.first.routes.length, 2);
    expect(list.first.hasUpdate, isTrue);
    expect(a.episodes.first.routes.length, 1);
    expect(b.episodes.first.routes.length, 1);
    expect(list.last.subscribed, isFalse);
  });

  test('one source fails, other results stream and merge, and disabled search is respected', () async {
    final slow = Completer<String>();
    final sources = [site('a'), site('b'), site('c')];
    final snapshots = <VodBoxResults>[];
    final engine = VodBoxSearch(
      read: (uri) async {
        if (uri.host.startsWith('b.')) return slow.future;
        if (uri.host.startsWith('c.')) throw const HttpException('bad');
        return cmsPage('星空');
      },
    );
    await engine.search(sources, '星空').forEach((event) {
      snapshots.add(event);
      if (!slow.isCompleted) slow.complete(cmsPage('星空', host: 'b'));
    });
    expect(snapshots.length, greaterThan(1));
    expect(snapshots.first.completed, 1);
    expect(snapshots.last.completed, 3);
    expect(snapshots.last.failed, 1);
    expect(snapshots.last.titles.single.episodes.single.routes.length, 2);
  });

  test('cancel closes a stream immediately and new generation ignores late results', () async {
    final stale = Completer<String>();
    final engine = VodBoxSearch(read: (u) async => u.queryParameters['wd'] == 'a' ? stale.future : cmsPage('b'));
    final sources = [site('a')];
    final first = engine.search(sources, 'a').toList();
    await Future<void>.delayed(Duration.zero);
    final second = engine.search(sources, 'b').single;
    expect(await first, isEmpty);
    expect((await second).titles.single.name, 'b');
    stale.complete(cmsPage('a'));
    final cancelled = engine.search(sources, 'b');
    engine.cancel();
    expect(await cancelled.toList(), isEmpty);
  });

  test('search limits parallel jobs and closes at the deadline with partial failure count', () async {
    final pending = Completer<String>();
    var reads = 0;
    final engine = VodBoxSearch(
      roundBudget: const Duration(milliseconds: 50),
      read: (uri) async {
        reads++;
        return pending.future;
      },
    );
    final result = await engine.search([site('a'), site('b'), site('c'), site('d')], 'a').single;
    expect(reads, 3);
    expect(result.completed, 4);
    expect(result.failed, 4);
    pending.complete(blank);
  });
}
