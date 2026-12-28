import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema_metadata.dart';
import 'package:ghosten_player/pages_tv/living/public_catalog.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

PublicCatalog _bundle(List<List<Object>> rows) =>
    decodePublicCatalog(Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(rows)))));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('living/vault');
  final cache = <String, String>{};
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    cache.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'read') return cache[call.arguments];
      final args = call.arguments as Map;
      if (call.method == 'write') cache[args['key'] as String] = args['value'] as String;
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  const photo = 'p2.qhimg.com/photo.jpg';
  const show = (title: '启程 第三季', series: true, year: '');
  VodTitle tv(String title, [String year = '']) => VodTitle(title, [], category: '剧集', year: year);
  final catalog = _bundle([
    [3, 'abc', '啟程 第3季', '', photo],
    [3, 'xyz', '啟程 第2季', '', 'p1.qhimg.com/second.jpg'],
    [2, 'v01', '同名', '2010', photo],
    [2, 'v02', '同名', '2020', photo],
    [1, 'v03', '同名', '2020', photo],
    [4, 'v04', '动画', '2024', photo],
    [2, 'v05', '错误来源', '2024', 'untrusted.invalid/p.jpg'],
    [3, 'v06', '远游 第 1 季', '', photo],
    [3, 'v07', '远游 第 2 季', '', photo],
    [3, 'v08', '返航', '', photo],
    [3, 'v09', '返航 第三季', '', photo],
    [3, 'v10', '山海', '', photo],
    [3, 'v11', '山海 第1季', '', photo],
  ]);
  test('only the original can represent season one and ambiguous editions stay blank', () async {
    final m = CinemaMetadata('家庭', catalog: () async => catalog, fetch: (_) async => fail('no network'));
    await m.load();
    expect(m.match(tv('远游'))?.id, 'catalog.360.3.v06');
    expect(m.match(tv('远游第二季'))?.id, 'catalog.360.3.v07');
    expect(m.match(tv('返航 第一季'))?.id, 'catalog.360.3.v08');
    expect(m.match(tv('返航 第 01 季'))?.id, 'catalog.360.3.v08');
    expect(m.match(tv('返航 第二季')), isNull);
    expect(m.match(tv('返航第3季'))?.id, 'catalog.360.3.v09');
    expect(m.match(tv('山海')), isNull);
  });
  test('complete bundled metadata is immediate and can supersede an older cached miss without a query', () async {
    final original = CinemaMetadata(
      '家庭',
      fetch:
          (_) async => {
            'data': {'movies': []},
          },
    );
    for (int i = 0; i < 6; i++) {
      await original.update({show: true}, lookup: false, active: () => true);
    }
    expect(original.match(tv(show.title)), isNull);
    expect(cache, isNotEmpty);
    final m = CinemaMetadata('家庭', catalog: () async => catalog, fetch: (_) async => fail('no network'));
    await m.load();
    expect(m.match(tv(show.title))?.poster, 'https://$photo');
    expect(m.match(tv(show.title))?.category, '综艺');
    expect(m.match(tv('启程第2季'))?.poster, 'https://p1.qhimg.com/second.jpg');
    expect(m.match(tv('启程')), isNull);
    expect(m.match(tv('启程第四季')), isNull);
    expect(m.match(tv('同名')), isNull);
    expect(m.match(tv('同名', '2020'))?.id, 'catalog.360.2.v02');
    expect(m.match(tv('同名', '2011')), isNull);
    expect(m.match(VodTitle('同名', [], year: '2020'))?.id, 'catalog.360.1.v03');
    expect(m.match(tv('动画'))?.category, '动漫');
    expect(m.match(tv('错误来源')), isNull);
    expect(m.match(VodTitle(show.title, [])), isNull);
    await m.update({show: true}, lookup: false, active: () => true);
    expect(m.match(tv(show.title))?.poster, 'https://$photo');
  });

  test('fixed pages retry and a second release retracts a bundled match without an outbound title', () async {
    var now = DateTime(2026, 12);
    final urls = <Uri>[];
    final m = CinemaMetadata(
      '家庭',
      catalog: () async => catalog,
      clock: () => now,
      fetch: (uri) async {
        urls.add(uri);
        if (urls.length == 1) throw const SocketException('offline');
        return {
          'data': {
            'movies': [
              if (uri.queryParameters['catid'] == '3') {'title': '启程 第三季', 'id': 'new', 'cdncover': 'https://$photo'},
            ],
          },
        };
      },
    );
    Future<bool> sync() => m.update({show: true}, lookup: false, active: () => true);
    await m.load();
    expect(m.match(tv(show.title))?.poster, 'https://$photo');
    await sync();
    await sync();
    expect(urls.length, 1);
    now = now.add(const Duration(minutes: 1));
    for (int i = 0; i < 6; i++) {
      await sync();
    }
    expect(urls, hasLength(19));
    expect(urls[0], urls[1]);
    expect(urls.every((u) => u.path == '/v1/filter/list' && !u.queryParameters.containsKey('kw')), isTrue);
    expect(m.match(tv(show.title)), isNull);
    final offline = CinemaMetadata('家庭', catalog: () async => catalog, fetch: (_) async => fail('no network'));
    await offline.load();
    expect(offline.match(tv(show.title)), isNull);
    final child = CinemaMetadata('儿童', catalog: () async => fail('disabled for children'));
    await child.load();
    expect(child.match(tv(show.title)), isNull);
  });

  test('shipped catalog contains public names and only approved image hosts', () async {
    final catalog = decodePublicCatalog(await File('assets/living/public_catalog.json.gz').readAsBytes());
    expect(catalog.titles.length, greaterThan(3000));
    expect(catalog.find('现在就出发 第三季').single.category, 3);
    expect(catalog.find('甄嬛传').any((e) => e.year == '2011'), isTrue);
    final categories = <int>{};
    for (final title in catalog.titles) {
      for (final entry in catalog.find(title)) {
        categories.add(entry.category);
        if (entry.poster.isNotEmpty) expect(CinemaMetadata.picture(entry.poster), entry.poster);
      }
    }
    expect(categories, {1, 2, 3, 4});
    if (appFlavor == 'living') expect(await publicTitles(), catalog.titles);
  });
}
