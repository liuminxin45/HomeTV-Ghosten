import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/agent_search.dart';
import 'package:ghosten_player/pages_tv/living/public_releases.dart';

void main() {
  test('a local release date is corrected only for an exact catalogue identity', () {
    const key = 'cn.1.hqnnYhH1QHLASx';
    expect(originalYear(key, '星际穿越', '2020'), '2014');
    expect(originalYear(key, '星际穿越', '2022'), '2022');
    expect(originalYear('other', '星际穿越', '2020'), '2020');
    expect(originalYear(key, '另一部作品', '2020'), '2020');
  });
  test('only final safe clues and explicit constraints pass to the catalogue', () {
    for (final bad in ['请推荐一个网盘资源', '推荐 https://example.com', '推荐我的私人相册', '不要看那个电影', '《盗梦空间》', '播放聪明镇']) {
      expect(movieRequest(bad), isNull, reason: bad);
    }
    final people = movieRequest('梁朝伟和刘德华一起演的电影', hints: {'people': '梁朝伟,刘德华,郭富城', 'director': '王晶'})!;
    expect(people['mode'], 'people');
    expect(people['people'], ['梁朝伟', '刘德华']);
    expect(people.containsKey('director'), isFalse);
    final refine = movieRequest('只要2002年拍的', previous: people)!;
    expect(refine['query'], contains('只要2002年'));
    expect(refine['people'], people['people']);
    expect(movieRequest('换一批', previous: refine)!['query'], refine['query']);
    expect(movieRequest('推荐三部犯罪电影')!['mode'], 'discover');
  });
  test('one job reports actual phases, keeps distinct remakes, drops external artwork', () async {
    const id = 's_0123456789abcdef0123456789abcdef';
    final phases = <String>[];
    final request = movieRequest('推荐几部悬疑电影')!;
    var n = 0;
    final hints = await pollTitles(
      request['query'] as String,
      () => true,
      (path, data) async {
        if (path == 'search') {
          expect(data, request);
          return {'id': id, 'status': 'pending'};
        }
        expect(path, 'search/poll');
        if (n < 3) {
          return {
            'id': id,
            'status': 'pending',
            'stage': ['local', 'sources', 'codex'][n++],
          };
        }
        return {
          'id': id,
          'status': 'done',
          'items': [
            for (final year in [1980, 1980, 2000])
              {
                'key': 'film.$year',
                'title': '远方来信',
                'year': year,
                'type': 'movie',
                'aliases': [],
                'poster': 'https://evil.invalid/cover.jpg',
                'url': 'file:///bad',
              },
          ],
        };
      },
      request: request,
      onStage: phases.add,
      interval: Duration.zero,
    );
    expect(phases, ['local', 'sources', 'codex']);
    expect(hints.map((h) => h.year), [1980, 2000]);
    expect(hints.every((h) => h.poster.isEmpty), isTrue);
  });
}
