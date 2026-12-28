import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

VodSource _site(String key, List<int> numbers, {String? actor, String? rankDate, bool finalSeason = false}) =>
    VodSource.parse(
      jsonEncode({
        'name': '资料 $key',
        'titles': [
          {
            'id': 'episode',
            'name': '长安夜雪',
            'category': '剧集',
            'year': 2026,
            'actors': [actor ?? '甲'],
            'director': '导演乙',
            'language': '国语',
            'completed': finalSeason,
            'rating': '8.1',
            'genres': ['悬疑', '古装'],
            'description': '$key 的简介',
            'poster': 'https://art.example.org/$key.png',
            'backdrop': 'https://art.example.org/$key.jpg',
            if (rankDate != null) ...{'rank': 2, 'rankDate': rankDate, 'rankSource': '样本', 'rankRegion': '中国'},
            'episodes': [
              for (final n in numbers)
                {
                  'name': '第 $n 集',
                  'url': 'https://movie.example.org/$key/$n.mp4',
                  'title': '章节$n',
                  'description': '故事$n',
                },
            ],
          },
        ],
      }),
      address: 'https://movie.example.org/$key/list.json',
      id: key,
    );

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const vault = MethodChannel('living/vault');
  final memory = <String, String>{};
  late LivingLibrary lib;
  late VodLibrary store;
  Future<Work> project(List<VodSource> sources) async {
    await store.replaceAll(sources);
    await lib.refreshPublic();
    return lib.agentWorks.single;
  }

  setUp(() async {
    memory.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return memory[call.arguments];
      if (call.method == 'delete') {
        memory.remove(call.arguments);
        return null;
      }
      if (call.method == 'write') {
        final args = call.arguments as Map<Object?, Object?>;
        memory[args['key']! as String] = args['value']! as String;
      }
      return null;
    });
    SharedPreferences.setMockInitialValues({});
    lib = LivingLibrary(await SharedPreferences.getInstance());
    store = VodLibrary(lib.member);
  });
  tearDown(() {
    lib.dispose();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, null);
  });
  test('follow keys distinguish a gap, a new high episode, recovery and duplicate versions', () async {
    final base = [for (var i = 1; i <= 8; i++) i, 10];
    var w = await project([_site('A', base), _site('B', base)]);
    await lib.setFollowing(w, true);
    expect(lib.saved(w), isFalse);
    expect(lib.unread(w), isEmpty);
    await store.loadSources();
    expect(store.sources.every((s) => s.followed.contains(s.titles.single.id)), isTrue);
    await lib.setWatched(w, 7, true, through: true);
    expect(w.online!.resumeIndex, 7);
    expect(lib.episodeStatus(w), '第 9 集暂缺');
    expect(lib.homeRows().containsKey('继续观看'), isFalse);
    expect(lib.homeRows().containsKey('追剧更新'), isFalse);
    w = await project([
      _site('A', base),
      _site('B', [9]),
    ]);
    expect(lib.episodeStatus(w), '补齐第 9 集');
    expect(w.online!.episodes[w.online!.resumeIndex].name, '第 9 集');
    expect(lib.homeRows().keys.first, '继续观看');
    expect(lib.homeUpdate(w), '补齐第 9 集');
    expect(lib.homeRows().values.expand((e) => e).where((row) => row.id == w.id), hasLength(1));
    await lib.markUpdatesRead(w);
    expect(lib.homeUpdate(w), isEmpty);
    expect(lib.watched(w, 7), isTrue);
    expect(lib.watched(w, 8), isFalse);
    w = await project([
      _site('A', [...base, 9]),
      _site('B', [9]),
      _site('C', [9]),
    ]);
    expect(lib.unread(w), isEmpty);
    w = await project([_site('A', base)]);
    expect(lib.unread(w), isEmpty);
    w = await project([
      _site('A', [...base, 9, 11]),
    ]);
    expect(lib.unread(w), hasLength(1));
    expect(lib.episodeStatus(w), '更新至 11 集');
    expect(lib.homeUpdate(w), '新增第 11 集');
    await lib.setWatched(w, 7, false);
    expect(lib.watched(w, 7), isFalse);
    expect(lib.unread(w), hasLength(1));
    await lib.setFavorite(w, true);
    w = lib.agentWorks.single;
    await lib.setFollowing(w, false);
    expect(lib.saved(w), isTrue);
    expect(lib.following(w), isFalse);
    await lib.refreshPublic();
    expect(lib.tracked, isEmpty);
    expect(lib.favorites, hasLength(1));
    await lib.switchMember('儿童');
    expect(lib.agentWorks, isEmpty);
    expect(lib.tracked, isEmpty);
  });
  test('home only surfaces unwatched playable follow deltas, independently of watch history', () async {
    var work = await project([
      _site('A', [1, 2]),
    ]);
    await lib.setFollowing(work, true);
    expect(lib.homeRows(), isNot(contains('追剧更新')));
    work = await project([
      _site('A', [1, 2, 3]),
    ]);
    expect(lib.homeRows()['追剧更新']!.single, work);
    expect(lib.homeUpdate(work), '新增第 3 集');
    final routes = work.online!.episodes.last.routes;
    final route = routes.first;
    routes[0] = const VodRoute('离线', 'private:removed');
    expect(lib.homeRows(), isNot(contains('追剧更新')));
    routes[0] = route;
    await lib.setWatched(work, 2, true);
    expect(lib.homeRows(), isNot(contains('追剧更新')));
  });

  test('recent additions survive reload, never promote the upgrade snapshot or a new mirror', () async {
    var work = await project([
      _site('A', [1, 2]),
    ]);
    expect(lib.addedOn(work), isNull);
    work = await project([
      _site('A', [1, 2]),
      _site('B', [3]),
    ]);
    expect(lib.homeRows(), isNot(contains('最近添加')));
    final added = VodSource.parse(
      jsonEncode({
        'name': '新片',
        'titles': [
          {'name': '长安冬雨', 'id': 'rain', 'url': 'https://movie.example.org/rain.mp4'},
        ],
      }),
      address: 'https://movie.example.org/rain/list.json',
      id: 'C',
    );
    await store.replaceAll([
      _site('A', [1, 2]),
      added,
    ]);
    await lib.refreshPublic();
    final fresh = lib.homeRows()['最近添加']!.single;
    expect(fresh.title, '长安冬雨');
    final date = lib.addedOn(fresh);
    expect(date, isNotNull);
    final reloaded = LivingLibrary(await SharedPreferences.getInstance());
    await reloaded.refreshPublic();
    expect(reloaded.addedOn(reloaded.homeRows()['最近添加']!.single), date);
    await reloaded.switchMember('儿童');
    expect(reloaded.homeRows(), isNot(contains('最近添加')));
    expect(reloaded.addedOn(fresh), isNull);
    reloaded.dispose();
  });

  test('a completed film promotes real matching credits, excluding watched titles and other profiles', () async {
    final source = VodSource.parse(
      jsonEncode({
        'name': '片单',
        'titles': [
          for (final (i, title) in ['北风', '南风', '雪山'].indexed)
            {
              'name': title,
              'id': 'movie$i',
              'director': i == 2 ? '李乙' : '张甲',
              'actors': [if (i == 2) 'Alex Ray' else 'Alex Smith'],
              'genres': ['剧情'],
              'url': 'https://movie.example.org/$i.mp4',
            },
        ],
      }),
      address: 'https://movie.example.org/list.json',
      id: 'D',
    );
    source.titles.first.episodes.single
      ..duration = 100000
      ..position = 100000;
    await store.replaceAll([source]);
    await lib.refreshPublic();
    final picks = lib.homeRows()['为你推荐']!;
    expect(picks.first.title, '南风');
    expect(picks.map((e) => e.title), isNot(contains('北风')));
    await lib.switchMember('乙');
    expect(lib.homeRows(), isNot(contains('为你推荐')));
  });

  test('no autoplay through gaps, across seasons or into extras', () {
    for (final (to, advance, missing, season) in [
      ('第 1 季 第 13 集', true, null, false),
      ('第 1 季 第 14 集', false, 13, false),
      ('第 2 季 第 1 集', false, null, true),
      ('幕后花絮', false, null, false),
    ]) {
      final item = VodTitle('剧集', [VodEpisode('第 1 季 第 12 集', 'a', duration: 100, position: 100), VodEpisode(to, 'b')]);
      expect(item.canAdvance(0), advance);
      expect(item.resumeIndex, advance ? 1 : 0);
      expect(item.missingNext, missing);
      expect(item.nextSeason, season);
    }
  });
  test('continue visibility leaves playback intact, member edits project independently', () async {
    final source = _site('A', [1, 2]);
    final t = source.titles.single;
    t.episodes.first
      ..position = 32000
      ..duration = 120000;
    final w = await project([source]);
    await lib.setFavorite(w, true);
    final saved = lib.agentWorks.single;
    expect(lib.following(saved), isFalse);
    expect(lib.position(saved).inSeconds, 32);
    await lib.setHidden(saved, true);
    await lib.refreshPublic();
    expect(lib.homeRows().containsKey('继续观看'), isFalse);
    final later = lib.agentWorks.single;
    expect(lib.position(later).inSeconds, 32);
    await lib.recordCinema(later.online!, 0, 0, const Duration(seconds: 40), const Duration(seconds: 120));
    await lib.refreshPublic();
    expect(lib.homeRows()['继续观看']!.single.title, later.title);
    await lib.setWatched(lib.agentWorks.single, 0, true);
    await lib.refreshPublic();
    expect(lib.agentWorks.single.online!.resumeIndex, 1);
    await lib.setWatched(lib.agentWorks.single, 0, false);
    expect(lib.position(lib.agentWorks.single).inSeconds, 40);
    await lib.clearHistory();
    expect(lib.recent, isEmpty);
    expect(lib.favorites, hasLength(1));
  });
  test('only licensed linked metadata is merged, charts expire and personal recommendations can be disabled', () async {
    final date = DateTime.now().toIso8601String();
    var w = await project([
      _site('A', [1, 2], rankDate: date),
      _site('B', [1, 2], actor: '丙'),
    ]);
    expect(w.ratingLabel, '资料 A 8.1 分');
    expect(w.info['episode.1.1'], '章节1');
    expect(w.info['source.actors'], 'A:episode');
    expect(lib.homeRows().keys.any((k) => k.startsWith('热播剧集 · 中国')), isTrue);
    await lib.chooseMetadata(w, 'B:episode');
    w = lib.agentWorks.single;
    expect(w.info['actors'], '丙');
    expect(lib.search('导演乙').single.id, w.id);
    expect(lib.homeRows().keys.any((k) => k.startsWith('热播剧集')), isFalse);
    await lib.chooseMetadata(w, '');
    expect(lib.agentWorks.single.info['actors'], isNull);
    expect(lib.agentWorks.single.image, isEmpty);
    await lib.chooseMetadata(lib.agentWorks.single, null);
    w = await project([
      _site('A', [1, 2], rankDate: '2024-01-01'),
    ]);
    expect(lib.homeRows().keys.any((k) => k.startsWith('热播剧集')), isFalse);
    await lib.setFavorite(w, true);
    expect(lib.homeRows().keys, contains('为你推荐'));
    await lib.togglePersonalized();
    expect(lib.homeRows().keys, isNot(contains('为你推荐')));
    await lib.switchMember('乙');
    expect(lib.personalized, isTrue);
  });

  test('CMS follow rotation reaches titles beyond the first twenty-four', () async {
    Map<String, Object> entry(String id) => {
      'vod_id': id,
      'vod_name': '剧$id',
      'vod_play_url': '第1集\$https://example.org/$id.mp4',
    };
    const address = 'https://example.org/provide/vod';
    final input = VodSource.parse(
      jsonEncode({
        'list': [for (var i = 1; i <= 27; i++) entry('$i')],
      }),
      address: address,
      id: 'm',
    );
    final raw = jsonDecode(jsonEncode(input)) as Map<String, dynamic>;
    var current = VodSource.fromJson(raw..['searchOnly'] = true);
    current.followed.addAll(current.titles.map((t) => t.id));
    final ids = <String>{};
    for (var round = 0; round < 2; round++) {
      current = await current.refresh(
        read: (uri) async {
          final list = uri.queryParameters['ids']!.split(',');
          expect(list.length, lessThanOrEqualTo(24));
          ids.addAll(list);
          return jsonEncode({'list': list.map(entry).toList()});
        },
      );
      current = VodSource.fromJson(jsonDecode(jsonEncode(current)) as Map<String, dynamic>);
    }
    expect(ids, hasLength(27));
    expect(current.titles, hasLength(27));
  });
}
