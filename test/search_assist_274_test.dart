import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/agent_search.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/media_search.dart';
import 'package:ghosten_player/pages_tv/living/search.dart';
import 'package:ghosten_player/pages_tv/living/search_provider.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _hint =
    TitleHint.parse({
      'title': '甄嬛传',
      'type': 'series',
      'year': 2011,
      'aliases': ['后宫甄嬛传'],
      'summary': '宫廷剧',
    })!;

class _Adapter implements SearchProvider<VodTitle> {
  _Adapter(this.load);
  final Stream<SearchBatch<VodTitle>> Function(String) load;
  @override
  Stream<SearchBatch<VodTitle>> search(String query, {required int page}) => load(query);
  @override
  void cancel() {}
}

final _sample = VodTitle(
  '甄嬛传',
  [VodEpisode('第1集', 'https://play.example.org/1.m3u8', sourceId: 'test')],
  category: '国产剧',
  id: 'test:one',
  year: '2011',
  origins: {'test': 'test:one'},
);

Future<LivingLibrary> _mount(
  WidgetTester t,
  Future<List<TitleHint>> Function(String, String, bool Function()) lookup, {
  bool pair = true,
  bool online = true,
  String profile = '家庭',
  Stream<SearchBatch<VodTitle>> Function(String)? adapter,
  ValueChanged<Work>? open,
}) async {
  t.view.physicalSize = const Size(960, 540);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  SharedPreferences.setMockInitialValues({'living.profile': profile});
  final lib = LivingLibrary(await SharedPreferences.getInstance());
  addTearDown(lib.dispose);
  if (!online) await lib.toggleNetwork();
  final engine = MediaSearch(
    movies: (data, owner, active, stage) => lookup(data['query'] as String, owner, active),
    paired: (_) async => pair,
    providers: [if (adapter != null) () => _Adapter(adapter)],
  );
  await t.pumpWidget(
    MaterialApp(
      home: ListenableBuilder(
        listenable: lib,
        builder: (_, _) => SearchPage(library: lib, engine: engine, onOpen: open ?? (_) {}),
      ),
    ),
  );
  await t.pumpAndSettle();
  await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
  await t.sendKeyEvent(LogicalKeyboardKey.keyH);
  await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
  await t.pumpAndSettle();
  return lib;
}

Future<void> _submit(WidgetTester t) async {
  await t.sendKeyEvent(LogicalKeyboardKey.browserSearch);
  await t.pump();
  await t.pump(const Duration(milliseconds: 30));
}

