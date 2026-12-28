import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/video_source.dart';

const sid = '7700000000000000001';
VideoMap item({String id = sid, String name = '山河', int eps = 68}) => {
  'id': id,
  'title': name,
  'cover': 'https://p3-novel.byteimg.com/novel-pic/abcdef0123456789',
  'new_at': '2026-12-10',
  'eps': eps,
  'kind': 'ai',
  'refs': {'1': 15, '2': 26},
};
String page([List<VideoMap>? entries]) => jsonEncode({
  'source': 'wmefanit/hongguo-data',
  'version': 1,
  'entries': entries ?? [item()],
});
String reply(Uri request, {VideoMap extra = const {}, bool episode = false}) {
  final huya = request.host == 'www.huyaapi.com';
  final media = huya ? '1080p.huyall.com' : 'play.hhuus.com';
  const d = r'$';
  final url =
      episode
          ? [for (int i = 1; i <= 68; i++) '第$i集${d}https://$media/series/$i.m3u8'].join('#')
          : '全集完结${d}https://$media/all/index.m3u8';
  return jsonEncode({
    'code': 1,
    'list': [
      {
        'vod_id': huya ? 15 : 26,
        'type_id': huya ? 50 : 53,
        'vod_year': '2026',
        'type_name': 'AI漫剧',
        'vod_name': '山河',
        'vod_remarks': '全集完结',
        'vod_play_url': '网页${d}https://$media/player/123$d$d$d$url',
        ...extra,
      },
    ],
  });
}

void main() {
  test('Community catalog is real, bounded, public and contains no player locations', () async {
    final body = await File(HongGuoVideo.asset).readAsString();
    final doc = jsonDecode(body) as VideoMap;
    expect(doc['source'], 'wmefanit/hongguo-data');
    final entries = (doc['entries'] as List).cast<VideoMap>();
    expect(entries.length, greaterThan(24));
    expect({for (final r in entries) r['id']}.length, entries.length);
    expect(body, isNot(matches(r'hongguoduanju\.com|\.mp4|\.m3u8|token=|cookie|login|video/public')));
    final sites =
        (jsonDecode(await File('docs/living/v132/three-sites.json').readAsString()) as VideoMap)['sites'] as List;
    expect(sites.cast<VideoMap>().map((e) => e['api']), HongGuoVideo.stations);
    final api = HongGuoVideo(catalog: () async => body, read: (_) => fail('no requests while browsing'));
    addTearDown(api.close);
    var all = 0;
    var cursor = '';
    do {
      final batch = await api.load(VideoLane.popular, null, cursor: cursor);
      expect(batch.posts.length, lessThanOrEqualTo(36));
      all += batch.posts.length;
      cursor = batch.next;
    } while (cursor.isNotEmpty);
    expect(all, entries.length);
    for (final lane in [VideoLane.featured, VideoLane.comics, VideoLane.liveDrama]) {
      expect((await api.load(lane, null)).posts, isNotEmpty);
    }
  });
  test('Local exact search, no duplicate IDs, no official service or disabled source', () async {
    final api = HongGuoVideo(
      catalog: () async => page([item(), item(), item(id: 'xx')]),
      read: (_) => fail('no network without permission'),
    );
    final p = (await api.load(VideoLane.search, null, query: '山河')).posts.single;
    expect(p.available, 0);
    expect(await api.candidates(p), unorderedEquals(HongGuoVideo.stations.skip(1)));
    expect(await api.canStart(p), isFalse);
    await expectLater(api.detail(p, null), throwsA(VideoError.shortSource));
    api.close();
    await expectLater(api.load(VideoLane.featured, null), throwsA(VideoError.cancelled));
  });
  test('Merged editions stay one movie with separate resume ID and two eligible routes', () async {
    var enabled = HongGuoVideo.stations;
    final api = HongGuoVideo(
      catalog: () async => page(),
      enabled: () => enabled,
      read: (u) async {
        expect(u.queryParameters.keys, unorderedEquals(['ac', 'ids']));
        expect(u.queryParameters['ac'], 'detail');
        expect(u.scheme, 'https');
        return reply(u);
      },
    );
    addTearDown(api.close);
    final post = (await api.load(VideoLane.featured, null)).posts.single;
    final detail = await api.detail(post, null);
    expect(detail.episodeCount, 68);
    final part = detail.parts.single;
    expect(part.id, HongGuoVideo.combinedId);
    expect(part.title, '全集版');
    final stream = await api.resolve(detail, part, null, 80);
    expect(stream.urls.length, 2);
    expect(stream.urls.every((s) => s.endsWith('.m3u8')), isTrue);
    expect(stream.headers, isEmpty);
    await expectLater(api.resolve(detail, VideoPart(part.id, part.title, 0), null, 80), throwsA(VideoError.mismatch));
    enabled = const [];
    await expectLater(api.resolve(detail, part, null, 80), throwsA(VideoError.shortSource));
  });
  test('Prefer a real contiguous set; 6, 20 and finale resolve to distinct positions', () async {
    final api = HongGuoVideo(
      catalog: () async => page(),
      enabled: () => HongGuoVideo.stations,
      read: (u) async => reply(u, episode: u.host == 'play.hhuus.com' || u.host == 'hhzyapi.com'),
    );
    addTearDown(api.close);
    final detail = await api.detail((await api.load(VideoLane.featured, null)).posts.single, null);
    expect(detail.parts.length, 68);
    for (final n in [1, 6, 20, 68]) {
      final v = await api.resolve(detail, detail.parts[n - 1], null, 80);
      expect(v.urls.single, 'https://play.hhuus.com/series/$n.m3u8');
    }
  });
  test('One failure never hides the other site, mismatches and unsafe URLs are refused', () async {
    VideoMap changes = {};
    final api = HongGuoVideo(
      catalog: () async => page(),
      enabled: () => HongGuoVideo.stations,
      read: (u) async {
        if (u.host == 'www.huyaapi.com') throw VideoError.offline;
        return reply(u, extra: changes);
      },
    );
    addTearDown(api.close);
    final p = (await api.load(VideoLane.popular, null)).posts.single;
    expect((await api.detail(p, null)).parts.single.title, '全集版');
    for (final entry in <VideoMap>[
      {'vod_id': 123},
      {'vod_name': '山河第二季'},
      {'vod_year': 2025},
      {'type_name': '解说'},
      {'vod_remarks': '全52集（合全集）'},
      {'vod_points_play': 2},
      {'vod_play_url': r'全集$https://play.hhuus.com.evil.example/p.m3u8'},
      {'vod_play_url': r'全集$http://play.hhuus.com/p.m3u8'},
      {'vod_play_url': r'全集$https://127.0.0.1/p.m3u8'},
      {'vod_play_url': r'预告$https://play.hhuus.com/p.m3u8'},
      {'vod_play_url': r'第1集$https://play.hhuus.com/p.m3u8#第3集$https://play.hhuus.com/3.m3u8'},
    ]) {
      changes = entry;
      await expectLater(api.detail(p, null), throwsA(isA<VideoError>()));
    }
  });
  test('Leaving closes the pending operation; early response after teardown cannot publish', () async {
    final pending = Completer<String>();
    int loads = 0;
    final api = HongGuoVideo(
      catalog: () {
        loads++;
        return pending.future;
      },
    );
    final a = expectLater(api.load(VideoLane.featured, null), throwsA(VideoError.cancelled));
    final b = expectLater(api.load(VideoLane.popular, null), throwsA(VideoError.cancelled));
    api.close();
    pending.complete(page());
    await Future.wait([a, b]);
    expect(loads, 1);
  });
}
