import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/vod.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

VodSource series(String id, int count, {String? title}) => VodSource.parse(
  jsonEncode({
    'name': '影院 $id',
    'titles': [
      {
        'id': 'show',
        'name': title ?? '星河',
        'year': 2026,
        'episodes': [
          for (var i = 1; i <= count; i++)
            {
              'name': '第 $i 集',
              'url': 'https://media.example.org/$id/$i.mp4',
              'alternatives': [
                {'name': '高清', 'url': 'https://media.example.org/$id/$i.hd.mp4'},
              ],
            },
        ],
      },
    ],
  }),
  address: 'https://example.org/$id.json',
  id: id,
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const vault = MethodChannel('living/vault');
  final memory = <String, String>{};
  late VodLibrary lib;
  setUp(() {
    memory.clear();
    SharedPreferences.setMockInitialValues({});
    lib = VodLibrary('家庭');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return memory[call.arguments];
      if (call.method == 'delete') {
        memory.remove(call.arguments);
      } else {
        final args = call.arguments as Map<Object?, Object?>;
        memory[args['key']! as String] = args['value']! as String;
      }
      return null;
    });
  });
  tearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, null));
  test('refresh preserves last episode, pinned source and discovers unwatched updates', () async {
    final original = series('A', 2);
    lib.sources.addAll([original, series('B', 2, title: '星光')]);
    original.titles.first
      ..toggleFavorite()
      ..last = 1;
    original.titles.first.episodes[1]
      ..position = 29000
      ..duration = 120000
      ..route = 1
      ..pinned = true;
    final batch = await lib.checked(
      fetch: (site) async {
        if (site.id == 'B') throw const FormatException('no response');
        return series(site.id, 4)..restore(site);
      },
    );
    expect([batch.updated, batch.failed], [1, 1]);
    await lib.replaceAll(batch.sources);
    await lib.loadSources();
    final item = lib.online.first;
    expect(item.newCount, 2);
    expect(item.last, 1);
    expect(item.episodes[1].pinned, isTrue);
    expect(item.episodes[1].position, 29000);
    expect(lib.online.last.name, '星光');
    final view = LivingLibrary(await SharedPreferences.getInstance());
    await view.refreshPublic();
    expect(view.favorites.single.caption, '更新 2 集');
    await view.switchMember('儿童');
    expect(view.providers, isEmpty);
    expect(view.favorites, isEmpty);
    view.dispose();
  });
  test('vault backup belongs to a member and restores only missing subscriptions', () async {
    lib.sources.addAll([series('A', 2), series('B', 1)]);
    await lib.backup();
    expect(memory.values.single, isNot(contains('.mp4')));
    await expectLater(VodLibrary('他人').restored(), throwsFormatException);
    lib.sources
      ..removeLast()
      ..add(series('C', 1));
    final result = await lib.restored(
      load: (url) async {
        expect(url, 'https://example.org/B.json');
        return series('B', 2);
      },
    );
    expect(result.sources.map((e) => e.id), ['A', 'C', 'B']);
  });
  test('public projection folds duplicate sources without merging storage records', () async {
    lib.sources.addAll([series('A', 2), series('B', 2)]);
    await lib.saveSources();
    final view = LivingLibrary(await SharedPreferences.getInstance());
    await view.refreshPublic();
    final show = view.search('xh').single;
    expect(show.online!.episodes.first.routes, hasLength(4));
    expect(lib.online, hasLength(2));
    view.dispose();
  });
  testWidgets('TV remote opens source picker, browses feed presets and jumps to episode 31', (tester) async {
    tester.view
      ..physicalSize = const Size(960, 540)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    lib.sources.add(series('A', 32));
    await lib.saveSources();
    await tester.pumpWidget(const MaterialApp(home: VodPage(member: '家庭')));
    await tester.pumpAndSettle();
    Future<void> press(LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      await tester.pumpAndSettle();
    }

    const menu = LogicalKeyboardKey.contextMenu;
    const down = LogicalKeyboardKey.arrowDown;
    const enter = LogicalKeyboardKey.enter;
    await press(menu);
    expect(find.text('TVBox 搜索订阅'), findsOneWidget);
    for (var i = 0; i < 4; i++) {
      await press(down);
    }
    await press(enter);
    expect(find.text('全部订阅'), findsOneWidget);
    expect(find.text('星空影院 · NASA'), findsOneWidget);
    await press(LogicalKeyboardKey.escape);
    await press(LogicalKeyboardKey.arrowRight);
    await press(menu);
    expect(find.text('第 31 至 32 集'), findsOneWidget);
    await press(down);
    await press(enter);
    expect(find.text('第 31 集'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
