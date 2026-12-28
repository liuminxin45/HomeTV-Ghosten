import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema_metadata.dart';
import 'package:ghosten_player/pages_tv/living/naming_index.dart' show Data;
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

const _q = (title: '甄嬛传', series: true, year: '2011');
const _picture = 'https://p.ssl.qhimg.com/test.jpg';
VodTitle _show() => VodTitle(_q.title, [], category: '剧集', year: _q.year);
Data _row(String id, String year) => {
  'cat_id': '2',
  'titleTxt': '后宫甄嬛传',
  'en_id': id,
  'year': year,
  'cover': _picture,
  'actList': ['甲', '乙'],
  'dirList': ['丙'],
  'score': '9.1',
  'description': '<b>剧情</b>',
  'tag': ['古装'],
  'playlinks': {'fake': 'https://example.invalid/video'},
};
Data _hits(List<Data> rows) => {
  'code': 0,
  'data': {
    'longData': {'rows': rows},
  },
};
bool _active() => true;

class _Real extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('living/vault');
  final cache = <String, String>{};
  setUp(() {
    cache.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'read') return cache[call.arguments];
      final args = call.arguments as Map<Object?, Object?>;
      if (call.method == 'write') cache[args['key']! as String] = args['value']! as String;
      return null;
    });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null),
  );
  test('verified title fetches one card, never play URLs, supports offline and cleans removed works', () async {
    final urls = <Uri>[];
    final m = CinemaMetadata(
      '家庭',
      fetch: (u) async {
        urls.add(u);
        if (u.path == '/index') return _hits([_row('wrong', '1999'), _row('right', '2011')]);
        return {
          'data': {
            'title': '后宫甄嬛传',
            'allepidetail': {
              'site': [
                {'v_cover': 'http://pic1.iqiyipic.com/img.jpg'},
              ],
            },
          },
        };
      },
    );
    expect(await m.update({_q: true}, lookup: true, active: _active), isTrue);
    final card = m.match(_show())!;
    expect(card.poster, _picture);
    expect(card.info['actors'], '甲 / 乙');
    expect(card.info['director'], '丙');
    expect(card.info['backdrop'], 'https://pic1.iqiyipic.com/img.jpg');
    expect(card.description, '剧情');
    expect(card.rating, '9.1');
    expect(card.episodes, isEmpty);
    expect(urls.first.queryParameters, {'kw': '甄嬛传'});
    expect(urls.last.queryParameters['id'], 'right');
    expect(cache.values.single, isNot(contains('example.invalid')));
    final offline = CinemaMetadata('家庭', fetch: (u) async => fail('unexpected request'));
    await offline.update({_q: true}, lookup: true, active: _active);
    expect(offline.match(_show())!.poster, _picture);
    await offline.update({}, lookup: true, active: _active);
    expect(offline.match(_show()), isNull);
    expect(cache.values.single, '{}');
  });
  test('fixed public listing performs local match without transmitting private titles', () async {
    for (final flags in [(false, true), (true, false)]) {
      cache.clear();
      final urls = <Uri>[];
      final m = CinemaMetadata(
        '家庭',
        fetch: (u) async {
          urls.add(u);
          return {
            'data': {
              'movies': [
                {'title': '甄嬛传', 'id': 'public', 'pubdate': '2011-01-01', 'cdncover': '//p.ssl.qhimg.com/test.jpg'},
              ],
            },
          };
        },
      );
      expect(await m.update({_q: flags.$2}, lookup: flags.$1, active: _active), isTrue);
      expect(urls.single.path, '/v1/filter/list');
      expect(urls.single.queryParameters.keys, unorderedEquals(['catid', 'rank', 'size', 'pageno']));
      expect(m.match(_show())!.poster, _picture);
    }
  });
  test('ambiguous results, conflicting years and wrong categories are not attached', () async {
    for (final rows in [
      [_row('abc', '2011'), _row('xyz', '2011')],
      [_row('abc', '2013')],
      [
        {..._row('abc', '2011'), 'cat_id': '1'},
      ],
    ]) {
      cache.clear();
      final m = CinemaMetadata('家庭', fetch: (u) async => _hits(rows));
      await m.update({_q: true}, lookup: true, active: _active);
      expect(m.match(_show()), isNull);
    }
  });
  test('children, inactive scopes and unsafe fragments never query; image URLs are constrained', () async {
    for (final s in ['真实名字.mp4', 'https://host', '../目录', '家庭录像', '下载链接', '18612345678', 'S01E01', '提取码', '网盘分享']) {
      expect(CinemaMetadata.validTitle(s), isFalse, reason: s);
    }
    for (final v in [
      'https://p1.qhimg.com.evil.com/a.jpg',
      'https://user@p1.qhimg.com/a.jpg',
      'https://localhost/a.jpg',
      'https://p1.qhimg.com/a.jpg?a=1',
    ]) {
      expect(CinemaMetadata.picture(v), isNull);
    }
    for (final mode in [('儿童', true), ('家庭', false)]) {
      final m = CinemaMetadata(mode.$1, fetch: (u) async => fail('no request allowed'));
      expect(await m.update({_q: true}, lookup: true, active: () => mode.$2), isFalse);
    }
  });
  test('fixed listings finish before choosing an undated remake and stop while navigating', () async {
    final urls = <Uri>[];
    final m = CinemaMetadata(
      '家庭',
      fetch: (u) async {
        urls.add(u);
        final page = u.queryParameters['pageno'];
        return {
          'data': {
            'movies': [
              if (u.queryParameters['catid'] == '2')
                {'id': 'mock$page', 'title': '同名剧', 'cdncover': _picture, 'pubdate': page == '1' ? '2010' : '2020'},
            ],
          },
        };
      },
    );
    const q = (title: '同名剧', series: true, year: '');
    final title = VodTitle('同名剧', [], category: '剧集');
    for (int i = 0; i < 8; i++) {
      final before = m.alternatives(title).length;
      final changed = await m.update({q: true}, lookup: false, active: _active);
      // The picker refreshes once when all three candidate IDs become available.
      expect(changed, before == 0 && urls.length == 18);
      expect(m.match(title), isNull);
      expect(m.alternatives(title), hasLength(urls.length == 18 ? 3 : 0));
    }
    expect(urls, hasLength(18));
    expect(urls.every((u) => const ['rankhot', 'rankpoint'].contains(u.queryParameters['rank'])), isTrue);
    expect(m.match(VodTitle('同名剧', [], category: '剧集')), isNull);
  });
  test('live public drama metadata and cover', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final m = CinemaMetadata('测试');
      expect(await m.update({_q: true}, lookup: true, active: _active), isTrue);
      final card = m.match(_show())!;
      expect(card.poster, isNotEmpty);
      expect(card.info['actors'], isNotEmpty);
      expect(card.description, isNotEmpty);
      final client = HttpClient();
      try {
        for (final photo in [card.poster!, if (card.info['backdrop'] case final image?) image]) {
          final req = await client.getUrl(Uri.parse(photo));
          req.followRedirects = false;
          final res = await req.close();
          expect(res.statusCode, 200);
          expect(res.headers.contentType?.primaryType, 'image');
          expect(await res.fold<int>(0, (n, p) => n + p.length), greaterThan(1024));
        }
      } finally {
        client.close(force: true);
      }
    }, _Real());
  }, skip: !const bool.fromEnvironment('LIVE_CATALOG'));
}
