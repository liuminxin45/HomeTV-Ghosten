import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_living.dart';
import 'package:ghosten_player/pages_tv/living/agent_search.dart';
import 'package:ghosten_player/pages_tv/living/cinema.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/home.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/search_provider.dart';
import 'package:ghosten_player/pages_tv/living/sidebar.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _BrokenProvider implements SearchProvider<int> {
  _BrokenProvider(this.stream, {this.brokenClose = false});
  final Stream<SearchBatch<int>> stream;
  final bool brokenClose;
  int cancelled = 0;
  @override
  Stream<SearchBatch<int>> search(String query, {required int page}) => stream;
  @override
  void cancel() {
    cancelled++;
    if (brokenClose) throw StateError('provider already closed');
  }
}

void main() {
  const ok = LogicalKeyboardKey.select;
  const left = LogicalKeyboardKey.arrowLeft;
  const right = LogicalKeyboardKey.arrowRight;
  const up = LogicalKeyboardKey.arrowUp;
  const down = LogicalKeyboardKey.arrowDown;
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadLivingFonts);
  Future<LivingLibrary> home(WidgetTester t, {bool kids = false, bool reduce = false}) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({'living.ui.motion': !reduce, if (kids) 'living.profile': '儿童'});
    final lib = LivingLibrary(await SharedPreferences.getInstance());
    await t.pumpWidget(LivingApp(library: lib));
    await t.pump();
    await t.pump(const Duration(milliseconds: 450));
    return lib;
  }

  Future<void> key(WidgetTester t, LogicalKeyboardKey k) async {
    await t.sendKeyEvent(k);
    await t.pump(const Duration(milliseconds: 48));
    await t.pump();
  }

  Future<void> dispose(WidgetTester t) async {
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump(const Duration(seconds: 1));
  }

  testWidgets('A push followed by a pop invalidates a previously captured launch', (t) async {
    await home(t);
    final context = t.element(find.byType(LivingHome));
    final current = LivingNavigation.snapshot(context);
    expect(current(), isTrue);
    final navigator = Navigator.of(context);
    unawaited(navigator.push<void>(MaterialPageRoute(builder: (_) => const SizedBox())));
    await t.pumpAndSettle();
    navigator.pop();
    await t.pumpAndSettle();
    expect(current(), isFalse);
    expect(LivingNavigation.snapshot(context)(), isTrue);
    await dispose(t);
  });

  testWidgets('Normal home confirmation still launches exactly one player and back works', (t) async {
    const channel = MethodChannel('com.ghosten.player/player');
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (c) async => c.method == 'canPip' ? false : null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await home(t);
    await key(t, ok);
    await t.pumpAndSettle();
    expect(find.byType(ClipPlayer), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(ClipPlayer), findsNothing);
    await dispose(t);
  });

  test('Empty or unsafe clues cannot create a bogus external search', () async {
    expect(movieRequest('  ', hints: {'mode': 'discover'}), isNull);
    expect(movieRequest('推荐网盘里这个链接 https://example.com'), isNull);
    expect(
      await findPairedMovies({'query': '', 'mode': 'clues'}, '家庭', () => true, (_) => fail('unexpected lookup')),
      isEmpty,
    );
  });

  testWidgets('a refreshed hero cannot inherit the previous confirmation', (t) async {
    final lib = await home(t);
    await key(t, right);
    await key(t, right);
    await t.sendKeyDownEvent(ok);
    await t.pump();
    await lib.record(lib.films.last, const Duration(seconds: 22), const Duration(minutes: 3));
    await t.pump();
    await t.sendKeyUpEvent(ok);
    await t.pumpAndSettle();
    expect(find.byType(CinemaDetail), findsNothing);
    await dispose(t);
  });
  testWidgets('leaving the foreground during a hold cannot open a menu or activate on return', (t) async {
    await home(t);
    await key(t, down);
    await t.sendKeyDownEvent(ok);
    await t.pump(const Duration(milliseconds: 120));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump(const Duration(milliseconds: 650));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.sendKeyUpEvent(ok);
    await t.pumpAndSettle();
    expect(find.text('查看详情'), findsNothing);
    expect(find.byType(CinemaDetail), findsNothing);
    await dispose(t);
  });
  for (final kids in [true, false]) {
    testWidgets('rapid reversal, page preview and back keep a reachable focus kids=$kids', (t) async {
      await home(t, kids: kids, reduce: kids);
      final random = Random(2913);
      for (var i = 0; i < 160; i++) {
        final choice = random.nextInt(11);
        if (choice == 10 && !t.widget<LivingSidebar>(find.byType(LivingSidebar)).focused) {
          await t.binding.handlePopRoute();
        } else {
          await t.sendKeyEvent([left, left, right, up, down][choice % 5]);
        }
        await t.pump(Duration(milliseconds: random.nextInt(24) + 1));
        if (i % 13 == 0) {
          await t.pump(const Duration(milliseconds: 310));
          expect(FocusManager.instance.primaryFocus, isNotNull);
          expect(find.byType(ClipPlayer), findsNothing);
          expect(t.takeException(), isNull);
          if (kids) expect(find.byType(CinemaWall, skipOffstage: false), findsNothing);
        }
      }
      await t.pump(const Duration(seconds: 1));
      await dispose(t);
    });
  }
  SearchSession<int> session(List<SearchProvider<int>> providers) => SearchSession<int>(
    'title',
    [],
    providers,
    (items) => items.toSet().toList(),
    (a, b) => a == b,
    timeout: const Duration(milliseconds: 40),
  );
  test('a provider throwing on close cannot break release of the other sources', () async {
    final first = _BrokenProvider(const Stream.empty(), brokenClose: true);
    final second = _BrokenProvider(const Stream.empty());
    final s = session([first, second]);
    final pending = s.next(() {});
    s.close();
    s.close();
    await pending.timeout(const Duration(milliseconds: 200));
    expect(second.cancelled, 1);
    expect(s.busy, isFalse);
  });
  testWidgets('A timed-out source with async cancellation failure cannot stop the next search', (t) async {
    final stream = StreamController<SearchBatch<int>>(onCancel: () async => throw StateError('closed'));
    final provider = _BrokenProvider(stream.stream);
    final s = session([provider]);
    final pending = s.next(() {});
    stream.add(const SearchBatch([9], total: 2));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(s.busy, isFalse);
    await pending;
    expect(s.items, [9]);
    expect(s.busy, isFalse);
    expect(s.status, '部分来源未响应');
    s.close();
    expect(provider.cancelled, 1);
    unawaited(stream.close());
    await t.pump();
  });

  test('a partial search response survives a provider that fails mid-page', () async {
    final stream = StreamController<SearchBatch<int>>();
    final s = session([_BrokenProvider(stream.stream)]);
    final pending = s.next(() {});
    stream.add(const SearchBatch([7], total: 3));
    stream.addError(TimeoutException('late source'));
    await stream.close();
    await pending;
    expect(s.items, [7]);
    expect(s.status, '部分来源未响应');
    expect(s.failed, 2);
    expect(s.total, 3);
    s.close();
  });
}
