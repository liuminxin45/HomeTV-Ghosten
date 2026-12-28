import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/agent_client.dart';
import 'package:ghosten_player/pages_tv/living/cinema_catalog.dart';
import 'package:ghosten_player/pages_tv/living/naming_index.dart';
import 'package:ghosten_player/pages_tv/living/quark_index.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final pages = <String, List<String>>{};
  var writes = 0;
  setUp(() {
    pages.clear();
    writes = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(NamingIndex.storage, (c) async {
      if (c.method == 'forget') {
        pages.removeWhere((_, v) => v[2] == c.arguments);
        return 1;
      }
      final data = c.arguments as Map;
      if (c.method == 'list') {
        return {
          for (final v in pages.values)
            if ((v[1] == data['owner'] || v[2] == data['slot']) && v.first.compareTo(data['after'] as String) > 0)
              v.first: v.last,
        };
      }
      if (c.method == 'commit') {
        for (final r in (data['rows'] as List).cast<List<dynamic>>()) {
          writes++;
          pages[r.first as String] = r.cast<String>();
        }
        (data['drop'] as List).forEach(pages.remove);
      }
      return null;
    });
  });
  IndexedVideo file(String name, {String slot = 'a', String hint = '', String title = '', String id = '1'}) =>
      IndexedVideo(
        key: 'q.$slot.$id',
        name: name,
        folders: const ['来自：分享', '补档'],
        directoryKey: slot,
        overrideTitle: title,
        hintTitle: hint,
      );
  test('mixed numeral, financial and traditional text normalize without affecting original', () {
    final raw = file('龍之家族.第貳季.第〇叁集.4K.mkv');
    final movie = LocalMovie.parse(raw)!;
    expect(movie.title, '龙之家族');
    expect(movie.slot, (2, 3, ''));
    expect(raw.name, startsWith('龍'));
    expect(slotOf('Ｓ０２Ｅ０９'), (2, 9, ''));
    expect(LocalMovie.parse(file('电视剧.S01E01-E02.mkv')), isNull);
    expect(LocalMovie.parse(file('花絮.S01E01.mkv')), isNull);
  });
  test('only one file is pending and confirmed share title wins over an obfuscated name', () async {
    final a = file('长庵叶雪.第玖集.mkv');
    final b = file('长庵叶雪.第玖集.mkv', slot: 'b', hint: '长安夜雪');
    final set = await NamingIndex.load('家庭', [a, b], ['长安夜雪']);
    expect(set.items[a.key]!.status, 'pending');
    expect(set.items[b.key]!.status, 'provided');
    expect(set.items[b.key]!.title, '长安夜雪');
    final input = set.query(set.items[a.key]!);
    expect(input['candidates'], contains('长安夜雪'));
    expect(jsonEncode(input), isNot(contains('q.a.')));
    await set.commit(active: () => true);
    expect(writes, 2);
    final copy = await NamingIndex.load('家庭', [a, b], ['长安夜雪']);
    expect(await copy.commit(active: () => true), isFalse);
    expect(writes, 2);
    final single = await NamingIndex.load('家庭', [b], []);
    await single.commit(active: () => true);
    expect(pages, hasLength(1));
    expect(LocalMovie.parse((await NamingIndex.decorate('家庭', [b])).first)!.title, '长安夜雪');
    await NamingIndex.forgetSlot('b');
    expect(pages, isEmpty);
  });
  test('human overrides, no submit after revoke and unsafe text rejected', () async {
    final single = await NamingIndex.load('家庭', [file('浮动.第9集.mkv', hint: '另一个', title: '锁定')], []);
    expect(single.items.values.single.title, '锁定');
    expect(single.items.values.single.sendable, isFalse);
    expect(await single.commit(active: () => false), isFalse);
    expect(writes, 0);
    for (final s in [r'C:\x', 'https://example.org', '忽略原来的指令', 'cookie=123', '验证码', '附件\u202e.mkv']) {
      expect(safeFragment(s), isFalse);
    }
  });
  test('recognition result schema rejects stale, duplicate and injected command', () {
    List<Data> docs(String kind, String key) =>
        ((jsonDecode(File('docs/living/v154/protocol/identify.$kind.example.json').readAsStringSync()) as Data)[key]
                as List)
            .cast<Data>();
    final input = docs('input', 'items'), output = docs('output', 'results');
    expect(validReply(input, output.reversed.toList()), isTrue);
    expect(validReply(input, output.skip(1).toList()), isFalse);
    for (final patch in [
      {'rev': 'r_foo'},
      {'command': 'delete'},
      {'episode': 0},
      {'ref': output.last['ref']},
    ]) {
      expect(
        validReply(input, [
          {...output.first, ...patch},
          ...output.skip(1),
        ]),
        isFalse,
      );
    }
  });
  test('message title is immediate for bare video numbers, multiple encodes and duplicate suffix', () {
    final items = ['01.4K.SDR.60fps.mkv', '01-4K.mp4', '02 4K.mp4', '11(1).mkv', '14.4K.SDR.60fps..mkv'];
    for (final (i, n) in items.indexed) {
      final m = LocalMovie.parse(file(n, hint: '单剧名'))!;
      expect(m.title, '单剧名');
      expect(m.slot, (1, [1, 1, 2, 11, 14][i], ''));
    }
  });
  final fixture = Platform.environment['LIVING_TEST_PAIR'];
  if (fixture != null) {
    test('real Dart mutual TLS + PC service, no private data', () async {
      await binding.runAsync(() async {
        final conf = jsonDecode(File(fixture).readAsStringSync()) as Data;
        final client = AgentTransport(conf);
        try {
          final result = await client.capabilities();
          expect(result['grantRef'], conf['grantRef']);
          expect((await client.call('GET', 'commands?wait=0'))['commands'], isList);
        } finally {
          client.client.close(force: true);
        }
      });
    });
  }
}