void main() {
  test('suggestions are private to the current grant, expire, and evict least recently used', () {
    var now = DateTime(2026, 12, 23);
    final cache = TitleHintCache(now: () => now);
    cache.put('a', '1', 'zhz', [_hint]);
    expect(cache.get('a', '1', ' ZHZ ')!.single.title, '甄嬛传');
    expect(cache.get('b', '1', 'zhz'), isNull);
    cache.put('b', '1', 'zhz', [_hint]);
    expect(cache.get('b', '2', 'zhz'), isNull);
    cache.put('b', '2', 'none', []);
    expect(cache.get('b', '2', 'none'), isNull);
    for (int i = 0; i < TitleHintCache.capacity; i++) {
      cache.put('b', '2', 'q$i', [_hint]);
    }
    expect(cache.get('b', '2', 'q0'), isNotNull);
    cache.put('b', '2', 'last', [_hint]);
    expect(cache.get('b', '2', 'q1'), isNull);
    now = now.add(const Duration(minutes: 30));
    expect(cache.get('b', '2', 'q0'), isNull);
  });

  testWidgets('empty completed submit alone starts one inline assist and never loops on empty alias search', (t) async {
    final lookups = <String>[], words = <String>[];
    final answer = Completer<List<TitleHint>>();
    await _mount(
      t,
      (q, _, _) {
        lookups.add(q);
        return answer.future;
      },
      adapter: (q) async* {
        words.add(q);
        yield const SearchBatch([]);
      },
    );
    expect(lookups, isEmpty);
    await _submit(t);
    await t.pumpAndSettle();
    expect(lookups, ['ZHZ']);
    expect(find.byType(Dialog), findsNothing);
    expect(find.textContaining('正在找片'), findsOneWidget);
    expect(find.textContaining('1 到 2 分钟'), findsOneWidget);
    await _submit(t);
    expect(lookups, ['ZHZ']);
    answer.complete([_hint]);
    await t.pumpAndSettle();
    expect(find.text('查找片名'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    expect(words, unorderedEquals(['ZHZ', '甄嬛传', '后宫甄嬛传']));
    expect(lookups, ['ZHZ']);
    expect(find.text('查找片名'), findsNothing);
    expect(find.text('没有匹配的作品'), findsOneWidget);
  });

  testWidgets('the first empty batch cannot trigger AI and a later valid station wins', (t) async {
    final stream = StreamController<SearchBatch<VodTitle>>();
    var calls = 0;
    await _mount(t, (q, _, _) async {
      calls++;
      return [];
    }, adapter: (_) => stream.stream);
    await _submit(t);
    stream.add(const SearchBatch([], total: 2));
    await t.pump(const Duration(milliseconds: 400));
    expect(calls, 0);
    stream.add(SearchBatch([_sample], completed: 2, total: 2));
    await t.pump();
    await stream.close();
    await t.pumpAndSettle();
    expect(calls, 0);
    expect(find.text('甄嬛传'), findsWidgets);
  });

  testWidgets('offline providers and disabled scopes do not send search text', (t) async {
    var calls = 0;
    Future<List<TitleHint>> lookup(String q, String owner, bool Function() active) async {
      calls++;
      return [];
    }

    for (final mode in ['unpaired', 'offline', 'kids', 'down']) {
      await _mount(
        t,
        lookup,
        online: mode != 'offline',
        pair: mode != 'unpaired',
        profile: mode == 'kids' ? '儿童' : '家庭',
        adapter: (_) async* {
          yield SearchBatch(const [], failed: mode == 'down' ? 1 : 0);
        },
      );
      await _submit(t);
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox.shrink());
      expect(calls, 0, reason: mode);
    }
  });

  testWidgets('an inline request can be cancelled, retried and invalidated by editing', (t) async {
    final pending = Completer<List<TitleHint>>();
    final attempts = <bool Function()>[];
    await _mount(t, (q, _, valid) {
      attempts.add(valid);
      return pending.future;
    });
    await _submit(t);
    expect(attempts.single(), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(attempts.single(), isFalse);
    expect(find.text('ZHZ'), findsOneWidget);
    await _submit(t);
    expect(attempts.last(), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.keyA);
    pending.complete([_hint]);
    await t.pumpAndSettle();
    expect(attempts.last(), isFalse);
    expect(find.text('ZHZA'), findsOneWidget);
    expect(find.text('查找片名'), findsNothing);
  });

  testWidgets('browsing while waiting does not lose focus when a name arrives', (t) async {
    final pending = Completer<List<TitleHint>>();
    await _mount(t, (q, _, _) => pending.future);
    await _submit(t);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    pending.complete([_hint]);
    await t.pumpAndSettle();
    expect(find.text('查找片名'), findsNothing);
    expect(find.textContaining('AI 已找到片名'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    expect(find.text('ZHZA'), findsOneWidget);
  });

  testWidgets('holding search keeps cards usable and opening one invalidates the pending AI lookup', (t) async {
    final pending = Completer<List<TitleHint>>();
    final opened = <Work>[];
    final attempts = <bool Function()>[];
    await _mount(
      t,
      (q, _, active) {
        attempts.add(active);
        return pending.future;
      },
      adapter: (_) async* {
        yield SearchBatch([_sample]);
      },
      open: opened.add,
    );
    await _submit(t);
    await t.pumpAndSettle();
    expect(attempts, isEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    for (var i = 0; i < 7; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    }
    for (var i = 0; i < 2; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    }
    await t.sendKeyDownEvent(LogicalKeyboardKey.select);
    await t.pump(const Duration(milliseconds: 740));
    await t.sendKeyUpEvent(LogicalKeyboardKey.select);
    await t.pump();
    expect(attempts.single(), isTrue);
    expect(find.textContaining('AI 查名中'), findsOneWidget);
    expect(find.text('甄嬛传'), findsWidgets);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pump();
    expect(opened.single.displayTitle, '甄嬛传');
    expect(attempts.single(), isFalse);
    pending.complete([_hint]);
    await t.pumpAndSettle();
    expect(find.text('查找片名'), findsNothing);
  });

  testWidgets('switching profiles invalidates pending suggestions and clears the previous query', (t) async {
    final pending = Completer<List<TitleHint>>();
    late bool Function() valid;
    final lib = await _mount(t, (q, _, active) {
      valid = active;
      return pending.future;
    });
    await _submit(t);
    expect(valid(), isTrue);
    await lib.switchMember('儿童');
    await t.pump();
    pending.complete([_hint]);
    await t.pumpAndSettle();
    expect(valid(), isFalse);
    expect(find.text('查找片名'), findsNothing);
    expect(find.text('ZHZ'), findsNothing);
  });

  testWidgets('network revocation drops the request and its late answer', (t) async {
    final pending = Completer<List<TitleHint>>();
    late bool Function() valid;
    final lib = await _mount(t, (q, _, active) {
      valid = active;
      return pending.future;
    });
    await _submit(t);
    expect(valid(), isTrue);
    await lib.toggleNetwork();
    await t.pump();
    expect(valid(), isFalse);
    pending.complete([_hint]);
    await t.pumpAndSettle();
    expect(find.textContaining('AI 正在'), findsNothing);
    expect(find.text('查找片名'), findsNothing);
  });

  testWidgets('a paired PC whose search expired is reachable and offers retry instead of connection help', (t) async {
    final calls = <String>[];
    await _mount(
      t,
      (q, _, active) => pollTitles(q, active, (path, body) async {
        calls.add(path);
        return {
          'id': 's_0123456789abcdef0123456789abcdef',
          'status': path == 'search' ? 'pending' : 'failed',
          'items': [],
        };
      }, interval: Duration.zero),
    );
    await _submit(t);
    await t.pumpAndSettle();
    expect(calls, ['search', 'search/poll']);
    expect(find.textContaining('AI 没能查完'), findsOneWidget);
    expect(find.textContaining('检查家庭电脑'), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.backspace);
    await t.pumpAndSettle();
    expect(find.textContaining('AI 没能查完'), findsNothing);
  });

  testWidgets('a disconnected agent offers connection help without losing the query', (t) async {
    await _mount(t, (q, _, _) async => throw const FormatException());
    await _submit(t);
    await t.pumpAndSettle();
    expect(find.textContaining('检查家庭电脑'), findsOneWidget);
    expect(find.text('ZHZ'), findsOneWidget);
  });

  testWidgets('timeout has a finite retry message and leaves the keyboard usable', (t) async {
    await _mount(t, (q, _, _) async => throw TimeoutException('assist'));
    await _submit(t);
    await t.pumpAndSettle();
    expect(find.textContaining('AI 查名超时'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.backspace);
    await t.pumpAndSettle();
    expect(find.text('ZH'), findsOneWidget);
  });
}
