import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/naming_index.dart';
import 'package:ghosten_player/pages_tv/living/quark.dart';
import 'package:ghosten_player/pages_tv/living/quark_api.dart';
import 'package:ghosten_player/pages_tv/living/quark_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _player = MethodChannel('com.ghosten.player/player');
const _vault = MethodChannel('living/vault');
const _names = MethodChannel('living/names');
const _ok = LogicalKeyboardKey.select;
const _down = LogicalKeyboardKey.arrowDown;
const _right = LogicalKeyboardKey.arrowRight;
const _back = LogicalKeyboardKey.escape;

class _Drive implements QuarkApi {
  _Drive(this.accountId, this.tv);
  final String accountId;
  final _Tv tv;

  @override
  Future<QuarkUser> account() async => QuarkUser(accountId, '账号$accountId');

  @override
  Future<QuarkPage> list(String folderId, {int page = 1}) async {
    tv.visits.add((accountId, folderId));
    if (tv.expired == accountId) throw const QuarkFailure('授权已过期', expired: true);
    if (folderId == '0') {
      return const QuarkPage([QuarkItem('share', '来自：分享', folder: true)], false, total: 1);
    }
    if (folderId == 'share') {
      if (tv.pages.isNotEmpty) return tv.pages[page - 1];
      return QuarkPage([QuarkItem('movies-$accountId', '电影$accountId', folder: true)], false, total: 1);
    }
    if (folderId != 'movies-$accountId') throw const QuarkFailure('目录不存在');
    // Both accounts own independently watched copies of the same file.
    return const QuarkPage([QuarkItem('same-file', '银河.mp4', folder: false, size: 104857600)], false, total: 1);
  }

  @override
  Future<QuarkStream> open(String fileId) async {
    tv.plays.add((accountId, fileId));
    await tv.holdStream?.future;
    // The native player channel is mocked. No live HTTP request or lease.
    return QuarkStream('https://example.org/$accountId/play-${tv.plays.length}.mp4', const {});
  }

  @override
  void close() {}
}

class _Tv {
  _Tv(this.tester) {
    SharedPreferences.setMockInitialValues({});
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_names, (call) async {
      if (call.method != 'list') return 0;
      final args = call.arguments as Map;
      return <String, String>{if (args['after'] == '' && names.containsKey(args['slot'])) 'page': names[args['slot']]!};
    });
    messenger.setMockMethodCallHandler(_vault, (call) async {
      switch (call.method) {
        case 'read':
          return vault[call.arguments];
        case 'contains':
          return vault.containsKey(call.arguments);
        case 'write':
          final args = call.arguments as Map<Object?, Object?>;
          vault[args['key']! as String] = args['value']! as String;
        case 'delete':
          vault.remove(call.arguments);
        default:
          throw UnsupportedError(call.method);
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_player, (call) async {
      calls.add(call);
      return call.method == 'canPip' ? false : null;
    });
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      messenger.setMockMethodCallHandler(_names, null);
      messenger.setMockMethodCallHandler(_vault, null);
      messenger.setMockMethodCallHandler(_player, null);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  final WidgetTester tester;
  final vault = <String, String>{};
  final names = <String, String>{};
  final visits = <(String, String)>[];
  final plays = <(String, String)>[];
  final calls = <MethodCall>[];
  final logins = <String?>['A', 'B'];
  final pages = <QuarkPage>[];
  String? expired;
  Completer<void>? holdStream;

  Future<void> mount() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        shortcuts: {...WidgetsApp.defaultShortcuts, const SingleActivator(_ok): const ActivateIntent()},
        home: QuarkHub(
          member: '爸爸',
          members: const ['爸爸', '妈妈', '儿童'],
          motion: false,
          login: (_) async => logins.removeAt(0),
          createClient: (session, onSession) => _Drive(session, this),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> press(LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
  }

  Future<void> event(String name, Object value) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      _player.name,
      _player.codec.encodeMethodCall(MethodCall(name, value)),
      null,
    );
    await tester.pump();
  }

  Future<void> folder(String accountId) async {
    await press(_ok);
    expect(visits, isNotEmpty);
    expect(visits, contains((accountId, 'share')));
    if (find.text('我的账号').evaluate().isNotEmpty) await press(_ok);
    await press(_ok);
    expect(find.text('银河.mp4'), findsOneWidget);
  }

  Future<void> play(String accountId, {int start = 0}) async {
    final count = plays.length;
    await press(_ok);
    expect(plays, hasLength(count + 1));
    expect(plays.last, (accountId, 'same-file'));
    expect(find.byType(ClipPlayer), findsOneWidget);
    final sources = calls.where((call) => call.method == 'setSource');
    expect(sources, hasLength(plays.length));
    final args = sources.last.arguments;
    expect(args, containsPair('url', 'https://example.org/$accountId/play-${plays.length}.mp4'));
    expect(args, containsPair('start', start));
  }

  Future<void> watch(int position) async {
    await event('duration', 120000);
    await event('updateStatus', 'playing');
    await event('position', position);
    await press(_right);
    expect(calls.lastWhere((call) => call.method == 'seekTo').arguments, position + 10000);
    await event('position', position + 10000);
    await leavePlayer();
  }

  Future<void> leavePlayer() async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ClipPlayer), findsNothing);
  }

  Future<void> accounts() async {
    await press(_back);
    await press(_back);
  }

  Future<List<QuarkBinding>> load() async {
    final store = QuarkStore('爸爸');
    await store.load();
    return store.accounts;
  }
}

