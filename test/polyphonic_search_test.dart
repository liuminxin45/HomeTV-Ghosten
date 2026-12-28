import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cloud_dav.dart';
import 'package:ghosten_player/pages_tv/living/cloud_library.dart';
import 'package:ghosten_player/pages_tv/living/initials.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/vod_discovery.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Keep the old single-reading keys stable while accepting alternate readings at query time.
const _readings = [
  ('甄嬛传', 'zhc', 'zhz'),
  ('重庆森林', 'zqsl', 'cqsl'),
  ('长安十二时辰', 'zasesc', 'casesc'),
  ('音乐之声', 'ylzs', 'yyzs'),
  ('阿甘正传', 'agzc', 'agzz'),
  ('长乐曲', 'zlq', 'cyq'),
];

VodSource _source() {
  final names = [for (final row in _readings) row.$1, '第七封信', '春秋森林'];
  return VodSource.parse(
    jsonEncode({
      'name': '测试',
      'titles': [
        for (final (i, name) in names.indexed)
          {
            'id': 'movie$i',
            'name': name,
            'url': 'https://media.example.org/$i.mp4',
            if (name == '第七封信') 'aliases': ['重庆往事', '音乐人生'],
          },
      ],
    }),
    address: 'https://media.example.org/list.json',
    id: 'local',
  );
}

void _checkTitles(Iterable<String> Function(String) search) {
  for (final (title, key, alternate) in _readings) {
    expect(search(key), contains(title), reason: key);
    expect(search(alternate), contains(title), reason: alternate);
  }
  expect(search(' C q S L '), unorderedEquals(['重庆森林', '春秋森林']));
  expect(search('ZQSL'), ['重庆森林']);
  expect(search('C Q W S'), ['第七封信']);
  expect(search('yyrs'), ['第七封信']);
  expect(search('fxcq'), isEmpty, reason: 'Do not join the title and its first alias');
  expect(search('wsyy'), isEmpty, reason: 'Do not join two aliases');
  expect(search('cqxl'), isEmpty);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('canonical initials remain stable and each position can have a distinct alternate reading', () {
    for (final (name, primary, alternate) in _readings) {
      expect(titleInitials(name), primary, reason: name);
      expect(matchesInitials(name, primary), isTrue, reason: name);
      expect(matchesInitials(name, alternate), isTrue, reason: name);
    }
    for (final key in ['zlq', 'clq', 'zyq', 'cyq']) {
      expect(matchesInitials('长乐曲', key), isTrue, reason: key);
    }
    expect(matchesInitials('银行行长', 'yhhz'), isTrue);
    expect(matchesInitials('重慶森林', 'CQSL'), isTrue);
    expect(matchesInitials('長安十二時辰', 'casesc'), isTrue);
    expect(matchesInitials('音樂之聲', 'yyzs'), isTrue);
    expect(matchesInitials('甄嬛傳', 'zhz'), isTrue);
  });

  test('continuous matches ignore title separators, retain ASCII and digits and require exact letters', () {
    const title = '《后宫·甄嬛传》 2：IMAX';
    expect(matchesInitials(title, '  Z H z 2 i M '), isTrue);
    expect(matchesInitials(title, 'hc2im'), isTrue);
    for (final query in ['zz2im', 'zhz3im', 'zhzim', 'zhx2im', 'zhz2imaxx']) {
      expect(matchesInitials(title, query), isFalse, reason: query);
    }
  });

  test('MovieIndex matches aliases independently and shared initials never merge distinct films', () {
    final titles = _source().titles;
    final index = MovieIndex(VodBox.merge(titles));
    _checkTitles((query) => index.search(query).map((t) => t.name));
    expect(VodBox.sameWork(titles[1], titles.last), isFalse);
  });

  test('CloudLibrary matches media titles including traditional characters without returning subtitles', () {
    final account = CloudAccount('https://vault.example.org/dav/', 'tester', 'fixture');
    final library = CloudLibrary(account, [
      for (final row in _readings) CloudEntry('电影/${row.$1}.mkv'),
      const CloudEntry('电影/重慶森林.mp4'),
      const CloudEntry('电影/重庆森林.srt'),
      const CloudEntry('电影/重庆森林.png'),
    ]);
    for (final (title, _, key) in _readings) {
      expect(library.search(key).map((e) => e.label), contains('$title.mkv'), reason: key);
    }
    expect(library.search(' C Q s l ').map((e) => e.label), unorderedEquals(['重庆森林.mkv', '重慶森林.mp4']));
    expect(library.search('cqxl'), isEmpty);
  });

  test('LivingLibrary matches persisted titles and aliases after refreshing the unified catalogue', () async {
    const vault = MethodChannel('living/vault');
    final memory = <String, String>{};
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return memory[call.arguments];
      if (call.method == 'write') {
        final args = call.arguments as Map<Object?, Object?>;
        memory[args['key']! as String] = args['value']! as String;
      }
      if (call.method == 'delete') memory.remove(call.arguments);
      return null;
    });
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, null));
    SharedPreferences.setMockInitialValues({});
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    addTearDown(lib.dispose);
    final store = VodLibrary(lib.member)..sources.add(_source());
    await store.saveSources();
    await lib.refreshPublic();
    _checkTitles((query) => lib.search(query).map((w) => w.title));
  });
}
