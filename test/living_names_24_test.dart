import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/agent_client.dart';
import 'package:ghosten_player/pages_tv/living/cinema_catalog.dart';
import 'package:ghosten_player/pages_tv/living/media_text.dart';
import 'package:ghosten_player/pages_tv/living/naming_index.dart';
import 'package:ghosten_player/pages_tv/living/quark_index.dart';

IndexedVideo sample(
  String id,
  String text, {
  String folder = '补档',
  String title = '',
  String supplied = '',
  String slot = 'a',
}) => IndexedVideo(
  key: 'q.$slot.$id',
  name: '$text.mkv',
  folders: ['来自：分享', folder],
  directoryKey: 'root',
  overrideTitle: title,
  hintTitle: supplied,
);

Data answer(NameItem e, String name, {String status = 'review', int? year}) => {
  'ref': e.ref,
  'rev': e.rev,
  'status': status,
  'title': name,
  'kind': 'episode',
  'year': year,
  'episode': e.marker,
  'season': e.explicitSeason ?? 1,
  'edition': null,
  'evidence': <String>['name', 'episode_mark', 'glyph'],
  'alternatives': <String>[],
};

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final pages = <String, String>{};
  setUp(() {
    pages.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(NamingIndex.storage, (c) async {
      final args = c.arguments as Map;
      if (c.method == 'list') {
        return {
          for (final r in pages.entries)
            if (r.key.compareTo(args['after'] as String) > 0) r.key: r.value,
        };
      }
      (args['drop'] as List).forEach(pages.remove);
      for (final r in (args['rows'] as List).cast<List<dynamic>>()) {
        pages[r[0] as String] = r[3] as String;
      }
      return null;
    });
  });
  tearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(NamingIndex.storage, null));

  test('reclassify only obsolete extras and keep their actual season and episode', () async {
    final files = [
      sample('1', 'Game of Thrones.1080p.S02E04-1080P', folder: '第1-8季'),
      sample('2', 'House of the Dragon.WEB-DL.S03E02 - 2160P', folder: '全集（含番外）'),
      sample('3', '权力的游戏 S08E06-4K', folder: '第1-8季+花絮'),
      sample('4', '权力的游戏 S08E06-07', folder: '第1-8季+花絮'),
      sample('5', '权力的游戏 S08E06-4K', folder: '花絮'),
      sample('7', '先导篇'),
      sample('6', '未知内容'),
    ];
    final old = await NamingIndex.load('家庭', files, []);
    for (final e in old.items.values) {
      e.change({
        'policy': 3,
        'status':
            e == old.items.values.last
                ? 'review'
                : e.file.name.contains('先导篇')
                ? 'local'
                : 'extra',
        'title': null,
      });
    }
    final untouched = old.items.values.last.rev;
    await old.commit(active: () => true);
    final idx = await NamingIndex.load('家庭', files, []);
    final rows = idx.items.values.toList();
    expect(rows.take(3).map((e) => e.title), ['权力的游戏', '龙之家族', '权力的游戏']);
    expect(rows.take(3).map((e) => e.marker), [4, 2, 6]);
    expect(rows.take(3).map((e) => LocalMovie.parse(e.file)?.slot), [(2, 4, ''), (3, 2, ''), (8, 6, '')]);
    expect(rows.take(3).every((e) => e.canLookupTitle(e.title!)), isTrue);
    expect(rows.skip(3).take(3).every((e) => e.status == 'extra' && !e.sendable), isTrue);
    expect(rows.last.rev, untouched);
    await idx.commit(active: () => true);
    final again = await NamingIndex.load('家庭', files, []);
    expect(await again.commit(active: () => true), isFalse);
  });
  test('technical suffixes differ from real multi-episodes, specials and dedicated bonus folders', () {
    for (final suffix in ['1080P', ' 1080i', '720p', '4k', '10bit', '1920x1080', '60fps']) {
      expect(specialMedia.hasMatch('S01E01-$suffix'), isFalse, reason: suffix);
    }
    for (final label in ['S01E01-E02', 'S01E01- 02', '第01集-第2集', 'S00E03', 'S01E00', '先导篇', '特典', 'S01E01.花絮']) {
      expect(specialMedia.hasMatch(label), isTrue, reason: label);
      expect(specialMediaReason(label, ['全集+花絮']), isNotNull, reason: label);
    }
    expect(specialMedia.hasMatch('S01E01 - 1. Winter'), isFalse);
    expect(specialMedia.hasMatch('S01E01 - 2. Winter'), isTrue);
    expect(specialMedia.hasMatch('S01E01 - 1. 2'), isTrue);
    expect(specialMediaReason('S01E01', ['全集+花絮', '花絮']), 'folder_extra');
    expect(specialMediaReason('S01E01', ['第1-8季', '幕後特典']), 'folder_extra');
    expect(specialMediaReason('S01E01', ['第1-8季', 'S00']), 'folder_zero');
    expect(specialMediaReason('S01E01', ['第1-8季', 'E01-E08']), isNull);
  });
  test('policy 5 reevaluates range exclusions without guessing a second episode from a suffix', () async {
    final suffixes = [
      '01',
      '1',
      '01.标题',
      'E01',
      'S02E01',
      '2024-08-12',
      '2023',
      '720',
      '8bit',
      '5.1',
      '01AF4CC',
      '2b0',
      '10版',
      '2.0',
      '2K',
      '3D',
      '1080p',
      '2367290481',
    ];
    final files = [for (final (i, suffix) in suffixes.indexed) sample('id$i', 'Game of Thrones.1080p.S02E01-$suffix')];
    final old = await NamingIndex.load('家庭', files, []);
    for (final e in old.items.values) {
      e.change({'policy': 4, 'status': 'extra', 'title': null});
    }
    await old.commit(active: () => true);
    final idx = await NamingIndex.load('家庭', files, []);
    for (final (i, e) in idx.items.values.indexed) {
      expect(e.title, '权力的游戏', reason: suffixes[i]);
      expect(e.marker, 1, reason: suffixes[i]);
      expect(e.data['season'], 2);
    }
    expect(specialMedia.hasMatch('HEVC.RELEASE01-02.S02E01'), isFalse);
    for (final v in ['E01-02', 'S02E01-S03E01', 'S01E02-E03', 'S01E02-03.1080P', '第2集-第3集', '第2-3集']) {
      expect(specialMedia.hasMatch(v), isTrue, reason: v);
    }
  });
  test('old aliases recover locally, keep concrete marks after encoding tags, never infer missing slots', () async {
    final files = [
      sample('1', 'Game of Thrones.1080p.S02E04.WEB-DL'),
      sample('2', 'House of the Dragon.WEB-DL.S03E02.2160p'),
      sample('3', '01', folder: '聰-C-明|#鎮'),
      sample('4', 'Bloody Smart S01E02'),
      sample('5', 'Game of Thrones.1080p'),
    ];
    final old = await NamingIndex.load('家庭', files, []);
    for (final e in old.items.values) {
      e.change({'policy': 2, 'status': 'review', 'title': '原始线索'});
    }
    await old.commit(active: () => true);
    final idx = await NamingIndex.load('家庭', files, []);
    final rows = idx.items.values.toList();
    expect(rows.take(4).map((e) => e.title), ['权力的游戏', '龙之家族', '聪明镇', '聪明镇']);
    expect(rows.take(4).map((e) => e.marker), [4, 2, 1, 2]);
    expect(rows.take(4).every((e) => e.canLookupTitle(e.title!)), isTrue);
    expect(rows.first.hint, 'Game of Thrones S02E04');
    expect(rows.first.data['season'], 2);
    expect(rows[1].data['season'], 3);
    expect(rows.last.marker, isNull);
    expect(rows.last.canLookupTitle('权力的游戏'), isFalse);
    final input = jsonEncode(idx.query(rows[2]));
    expect(input, isNot(contains('#')));
    expect(input, isNot(contains('|')));
    expect(input, contains('聪明镇'));
    expect(files[2].folders.last, '聰-C-明|#鎮');
  });
  test('privacy and editorial boundaries survive title normalization', () {
    NameItem parse(String title) => NameItem.parse(sample('1', title), null);
    for (final raw in [
      'https://test.invalid/聰-C-明|#鎮',
      '隐|瞒之事#token=123',
      '聰|明鎮 手机号13800000000',
      '片名.1080p.S01E02-E03',
      '片名.4K.花絮',
      '片名.S01E01.S01E02',
    ]) {
      expect(parse(raw).sendable, isFalse, reason: raw);
    }
    final raw = parse('隐|#瞒之事');
    expect(raw.hint, '隐瞒之事');
    final local = parse('未知影片 S02E01');
    expect(local.canLookupTitle('未知影片'), isFalse);
    expect(local.canLookupTitle('金粉世家'), isFalse);
    final verified = parse('金粉世家 (2003) S01E01');
    expect(verified.canLookupTitle('金粉世家'), isTrue);
    final shared = NameItem.parse(sample('2', '01', supplied: '我的剧名'), null);
    expect(shared.canLookupTitle('我的剧名'), isTrue);
    expect(shared.canLookupTitle('另一剧名'), isFalse);
    final locked = NameItem.parse(sample('3', '01', title: '固定名称'), null);
    expect(locked.display['locked'], isTrue);
    expect(locked.sendable, isFalse);
  });
  test('corroborated equal-title reply upgrades confirmation only', () async {
    final files = [sample('1', '长安夜雪.S01E01'), sample('2', '长安夜雪.S01E02')];
    final idx = await NamingIndex.load('家庭', files, []);
    final e = idx.items.values.first;
    expect(e.canLookupTitle('长安夜雪'), isFalse);
    e.change({
      'status': 'queued',
      'candidates': ['长安夜雪'],
    });
    final response = answer(e, '长安夜雪', status: 'suggest');
    expect(validReply([idx.query(e)], [response]), isTrue);
    expect(idx.applyVerified({e: response}, autoApply: true, history: {}, now: 30), 0);
    expect(e.status, 'local');
    expect(e.canLookupTitle('长安夜雪'), isTrue);
    expect(e.canLookupTitle('未知影片'), isFalse);
    await idx.commit(active: () => true);
    final restored = await NamingIndex.load('家庭', files, []);
    expect(restored.items.values.first.canLookupTitle('长安夜雪'), isTrue);
  });
  test('AI proposes a new title for two samples, each remaining episode keeps its original number', () async {
    final files = [
      for (final i in [1, 2, 4, 5, 15, 17, 18]) sample('$i', '长安Y雪.S01E$i'),
    ];
    final idx = await NamingIndex.load('家庭', files, []);
    final siblings = <NameItem>[];
    final probes = NameRetry.select(idx.items.values, {'remaining': 1}, 0, siblings: siblings);
    expect(probes, hasLength(2));
    expect(siblings, hasLength(5));
    final replies = {for (final e in probes) e: answer(e, '长安夜雪')};
    expect(validReply(probes.map(idx.query).toList(), replies.values.toList()), isTrue);
    idx.items.values.forEach(NameRetry.queued);
    final history = <String, dynamic>{};
    expect(idx.applyVerified(replies, autoApply: true, history: history, now: 30, siblings: siblings), 7);
    expect(history, hasLength(7));
    expect(idx.items.values.map((e) => e.title), everyElement('长安夜雪'));
    expect(idx.items.values.map((e) => e.data['episode']), [1, 2, 4, 5, 15, 17, 18]);
    expect(idx.items.values.every((e) => e.canLookupTitle('长安夜雪')), isTrue);
  });
  test('repeated hints without markers never receive invented positions or duplicate model jobs', () async {
    final files = [for (int i = 0; i < 20; i++) sample('$i', 'Game of Thrones.1080p.HD$i')];
    final idx = await NamingIndex.load('家庭', files, []);
    for (final e in idx.items.values) {
      e.change({'status': 'pending'});
    }
    final siblings = <NameItem>[];
    final probes = NameRetry.select(idx.items.values, {'remaining': 1}, 0, siblings: siblings);
    expect(probes, hasLength(1));
    expect(siblings, hasLength(19));
    final first = probes.first;
    final reply = answer(first, '权力的游戏');
    reply['season'] = null;
    expect(validReply([idx.query(first)], [reply]), isTrue);
    idx.items.values.forEach(NameRetry.queued);
    expect(idx.applyVerified({first: reply}, autoApply: true, history: {}, now: 100, siblings: siblings), 0);
    expect(idx.items.values.map((e) => e.status), everyElement('review'));
    expect(idx.items.values.every((e) => e.data['episode'] == 0), isTrue);
  });
  test('conflicts do not propagate to siblings, other seasons or accounts', () async {
    final files = [
      for (int i = 1; i <= 4; i++) sample('$i', '长安Y雪.S01E$i'),
      sample('a', '长安Y雪.S02E01'),
      sample('b', '长安Y雪.S01E04', slot: 'b'),
    ];
    final idx = await NamingIndex.load('家庭', files, []);
    final siblings = <NameItem>[];
    final probes = NameRetry.select(idx.items.values, {'remaining': 1}, 0, siblings: siblings);
    expect(probes, hasLength(4));
    expect(siblings, hasLength(2));
    final replies = {for (final e in probes) e: answer(e, '长安夜雪')};
    replies[probes[1]]!['alternatives'] = ['其他'];
    idx.items.values.forEach(NameRetry.queued);
    expect(idx.applyVerified(replies, autoApply: true, history: {}, now: 30, siblings: siblings), 0);
    expect(siblings.map((e) => e.status), everyElement('review'));
    expect(siblings.any((e) => e.title == '长安夜雪'), isFalse);
  });
  test('only new neighbor evidence advances reviews, user reversion and unrelated files stay idle', () async {
    final files = [sample('1', '长安Y雪.S01E01'), sample('2', '长安Y雪.S01E02')];
    final idx = await NamingIndex.load('家庭', files, []);
    idx.items.values.first.change({'status': 'review'});
    idx.items.values.last.change({'status': 'review', 'reverted': true});
    await idx.commit(active: () => true);
    files.add(sample('3', '长安Y雪.S01E03', folder: '其他目录'));
    final unchanged = await NamingIndex.load('家庭', files, []);
    expect(unchanged.items.values.first.status, 'review');
    files.add(sample('4', '长安Y雪.S01E04'));
    final changed = await NamingIndex.load('家庭', files, []);
    expect(changed.items.values.first.status, 'pending');
    expect(changed.items.values.elementAt(1).status, 'review');
    changed.items.values.first.change({'status': 'unknown'});
    await changed.commit(active: () => true);
    final finalIndex = await NamingIndex.load('家庭', files, []);
    expect(finalIndex.items.values.first.status, 'unknown');
    expect(await finalIndex.commit(active: () => true), isFalse);
  });
}
