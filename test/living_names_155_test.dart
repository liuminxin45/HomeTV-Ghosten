import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/agent_client.dart';
import 'package:ghosten_player/pages_tv/living/cinema_catalog.dart';
import 'package:ghosten_player/pages_tv/living/naming_index.dart';
import 'package:ghosten_player/pages_tv/living/quark_index.dart';

IndexedVideo file(
  String id,
  String name, {
  String folder = '补档',
  String slot = 'a',
  String hint = '',
  String title = '',
  bool bundle = false,
}) => IndexedVideo(
  key: 'q.$slot.$id',
  name: '$name.mkv',
  folders: ['来自：分享', folder],
  directoryKey: 'group',
  overrideTitle: title,
  hintTitle: hint,
  bundle: bundle,
);

Data suggest(
  NameItem e,
  String title,
  int episode, {
  int season = 1,
  String status = 'suggest',
  List<String> clues = const ['name', 'homophone', 'episode_mark'],
}) => {
  'ref': e.ref,
  'rev': e.rev,
  'status': status,
  'title': title,
  'year': null,
  'kind': 'episode',
  'season': season,
  'episode': episode,
  'edition': null,
  'evidence': clues,
  'alternatives': <String>[],
};
int submit(NamingIndex index, Map<NameItem, Data> replies, Data history, {bool auto = true}) {
  expect(validReply(replies.keys.map(index.query).toList(), replies.values.toList()), isTrue);
  for (final e in replies.keys) {
    e.change({'status': 'queued'});
  }
  return index.applyVerified(replies, autoApply: auto, history: history, now: 900);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final pages = <String, List<String>>{};
  setUp(() {
    pages.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(NamingIndex.storage, (c) async {
      final data = c.arguments as Map;
      if (c.method == 'list') {
        return {
          for (final v in pages.values)
            if ((v[1] == data['owner'] || v[2] == data['slot']) && v.first.compareTo(data['after'] as String) > 0)
              v.first: v.last,
        };
      }
      for (final r in (data['rows'] as List).cast<List<dynamic>>()) {
        pages[r.first as String] = r.cast<String>();
      }
      final drop = data['drop'] as List;
      drop.forEach(pages.remove);
      return null;
    });
  });
  test('unique homophone from local catalogue applies a reversible change without touching original file', () async {
    final raw = file('1', '长庵叶雪.第玖集');
    final index = await NamingIndex.load('家庭', [raw], ['长安夜雪']);
    final e = index.items.values.single;
    expect(e.status, 'pending');
    final history = <String, dynamic>{};
    expect(submit(index, {e: suggest(e, '长安夜雪', 9)}, history), 1);
    expect(e.title, '长安夜雪');
    expect(e.status, 'applied');
    expect(history[e.data['batch']], {'op': 'name.propose', 'ref': e.ref, 'rev': e.rev, 'until': 605700});
    await index.commit(active: () => true);
    final display = (await NamingIndex.decorate('家庭', [raw])).single;
    expect(display.name, raw.name);
    expect(LocalMovie.parse(display)!.title, '长安夜雪');
    e.data = {...e.data['before'] as Data, 'rev': opaque('r')};
    await index.commit(active: () => true);
    final restored = (await NamingIndex.load('家庭', [raw], [])).items.values.single;
    expect(restored.status, 'review');
    expect(restored.title, '长庵叶雪');
    expect(restored.data.containsKey('batch'), isFalse);
  });
  test('bracketed episode and folder season resolve adjacent trusted files, not other accounts', () async {
    final raw = file('2', '【02】', folder: '第二季');
    final one = file('1', '长安夜雪.S02E01', folder: '第二季');
    final alien = file('3', '别的剧.S02E03', folder: '第二季', slot: 'b');
    final third = file('4', '其他剧.S01E03', folder: '第一季');
    final index = await NamingIndex.load('家庭', [raw, one, alien, third], []);
    final e = index.items[raw.key]!;
    expect(index.query(e)['neighbors'], ['S2E1']);
    expect(index.query(e)['candidates'], ['长安夜雪']);
    expect(
      submit(index, {
        e: suggest(e, '长安夜雪', 2, season: 2, clues: ['neighbors', 'episode_mark']),
      }, {}),
      1,
    );
    await index.commit(active: () => true);
    final result = LocalMovie.parse((await NamingIndex.decorate('家庭', [raw])).single)!;
    expect(result.title, '长安夜雪');
    expect(result.slot, (2, 2, ''));
  });
  test('new glyph correction requires corroboration from another numbered file in the same leaf', () async {
    final raw = [file('1', '长安Y雪.第1集'), file('2', '长安Y雪.第2集'), file('3', '长安Y雪.第3集', slot: 'b')];
    final index = await NamingIndex.load('家庭', raw, []);
    final items = index.items.values.toList();
    expect(items.every((e) => e.status == 'pending'), isTrue);
    final count = submit(index, {
      for (final (n, e) in items.indexed)
        e: suggest(e, '长安夜雪', n + 1, status: 'review', clues: ['name', 'glyph', 'episode_mark']),
    }, {});
    expect(count, 2);
    expect(items.last.status, 'review');
    expect(items.last.title, isNot('长安夜雪'));
  });
  test('old unresolved rows re-enter pending only once, no new pass for a manual correction', () async {
    final raw = [file('1', '长庵叶雪.第8集'), file('2', '长庵叶雪.第9集'), file('3', '长庵叶雪.第10集')];
    final old = await NamingIndex.load('家庭', raw, ['长安夜雪']);
    for (final (i, e) in old.items.values.indexed) {
      e.data.remove('policy');
      e.change({
        'status': ['review', 'unknown', 'manual'][i],
        if (i == 2) ...{'locked': true, 'title': '人工校正'},
      });
    }
    await old.commit(active: () => true);
    final index = await NamingIndex.load('家庭', raw, ['长安夜雪']);
    expect(index.items.values.map((e) => e.status), ['pending', 'pending', 'manual']);
    expect(index.items.values.last.title, '人工校正');
    final e = index.items.values.first;
    expect(submit(index, {e: suggest(e, '长安夜雪', 8)}, {}, auto: false), 0);
    await index.commit(active: () => true);
    final next = await NamingIndex.load('家庭', raw, ['长安夜雪']);
    expect(next.items.values.first.status, 'review');
    expect(await next.commit(active: () => true), isFalse);
  });
  test('rejects alternatives, conflicts, mismatched numbers, unrelated suggestions, and locked input', () async {
    final raw = [for (int i = 1; i <= 5; i++) file('$i', '长庵叶雪.第$i集')];
    final index = await NamingIndex.load('家庭', raw, ['长安夜雪']);
    final items = index.items.values.toList();
    final replies = {for (final (n, e) in items.indexed) e: suggest(e, '长安夜雪', n + 1, status: 'review')};
    replies[items[0]]!['alternatives'] = ['长安之夜'];
    replies[items[1]]!['evidence'] = ['conflict'];
    replies[items[2]]!['episode'] = 99;
    replies[items[3]]!['title'] = '无关剧';
    replies[items[4]]!['year'] = 2024;
    items[4].data['year'] = '2011';
    expect(submit(index, replies, {}), 0);
    expect(items.every((item) => item.status == 'review'), isTrue);
    expect(NameItem.parse(file('a', '01', title: '人工'), null).sendable, isFalse);
    expect(NameItem.parse(file('b', '第1集', bundle: true), null).sendable, isFalse);
    expect(NameItem.parse(file('c', '01-02', folder: '全季'), null).sendable, isFalse);
    expect(NameItem.parse(file('d', '预告'), null).sendable, isFalse);
    expect(NameItem.parse(file('e', '用户手机号13800000000'), null).sendable, isFalse);
  });
  test('known share title plus consecutive padded suffixes or bracketed numbers stays local', () async {
    final raw = [
      file('1', '含糊-01', hint: '可靠片名', folder: '第二季'),
      file('2', '含糊-02', hint: '可靠片名', folder: '第二季'),
      file('3', '【03】', hint: '可靠片名', folder: '第二季'),
      file('4', '电影-2', hint: '系列电影'),
      file('5', '篇名-720', hint: '清晰度'),
    ];
    final index = await NamingIndex.load('家庭', raw, []);
    expect(index.items.values.map((e) => e.status), everyElement('provided'));
    expect(index.items.values.map((e) => e.data['episode']), [1, 2, 3, 0, 0]);
    expect(index.items.values.map((e) => e.data['season']), [2, 2, 2, 0, 0]);
    expect(index.items.values.take(3).map((e) => e.title), everyElement('可靠片名'));
  });

  test('same-stem serial suffix needs an adjacent episode and an unambiguous result', () async {
    final raw = [file('1', '长安夜雪-01'), file('2', '长安夜雪-02')];
    final index = await NamingIndex.load('家庭', raw, []);
    final items = index.items.values.toList();
    expect(items.every((e) => e.status == 'pending'), isTrue);
    expect(
      submit(index, {
        for (final (i, e) in items.indexed) e: suggest(e, '长安夜雪', i + 1, clues: ['name', 'episode_mark', 'neighbors']),
      }, {}),
      2,
    );
    expect(items.map((e) => e.data['episode']), [1, 2]);
  });
  test('retry is bounded, obeys the server cooldown and never displaces fresh work', () {
    const flags = <String, dynamic>{'remaining': 1};
    NameItem pending(String id) => NameItem.parse(file(id, '长安Y雪.第1集'), null);
    final row = pending('a'), fresh = pending('b');
    NameRetry.queued(row);
    NameRetry.fail(row, 100, retryable: true);
    expect(NameRetry.select([row], flags, 159), isEmpty);
    expect(NameRetry.select([row], {...flags, 'retryAfterSeconds': 4}, 160), isEmpty);
    expect(NameRetry.select([row], {'remaining': 0}, 160), isEmpty);
    expect(NameRetry.select([row, fresh], flags, 160), [fresh, row]);
    NameRetry.queued(row);
    NameRetry.fail(row, 160, retryable: true);
    expect(NameRetry.select([row], flags, 279), isEmpty);
    expect(NameRetry.select([row], flags, 280), [row]);
    NameRetry.queued(row);
    NameRetry.fail(row, 280, retryable: true);
    expect(NameRetry.select([row], flags, 99999), isEmpty);
    expect(row.status, 'failed');
  });
  test('invalid replies, applied, reverted and private rows never automatically retry', () {
    const flags = <String, dynamic>{'remaining': 1};
    final item = NameItem.parse(file('1', '长安Y雪.第1集'), null);
    NameRetry.queued(item);
    NameRetry.fail(item, 100, retryable: false);
    expect(NameRetry.select([item], flags, 99999), isEmpty);
    for (final status in ['applied', 'provided', 'local', 'manual', 'unknown', 'review']) {
      item.change({'status': status, 'retryAt': 100});
      NameRetry.fail(item, 101, retryable: true);
      expect(item.status, status);
      expect(NameRetry.select([item], flags, 99999), isEmpty);
    }
    final unsafe = NameItem.parse(file('2', '手机号13800000000'), null);
    unsafe.change({'status': 'failed', 'retryAt': 100});
    expect(NameRetry.select([unsafe], flags, 99999), isEmpty);
  });
}
