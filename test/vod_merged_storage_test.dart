import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

const _ids = {'a': 101, 'b': 202, 'c': 303};
const _episodes = {
  'a': [1, 2],
  'b': [1, 2, 3],
  'c': [2, 3],
};

String _page(String site, {bool updated = false}) {
  final episodes = [..._episodes[site]!, if (updated) 4];
  final version = updated ? 'v2' : 'v1';
  return jsonEncode({
    'list': [
      {
        'vod_id': _ids[site],
        'vod_name': site == 'a' ? '甄嬛传' : '后宫·甄嬛传',
        'vod_year': 2011,
        'type_name': '国产剧',
        'vod_play_from': r'主线$$$备用',
        'vod_play_url': [
          for (final server in ['main', 'backup'])
            [
              for (final number in episodes) '第$number集\$https://$site.example.org/$version/$server/$number.m3u8',
            ].join('#'),
        ].join(r'$$$'),
      },
    ],
  });
}

Future<VodLibrary> _saveSelection() async {
  final lib = VodLibrary('家庭');
  final subscription = await VodBox.searchSubscription(
    jsonEncode({
      'sites': [
        for (final site in _ids.keys) {'type': 1, 'name': site, 'api': 'https://$site.example.org/provide/vod'},
      ],
    }),
  );
  lib.sources.addAll(subscription.sources);
  final engine = VodBoxSearch(read: (uri) async => _page(uri.host.split('.').first));
  final result = await engine.search(lib.sources, '甄嬛传').last;
  expect(result.failed, 0);
  final show = VodBox.retain(lib.sources, result.titles.single);
  expect(show.episodes.map((e) => e.routes.length), [4, 6, 4]);
  show
    ..toggleFavorite()
    ..last = 1
    ..updatedAt = 123456;
  final ep = show.episodes[1];
  ep
    ..route = ep.routes.indexWhere((r) => r.url == 'https://b.example.org/v1/backup/2.m3u8')
    ..pinned = true
    ..position = 27123
    ..duration = 2400000;
  expect(ep.route, greaterThanOrEqualTo(0));
  await lib.saveSources();
  return lib;
}

Future<VodLibrary> _reload() async {
  final lib = VodLibrary('家庭');
  await lib.loadSources();
  return lib;
}

void _expectStation(VodSource site, {bool updated = false}) {
  final name = site.name;
  final show = site.titles.single;
  expect(show.id, '${site.id}:${_ids[name]}');
  expect(show.origins, {site.id: show.id});
  expect(site.searchOnly, isTrue);
  expect(site.retained, contains(show.id));
  expect(show.episodes.length, _episodes[name]!.length + (updated ? 1 : 0));
  expect(show.favorite, isTrue);
  final selected = show.episodes[show.last];
  expect(VodBox.sameEpisode(selected.name, '第02集'), isTrue);
  expect(selected.position, 27123);
  expect(selected.pinned, name == 'b');
  if (name == 'b') expect(selected.url, endsWith('/backup/2.m3u8'));
  for (final e in show.episodes) {
    expect(e.routes, hasLength(2));
    for (final route in e.routes) {
      expect(route.sourceId, site.id);
      expect(route.sourceName, site.name);
      expect(Uri.parse(route.url).host, '$name.example.org');
      expect(route.url, contains(updated ? '/v2/' : '/v1/'));
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('living/vault');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final vault = <String, String>{};

  setUp(() {
    vault.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'read':
          return vault[call.arguments];
        case 'write':
          final args = call.arguments as Map<Object?, Object?>;
          vault[args['key']! as String] = args['value']! as String;
          return null;
        case 'delete':
          vault.remove(call.arguments);
          return null;
        default:
          throw UnsupportedError(call.method);
      }
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('vault splits a retained three-site result and restores its shared bookmark and manual server', () async {
    await _saveSelection();
    final restored = await _reload();
    expect(restored.sources, hasLength(3));
    restored.sources.forEach(_expectStation);
    final merged = VodBox.merge(restored.online).single;
    expect(merged.episodes.map((e) => e.routes.length), [4, 6, 4]);
    expect(merged.favorite, isTrue);
    expect(merged.last, 1);
    expect(merged.episodes[1].position, 27123);
    expect(merged.episodes[1].pinned, isTrue);
    expect(merged.episodes[1].url, 'https://b.example.org/v1/backup/2.m3u8');
    expect(await VodLibrary.publicTitles('访客'), isEmpty);
    await VodLibrary.togglePublicFavorite('家庭', restored.sources.last.titles.single.id);
    final next = await _reload();
    expect(next.online.every((t) => !t.favorite), isTrue);
    expect(VodBox.merge(next.online).single.episodes[1].pinned, isTrue);
  });

  test('each site refreshes its own id and retains its own older routes on outage', () async {
    await _saveSelection();
    final library = await _reload();
    final reads = <String, String?>{};
    final batch = await library.checked(
      fetch:
          (source) => source.refresh(
            read: (uri) async {
              final site = uri.host.split('.').first;
              reads[site] = uri.queryParameters['ids'];
              if (site == 'c') throw const HttpException('offline');
              return _page(site, updated: true);
            },
          ),
    );
    expect(reads, {'a': '101', 'b': '202', 'c': '303'});
    await library.replaceAll(batch.sources);
    final restored = await _reload();
    for (final site in restored.sources) {
      _expectStation(site, updated: site.name != 'c');
    }
    final merged = VodBox.merge(restored.online).single;
    expect(merged.episodes.map((e) => e.routes.length), [4, 6, 4, 4]);
    expect(merged.newCount, 1);
    expect(merged.episodes[1].url, 'https://b.example.org/v2/backup/2.m3u8');
    expect(merged.episodes[1].pinned, isTrue);
  });

  test('deleting an owner and then a pinned station removes only its own playback candidates', () async {
    final before = await _saveSelection();
    // Re-read the saved station slices before the source picker removes a site.
    await before.loadSources();
    await before.replaceAll(before.sources.where((s) => s.name != 'a').toList());
    final next = await _reload();
    expect(next.sources.map((s) => s.name), ['b', 'c']);
    final merged = VodBox.merge(next.online).single;
    expect(merged.episodes.map((e) => e.routes.length), [2, 4, 4]);
    expect(merged.episodes[1].pinned, isTrue);
    expect(vault.values.single, isNot(contains('a.example.org')));
    await next.replaceAll(next.sources.where((s) => s.name != 'b').toList());
    final last = await _reload();
    _expectStation(last.sources.single);
    expect(vault.values.single, isNot(contains('b.example.org')));
  });
}
