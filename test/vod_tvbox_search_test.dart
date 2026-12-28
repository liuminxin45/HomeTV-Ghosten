import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/vod_discovery.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

const String sample = '''
{
  "sites":[
    {"name":"甲站","type":1,"api":"https://one.example.org/provide/vod","searchable":1},
    {"name":"乙站","type":"4","api":"https://two.example.org/search","searchable":true},
    {"name":"关闭","type":1,"api":"https://off.example.org/provide/vod","searchable":"false"},
    {"name":"爬虫","type":3,"api":"csp_Proxy"},
    {"type":1,"api":"https://one.example.org/provide/vod"},
    {"type":1,"api":"https://127.0.0.1/test"}
  ],
  "lives":[{"url":"https://example.org/live.m3u"}]
}''';

VodSource reload(VodSource site) => VodSource.fromJson(jsonDecode(jsonEncode(site)) as Map<String, dynamic>);

void main() {
  test('search subscriptions discover without reading homepages, skip disabled and untrusted sites', () async {
    Future<String> noReads(Uri u) => throw StateError('unexpected request');
    final report = await VodBox.searchSubscription(sample, read: noReads);
    expect(report.sources.map((site) => site.name), ['甲站', '乙站']);
    expect(report.lives, isEmpty);
    expect(report.plugins, 1);
    for (final source in report.sources.map(reload)) {
      expect(source.searchOnly && source.searchable && source.cms, isTrue);
      expect(source.hasNext, isFalse);
      expect(source.titles, isEmpty);
      final refreshed = await source.refresh(read: noReads);
      expect(refreshed.searchOnly, isTrue);
      expect(refreshed.titles, isEmpty);
      expect(refreshed.hasNext, isFalse);
    }
    expect((await VodBox.searchSubscription(sample, existing: report.sources, read: noReads)).sources, isEmpty);
  });

  test('nested TVBox addresses resolve and keyword results support single-id detail recovery', () async {
    final calls = <Uri>[];
    Future<String> read(Uri uri) async {
      calls.add(uri);
      if (uri.path == '/root') return '{"urls":[{"url":"./tv.json"}]}';
      if (uri.path == '/tv.json') return sample;
      if (uri.queryParameters['wd'] == '试片') {
        return '{"list":[{"vod_id":21,"vod_name":"试片"},{"vod_id":22,"vod_name":"试片二"}]}';
      }
      final key = uri.queryParameters['ids'];
      if (key == '21,22') throw const HttpException('single id only');
      return jsonEncode({
        'list': [
          {
            'vod_id': key,
            'vod_name': key == '21' ? '试片' : '试片二',
            'vod_year': '1948-9',
            'vod_play_from': r'abcyun$$$abcm3u8',
            'vod_play_url':
                r'1$https://media.example.org/play/a$$$第01集$https://media.example.org/play/a/index.m3u8#第02集$https://media.example.org/2.m3u8',
          },
        ],
      });
    }

    final report = await VodBox.searchSubscription('https://example.org/root', read: read);
    expect(calls.length, 2);
    expect(report.sources.length, 2);
    final source = reload(report.sources.last);
    final results = await VodBoxSearch(read: read).search([source], '试片').last;
    expect(results.failed, 0);
    expect(results.titles.length, 2);
    expect(results.titles.first.year, '1948');
    expect(results.titles.first.episodes.length, 2);
    expect(results.titles.first.episodes.first.routes.single.url, endsWith('/index.m3u8'));
    expect(calls[2].host, 'two.example.org');
    expect(calls[2].queryParameters, {'wd': '试片', 'ac': 'detail', 'pg': '1'});
    expect(source.titles, isEmpty);
    VodBox.retain([source], results.titles.first).toggleFavorite();
    final refreshed = await reload(source).refresh(read: read);
    expect(calls.last.queryParameters['ids'], '21');
    expect(refreshed.titles.single.favorite, isTrue);
    expect(refreshed.titles.single.name, '试片');
  });

  if (const bool.fromEnvironment('VERIFY_TVBOX_SEARCH')) {
    test(
      'live TVBox subscription resolves a film and series outside the local catalog',
      () async {
        const url = String.fromEnvironment('TVBOX_SUBSCRIPTION');
        const hosts = String.fromEnvironment('TVBOX_SEARCH_HOSTS');
        final allowed = hosts.split(',').toSet();
        expect(url, startsWith('https://'));
        final report = await VodBox.searchSubscription(url);
        final sites = report.sources.where((s) => allowed.contains(s.origin)).map(reload).toList();
        expect(sites.map((s) => s.origin).toSet(), allowed);
        stdout.writeln(
          'TVBox sites discovered: ${report.sources.length}, selected: ${sites.map((s) => s.name).join(", ")}',
        );
        expect(sites.expand((s) => s.titles), isEmpty);
        for (final query in ['武林外传', '小城之春', '甄嬛传']) {
          final job = VodDiscovery(sites, query, []);
          await job.next(() {});
          stdout.writeln('$query  ${job.status}');
          for (final title in job.items.where((t) => t.name == query)) {
            stdout.writeln(
              '${title.name} ${title.year}  ${title.episodes.length} episode(s); line count ${title.episodes.first.routes.length}',
            );
            expect(title.episodes.first.routes.first.url, contains('.m3u8'));
          }
          expect(job.total, sites.length);
          expect(job.failed, lessThan(sites.length));
          if (query == '武林外传') {
            final show = job.items.singleWhere((t) => t.name == query && t.year == '2006');
            expect(show.episodes.length, greaterThanOrEqualTo(80));
            expect(job.items.any((t) => t.name == query && t.year == '2011' && !t.series), isTrue);
          } else if (query == '甄嬛传') {
            final show = job.items.singleWhere((t) => t.year == '2011' && VodBox.matchesName(t, query) && t.series);
            final lines = show.episodes.take(2).map((e) => e.routes.length).toList();
            stdout.writeln('甄嬛传 2011: ${show.episodes.length} episodes, sites ${show.origins.length}, E01/E02 $lines');
            expect(show.episodes, hasLength(76));
            expect(lines, everyElement(greaterThan(1)));
          } else {
            expect(job.items.where((t) => t.name == query && t.year == '1948'), hasLength(1));
          }
          expect(sites.expand((s) => s.titles), isEmpty);
          job.close();
        }
      },
      timeout: const Timeout(Duration(seconds: 90)),
    );
  }
}
