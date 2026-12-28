import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/lan_cache.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/naming_index.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/watch_hub.dart';
import 'package:ghosten_player/pages_tv/living/watch_intent.dart';

void main() {
  test('scheduled cloud transfer requires a separate explicit command', () {
    expect(watchRequest('开启夸克自动转存')?.action, WatchAction.prepareCloud);
    expect(watchRequest('停止夸克自动转存')?.action, WatchAction.stopCloud);
    expect(watchRequest('不要开启夸克自动转存'), isNull);
    expect(watchRequest('能否开启夸克自动转存'), isNull);
    expect(watchRequest('智能缓存后续剧集')?.action, WatchAction.automatic);
  });

  Work show(List<int> numbers) => Work.result(
    VodTitle(
      '城市漫游',
      [for (final n in numbers) VodEpisode('第$n集', 'https://video.example.org/$n.mp4')],
      id: 'series',
      category: '剧集',
    ),
  );
  test('3.11 voice separates read only, save and series grants', () {
    expect(watchRequest('帮我找个稳定版')!.save, isFalse);
    expect(watchRequest('找一个夸克版本并保存下来')!.save, isTrue);
    expect(watchRequest('把这一季缺的补齐')!.action, WatchAction.fillSeason);
    expect(watchRequest('停止补集')!.action, WatchAction.stopSeason);
    expect(watchRequest('不要把这一季缺的补齐'), isNull);
    expect(watchRequest('开启画质优选')!.action, WatchAction.optimize);
    expect(watchRequest('开启画质优选吗'), isNull);
    expect(watchRequest('太卡了'), isNull);
  });
  test('commands, no ambient or quoted save instructions', () {
    for (final s in ['这个太卡了，帮我找个夸克的。', '帮我找到能看的版本，准备好了告诉我。', '帮我找个夸克网盘资源', '寻找更好的片源']) {
      expect(watchRequest(s)?.action, WatchAction.rescue, reason: s);
    }
    for (final s in [
      '这个太卡了',
      '帮我找个夸克的？',
      '不要帮我找个夸克的',
      '别帮我缓存',
      '帮我找个夸克的是啥意思',
      '找电影',
      '找个夸克的然后播放第二集',
      '太卡了换源',
      '帮我缓存下一百集',
      '搜索甄嬛传',
      '帮我找到能看的版本吗',
    ]) {
      expect(watchRequest(s), isNull, reason: s);
    }
    expect(watchRequest('只验证一下夸克片源')?.action, WatchAction.verify);
    expect(watchRequest('切到准备好的版本')?.action, WatchAction.switchReady);
    expect(watchRequest('取消找源')?.action, WatchAction.cancel);
  });

  test('night queue and explicit stop are scoped to selected programme', () {
    final plan = watchRequest('今晚帮我缓存接下来五集。')!;
    expect(plan.action, WatchAction.next);
    expect(plan.count, 5);
    expect(plan.night, isTrue);
    expect(watchRequest('缓存下一集')?.count, 1);
    expect(watchRequest('这部剧帮我提前准备好。')?.action, WatchAction.automatic);
    expect(watchRequest('把这部电影下载下来，周末看。')?.action, WatchAction.cache);
    expect(watchRequest('这部剧不用再缓存了。')?.action, WatchAction.stop);
    expect(watchRequest('缓存好了吗')?.action, WatchAction.status);
  });

  test('no automatic leap over gaps, duplicates or unknown slots', () {
    expect(upcoming(show([1, 2, 3, 4, 6]), 0, 5, next: true), [1, 2, 3]);
    expect(upcoming(show([1, 3, 4]), 0, 1, next: true), isEmpty);
    expect(mediaSlot(show([1, 1, 2]), 0), isNull);
    expect(mediaSlot(Work.result(VodTitle('电影', [VodEpisode('正片', 'private:q.f')])), 0), (season: 0, episode: 0));
    expect(upcoming(show([1, 2, 3]), 0, 3), [0, 1, 2]);
  });

  test('prefetch uses both measured buffer and time watched', () {
    int depth(int seconds, int ahead, {bool low = false}) =>
        prefetchDepth(Duration(seconds: seconds), const Duration(seconds: 2000), Duration(seconds: ahead), low);
    expect(depth(299, 90), 0);
    expect(depth(399, 60), 0);
    expect(depth(400, 30), 1);
    expect(depth(1200, 30), 2);
    expect(depth(1800, 10), 0);
    expect(depth(1200, 30, low: true), 0);
  });

  test('one opaque FIFO group per member and work, independent of episode URL', () {
    final work = show([1, 2]);
    final id = cacheWork('a', work);
    expect(LanCache.validId(id), isTrue);
    expect(id, cacheWork('a', show([1, 2, 3])));
    expect(id, isNot(cacheWork('b', work)));
    expect(id, isNot(cacheKey('a', work, 0, 0)));
    expect(id, isNot(cacheKey('a', work, 1, 0)));
  });

  test('pinning, edition, member scope and distinct origins', () {
    final work = show([1, 2]);
    expect(cacheKey('a', work, 0, 0), isNot(cacheKey('a', work, 1, 0)));
    expect(cacheKey('a', work, 0, 0), isNot(cacheKey('b', work, 0, 0)));
    final ep = VodEpisode(
      '第1集',
      'private:q.account.file',
      alternatives: const [
        VodRoute('默认', 'https://cdn.example.org/1.mp4'),
        VodRoute('导演剪辑版', 'https://cdn.example.org/cut.mp4'),
      ],
    );
    expect(cacheRoutes(ep), [1]);
    expect(preparationRoutes(ep), [0, 1]);
    ep.pinned = true;
    expect(cacheRoutes(ep), isEmpty);
    expect(preparationRoutes(ep), [0]);
    for (final url in [
      'private:q.user.file',
      'https://user:pass@example.org/a',
      'http://example.org/a',
      'https://127.0.0.1/a',
      'https://192.168.1.1/a',
      'https://[::1]/a',
      'https://192.168.0.250:18766/',
    ]) {
      expect(LanCache.publicMedia(url), isFalse, reason: url);
    }
    expect(LanCache.segment('../000001.ts'), isFalse);
    expect(LanCache.validRange('bytes=17-45,56-100'), isFalse);
  });

  test('agent never promotes a query into permission for another slot or a transfer', () {
    final row = <String, dynamic>{
      'ref': 'w_1',
      'season': 1,
      'episode': 2,
      'title': '城市漫游',
      'year': 2018,
      'save': false,
    };
    final task = {...row, 'kind': 'rescue', 'id': 'a' * 64};
    expect(sameRescue(row, task), isTrue);
    for (final k in row.keys) {
      expect(sameRescue(row, {...task, k: k == 'save' ? true : 'tampered'}), isFalse);
    }
  });

  final profile = Platform.environment['LIVING29_TEST_PROFILE'];
  final id = Platform.environment['LIVING29_TEST_SAMPLE'];
  if (profile != null && id != null) {
    test('paired LAN sample passes through opaque localhost gateway, range and revocation', () async {
      final cfg = jsonDecode(await File(profile).readAsString()) as Data;
      final cache = LanCache(cfg);
      addTearDown(cache.dispose);
      await cache.bind();
      final jobs = await cache.jobs();
      final job = jobs.singleWhere((j) => j['id'] == id);
      final stream = cache.stream(id, job['kind'] as String)!;
      expect(stream.headers, isEmpty);
      final client = HttpClient()..findProxy = ((_) => 'DIRECT');
      addTearDown(() => client.close(force: true));
      final url = Uri.parse(stream.url);
      expect(url.host, '127.0.0.1');
      final req = await client.getUrl(url);
      req.headers.set('Range', 'bytes=0-65535');
      final res = await req.close();
      expect(res.statusCode, 206);
      expect(await res.fold<int>(0, (n, b) => n + b.length), 65536);
      final head = await (await client.headUrl(url)).close();
      await head.drain<void>();
      expect(head.statusCode, 200);
      expect(head.contentLength, job['total']);
      cache.release();
      final gone = await (await client.getUrl(url)).close();
      await gone.drain<void>();
      expect(gone.statusCode, 404);
    });
  }
}
