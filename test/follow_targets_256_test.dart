import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/agent_client.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/naming_index.dart' show Data, tag;
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

Data _show(String name, List<String> labels, {bool ended = false, bool dated = true}) => {
  'id': name,
  'name': name,
  'category': '剧集',
  if (dated) 'year': 2026,
  'completed': ended,
  'description': '只在电视保存的私人简介',
  'episodes': [
    for (final (i, label) in labels.indexed)
      {'name': label, 'url': 'https://video.example.org/private/${name.hashCode}/$i.mp4?token=private-token'},
  ],
};

VodSource _feed(String id, List<Data> items, {Set<String> played = const {}}) {
  final feed = VodSource.parse(
    jsonEncode({'name': '本地来源$id', 'titles': items}),
    id: id,
    address: 'https://video.example.org/$id/list.json',
  );
  for (final title in feed.titles.where((t) => played.contains(t.name))) {
    title.episodes.first
      ..position = 12345
      ..duration = 67890;
    title.updatedAt = 1700000000000;
  }
  return feed;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('living/vault');
  late LivingLibrary lib;
  late VodLibrary store;
  setUp(() async {
    final memory = <String, String>{};
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'read') return memory[call.arguments];
      if (call.method == 'delete') memory.remove(call.arguments);
      if (call.method == 'write') {
        final args = call.arguments as Map;
        memory[args['key'] as String] = args['value'] as String;
      }
      return null;
    });
    SharedPreferences.setMockInitialValues({});
    lib = LivingLibrary(await SharedPreferences.getInstance());
    store = VodLibrary(lib.member);
  });
  tearDown(() {
    lib.dispose();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  Future<void> load(List<VodSource> feeds) async {
    await store.replaceAll(feeds);
    await lib.refreshPublic();
  }

  Work work(String name) => lib.agentWorks.singleWhere((w) => w.displayTitle == name);
  String reference(Work w) => 'w_${tag(['test-grant', lib.member, w.id]).substring(0, 32)}';
  List<Data> targets([String scope = 'follow']) => followTargets(lib, scope, reference);
  const first = ['第 1 集', '第 2 集'];
  test('3.11 missing episodes across a season, in-flight and removed excluded', () async {
    await load([
      _feed('A', [
        _show('月下长街', [
          for (int i = 1; i <= 18; i++)
            if (i != 9 && i != 17) '第 $i 集',
        ]),
      ]),
    ]);
    final w = work('月下长街');
    await lib.setFollowing(w, true);
    w.info['episodeTotal'] = '24';
    w.info['episodeUpdated'] = '20';
    List<int> plan({bool whole = false}) =>
        followTargets(
          lib,
          'follow',
          reference,
          expanded: true,
          excluded: (_, s, n) => n == 17,
          fillSeason: (_, s) => whole,
        ).map((t) => t['episode'] as int).toList();
    expect(plan(), unorderedEquals([9, 19, 20]));
    expect(
      plan(whole: true),
      unorderedEquals([
        for (var i = 1; i <= 20; i++)
          if (i != 17) i,
      ]),
    );
    w.info.remove('episodeUpdated');
    expect(plan(), unorderedEquals([9, 19]));
    expect(targets().length, 2);
  });

  test('3.11 large gap lists are bounded and rotate fairly', () async {
    await load([
      _feed('A', [
        _show('月下长街', ['第 1 集', '第 97 集']),
        _show('星辰', ['第 1 集', '第 3 集']),
      ]),
    ]);
    for (final name in ['月下长街', '星辰']) {
      await lib.setFollowing(work(name), true);
    }
    List<Data> holes(int i) => followTargets(lib, 'follow', reference, expanded: true, cycle: i);
    final v = holes(0), later = holes(1);
    expect(v.map((e) => e['title']).toSet().length, 2);
    expect(v.length, lessThanOrEqualTo(22));
    expect(later.map((e) => e['episode']).toSet().difference(v.map((e) => e['episode']).toSet()), isNotEmpty);
    expect(jsonEncode(v), isNot(contains('https')));
  });

  test('a gap does not block the newest episode and a mirror retires the pending request', () async {
    final feed = _feed(
      'A',
      [
        _show('月下长街', ['第 1 集', '第 3 集', '花絮']),
      ],
      played: {'月下长街'},
    );
    await load([feed]);
    final show = work('月下长街');
    await lib.setFollowing(show, true);
    expect(targets().map((r) => r['episode']), [4, 2]);
    final gap = targets().last;
    expect(gap, {'ref': reference(show), 'title': '月下长街', 'year': 2026, 'season': 1, 'episode': 2, 'kind': 'follow'});
    expect(jsonEncode(gap), isNot(matches(RegExp(r'private|https|token|12345|67890|花絮|本地来源|私人简介|家庭'))));
    final queued = {...gap, 'save': true, 'id': 'job-a'};
    expect(sameFollowTarget(queued, gap), isTrue);
    for (final field in gap.keys) {
      expect(sameFollowTarget({...queued, field: null}, gap), isFalse, reason: field);
    }
    await load([
      feed,
      _feed('B', [
        _show('月下长街', ['第 2 集', '第 3 集']),
      ]),
    ]);
    final next = targets().single;
    expect(next['episode'], 4);
    expect(next['kind'], 'follow');
    expect(sameFollowTarget(queued, next), isFalse);
  });

  test('published episode 17 takes priority while unavailable 3 remains a separate task', () async {
    await load([
      _feed('A', [
        _show('海风入夜', [
          for (var i = 1; i <= 14; i++)
            if (i != 3) '第 $i 集',
        ]),
      ]),
    ]);
    final w = work('海风入夜');
    await lib.setFollowing(w, true);
    w.info['episodeUpdated'] = '17';
    w.info['episodeTotal'] = '24';
    expect(targets().map((r) => r['episode']), [17, 3]);
    expect(targets().map((r) => r['ref']).toSet(), {reference(w)});
    w.info.remove('episodeUpdated');
    expect(targets().map((r) => r['episode']), [15, 3]);
    w.info['episodeTotal'] = '14';
    expect(targets().single['episode'], 3);
  });

  test('target classes never promote a recent play or a saved title to explicit follow', () async {
    await load([
      _feed(
        'A',
        [
          _show('北城日记', first),
          _show('南山晴雪', first),
          _show('长夜来信', first),
          _show('旧日相逢', first),
          _show('白云深处', first, dated: false),
        ],
        played: {'北城日记', '南山晴雪', '旧日相逢', '白云深处'},
      ),
    ]);
    await lib.setFollowing(work('北城日记'), true);
    await lib.setFavorite(work('长夜来信'), true);
    // Supply linked catalogue facts after projection, never provider file counts.
    for (final name in ['南山晴雪', '长夜来信', '白云深处']) {
      work(name).info['episodeTotal'] = '8';
    }
    Map<String, String> kinds(String scope) => {
      for (final row in targets(scope)) row['title'] as String: row['kind'] as String,
    };
    const visible = {'北城日记': 'follow', '南山晴雪': 'recent'};
    // Default policy may inspect a recent show's candidates, but it must
    // keep kind=recent so the write gate can decline an automatic save.
    expect(kinds('follow'), visible);
    expect(kinds('recent'), visible);
    expect(kinds('library'), {...visible, '长夜来信': 'library'});
    expect(kinds('invalid'), isEmpty);
    final old = targets().firstWhere((row) => row['title'] == '南山晴雪');
    await lib.setFollowing(work('南山晴雪'), true);
    final changed = targets().firstWhere((row) => row['title'] == '南山晴雪');
    expect(changed['kind'], 'follow');
    expect(sameFollowTarget(old, changed), isFalse);
    await lib.setHidden(work('北城日记'), true);
    expect(kinds('library'), isNot(contains('北城日记')));
    await lib.switchMember('儿童');
    for (final scope in ['follow', 'recent', 'library']) {
      expect(followTargets(lib, scope, (_) => fail('child must not create work references')), isEmpty);
    }
  });

  test('complete, unnumbered and sensitive titles are skipped, but ended shows may have gaps', () async {
    await load([
      _feed('A', [
        _show('一城风雨', first, ended: true),
        _show('夜雨归舟', first),
        _show('群山万里', ['第 1 集', '第 3 集'], ended: true),
        _show('远山之下', ['预告片', '幕后花絮']),
        _show('家庭录像', first),
        _show('临时剧目.mkv', first),
      ]),
    ]);
    for (final item in lib.agentWorks) {
      await lib.setFollowing(item, true);
    }
    work('夜雨归舟').info['episodeTotal'] = '2';
    final requested = <String>[];
    final row =
        followTargets(lib, 'library', (w) {
          requested.add(w.displayTitle);
          return reference(w);
        }).single;
    expect(requested, ['群山万里']);
    expect(row['episode'], 2);
  });

  test('a verified season boundary includes missing tails and never requests a phantom finale', () async {
    await load([
      _feed('A', [
        _show('无声雪原', ['第 1 季 第 1 集', '第 2 季 第 1 集', '第 2 季 第 2 集'], ended: true),
      ]),
    ]);
    final show = work('无声雪原');
    await lib.setFollowing(show, true);
    show.info['seasonSizes'] = '2,2';
    expect(targets().single, {
      'ref': reference(show),
      'title': '无声雪原',
      'year': 2026,
      'season': 1,
      'episode': 2,
      'kind': 'follow',
    });
    show.info['seasonSizes'] = '1,2';
    expect(targets(), isEmpty);
  });
}