void main() {
  testWidgets('second login shows both account counts and keeps selected binding isolated', (tester) async {
    final tv = _Tv(tester);
    await tv.mount();
    await tv.folder('A');
    await tv.accounts();
    await tv.press(_down);
    await tv.press(_ok);
    expect(find.text('我的账号'), findsOneWidget);
    expect(find.text('账号A'), findsOneWidget);
    expect(find.text('账号B'), findsOneWidget);
    expect(find.text('1 个目录  ·  1 个视频'), findsNWidgets(2));
    expect(find.textContaining('汇总各账号'), findsOneWidget);
    final b = (await tv.load()).last;
    final file = (await QuarkIndex.read('爸爸', account: b, ownedOnly: true)).single;
    final row = NameItem.parse(file, null).data;
    tv.names[tag(file.key.split('.')[1])] = jsonEncode({
      file.key: {...row, 'title': '银河新章', 'season': 2, 'episode': 5, 'status': 'applied'},
    });
    await tv.press(_ok);
    expect(find.textContaining('只显示当前账号'), findsOneWidget);
    expect(find.text('电影B'), findsOneWidget);
    expect(find.text('电影A'), findsNothing);
    await tv.press(_ok);
    expect(find.text('银河新章  第2季  第5集'), findsOneWidget);
    expect(find.text('银河.mp4'), findsOneWidget);
    await tv.play('B');
    await tv.leavePlayer();
    await tv.accounts();
    await tv.press(LogicalKeyboardKey.arrowUp);
    await tv.folder('A');
    expect(find.textContaining('银河新章'), findsNothing);
  });

  testWidgets('scanning the same identity twice makes the updated authorization explicit', (tester) async {
    final tv = _Tv(tester);
    await tv.mount();
    await tv.folder('A');
    await tv.accounts();
    await tv.press(_down);
    tv.logins[0] = 'A';
    await tv.press(_ok);
    expect(find.text('我的账号'), findsOneWidget);
    expect(find.textContaining('此账号已绑定'), findsOneWidget);
    expect((await tv.load()).single.id, 'A');
  });

  testWidgets('automatic collection and remote-only sharing without title management', (tester) async {
    final tv = _Tv(tester);
    await tv.mount();
    await tv.folder('A');
    expect((await QuarkIndex.read('爸爸')).single.name, '银河.mp4');
    expect(await QuarkIndex.read('妈妈'), isEmpty);
    await tv.press(_back);
    await tv.press(_right);
    expect(find.text('目录管理'), findsOneWidget);
    expect(find.textContaining('更正'), findsNothing);
    await tv.press(_down);
    await tv.press(_ok);
    expect((await QuarkIndex.read('妈妈')).single.name, '银河.mp4');
    expect(await QuarkIndex.read('儿童'), isEmpty);
    await tv.press(_ok);
    expect(await QuarkIndex.read('妈妈'), isEmpty);
    await tv.press(_down);
    await tv.press(_ok);
    await tv.press(_right);
    await tv.press(_ok);
    expect(await QuarkIndex.read('爸爸'), isEmpty);
    await tv.press(_ok);
    expect(find.text('恢复收录'), findsOneWidget);
    await tv.press(_ok);
    await tv.press(_back);
    await tv.press(_ok);
    await tv.play('A');
    await tv.leavePlayer();
  });

  testWidgets('unbind B requires confirmation and A still resumes after restart', (tester) async {
    final tv = _Tv(tester);
    await tv.mount();
    await tv.folder('A');
    await tv.play('A');
    await tv.watch(12000);
    await tv.accounts();
    await tv.press(_down);
    await tv.folder('B');
    await tv.accounts();
    await tv.press(_right);
    for (var i = 0; i < 4; i++) {
      await tv.press(_down);
    }
    await tv.press(_ok);
    expect(find.text('确认解除'), findsOneWidget);
    await tv.press(_ok);
    expect((await tv.load()).map((a) => a.id), ['A', 'B']);
    await tv.press(_ok);
    await tv.press(_right);
    await tv.press(_ok);
    await tester.pumpAndSettle();
    expect((await tv.load()).single.id, 'A');
    await tv.mount();
    await tv.folder('A');
    await tv.play('A', start: 22000);
    await tv.leavePlayer();
  });

  testWidgets('raw first page of loose videos is ignored, only later direct folders are imported', (tester) async {
    final tv = _Tv(tester);
    tv.pages.addAll([
      QuarkPage(List.generate(100, (i) => QuarkItem('id$i', '散片$i.mp4', folder: false)), true, total: 101),
      const QuarkPage([QuarkItem('movies-A', '电影A', folder: true)], false, total: 101),
    ]);
    await tv.mount();
    await tv.folder('A');
    expect(tv.visits, [('A', '0'), ('A', 'share'), ('A', 'share'), ('A', 'movies-A')]);
    expect((await QuarkIndex.read('爸爸')).single.name, '银河.mp4');
    expect(find.textContaining('散片'), findsNothing);
    await tv.play('A');
    await tv.leavePlayer();
  });

  testWidgets('two accounts seek separately and resume identical file IDs after a fresh mount', (tester) async {
    final tv = _Tv(tester);
    await tv.mount();
    await tv.folder('A');
    await tv.play('A');
    await tv.watch(12000);
    await tv.accounts();
    await tv.press(_down);
    await tv.folder('B');
    await tv.play('B');
    await tv.watch(42000);
    await tv.accounts();
    expect(tv.logins, isEmpty);
    final accounts = await tv.load();
    expect(accounts.map((a) => a.id), ['A', 'B']);
    expect(accounts.map((a) => a.recent.single.position.inMilliseconds), [22000, 52000]);
    expect(tv.vault.values.join(), isNot(contains('https://example.org')));

    // Destroy the route and rebuild with only the vault and native mock alive.
    await tv.mount();
    await tv.folder('A');
    await tv.play('A', start: 22000);
    await tv.leavePlayer();
    await tv.accounts();
    await tv.press(_down);
    await tv.folder('B');
    await tv.play('B', start: 52000);
    await tv.leavePlayer();
    expect(tv.calls.where((c) => c.method == 'dispose'), hasLength(4));

    // The account menu should remember B, re-resolve its short lived link,
    // and use B's history without opening a folder or requesting a login.
    await tv.accounts();
    await tv.press(_right);
    await tv.press(_down);
    await tv.press(_ok);
    final visitCount = tv.visits.length;
    await tv.play('B', start: 52000);
    expect(tv.visits.length, visitCount);
    await tv.leavePlayer();
    expect(tv.vault.values.join(), isNot(contains('https://example.org')));
  });

  testWidgets('a previous pinned path never bypasses the exact entry', (tester) async {
    final tv = _Tv(tester);
    await tv.mount();
    await tv.folder('A');
    final store = QuarkStore('爸爸');
    await store.load();
    await store.setFolder(store.accounts.single, 'outside', '曾经收藏的文件夹');
    final count = tv.visits.length;
    await tv.mount();
    await tv.folder('A');
    expect(tv.visits.skip(count), [('A', 'share')]);
    await tv.play('A');
    await tv.leavePlayer();
  });

  testWidgets('a failed stream gets one fresh link without resetting a proven progress point', (tester) async {
    final tv = _Tv(tester);
    await tv.mount();
    await tv.folder('A');
    await tv.play('A');
    await tv.event('duration', 120000);
    await tv.event('updateStatus', 'playing');
    await tv.event('position', 21000);
    await tv.event('position', 24000);
    await tv.event('fatalError', '403 private-address');
    await tester.pumpAndSettle();
    expect(tv.plays, [('A', 'same-file'), ('A', 'same-file')]);
    final retry = tv.calls.lastWhere((call) => call.method == 'setSource');
    expect(retry.arguments, containsPair('url', 'https://example.org/A/play-2.mp4'));
    expect(retry.arguments, containsPair('start', 24000));
    await tv.event('duration', 120000);
    await tv.event('position', 0);
    await tv.event('fatalError', '403 private-address');
    await tester.pumpAndSettle();
    expect(tv.plays, hasLength(2));
    expect(find.textContaining('private-address'), findsNothing);
    await tv.leavePlayer();
    expect((await tv.load()).single.recent.single.position.inMilliseconds, 24000);
  });

  testWidgets('cancel a pending play request, ignore its late reply and keep the folder usable', (tester) async {
    final tv = _Tv(tester);
    await tv.mount();
    await tv.folder('A');
    tv.holdStream = Completer<void>();
    await tv.press(_ok);
    expect(tv.plays, hasLength(1));
    await tv.press(_back);
    tv.holdStream!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ClipPlayer), findsNothing);
    expect(tv.calls, isEmpty);
    tv.holdStream = null;
    // The first open was cancelled before reaching the native player.
    tv.plays.clear();
    await tv.play('A');
    await tv.leavePlayer();
  });

  testWidgets('expired account rejects the wrong phone identity and resumes after reauthorization', (tester) async {
    final tv = _Tv(tester);
    await tv.mount();
    await tv.folder('A');
    await tv.play('A');
    await tv.watch(12000);
    await tv.accounts();
    tv.expired = 'A';
    await tv.press(_ok);
    expect((await tv.load()).single.expired, isTrue);
    tv.expired = null;
    await tv.press(_ok); // the second phone is signed in as B
    expect((await tv.load()).single.expired, isTrue);
    expect(tv.logins, isEmpty);
    tv.logins.add('A');
    await tv.folder('A');
    await tv.play('A', start: 22000);
    await tv.leavePlayer();
  });
}
