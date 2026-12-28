import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cloud_dav.dart';
import 'package:ghosten_player/pages_tv/living/cloud_library.dart';
import 'package:ghosten_player/pages_tv/living/legacy_index.dart';
import 'package:ghosten_player/pages_tv/living/quark_api.dart';
import 'package:ghosten_player/pages_tv/living/quark_store.dart';

const _vault = MethodChannel('living/vault');
const _one = QuarkItem('a', '银河.mp4', folder: false);
const _two = QuarkItem('b', '第二集.mkv', folder: false);
const _movies = QuarkPage([_one], false, total: 1);
const _top = QuarkPage([QuarkItem('root', '电视剧', folder: true)], false, total: 1);
const _home = QuarkPage([QuarkItem('share', '来自：分享', folder: true)], false, total: 1);

class _Drive implements QuarkApi {
  final calls = <(String, int)>[];
  final pages = <(String, int), QuarkPage>{('root', 1): _movies, ('0', 1): _home, ('share', 1): _top};
  final leases = <String>[];
  Completer<void>? hold, entered;
  QuarkFailure? error;
  String? rotate;
  void Function(String)? update;
  QuarkApi create(String session, void Function(String) next) {
    leases.add(session);
    update = next;
    return this;
  }

  @override
  Future<QuarkUser> account() async => const QuarkUser('A', '爸爸');
  @override
  Future<QuarkPage> list(String id, {int page = 1}) async {
    calls.add((id, page));
    entered?.complete();
    await hold?.future;
    if (error != null) throw error!;
    if (rotate != null) update!(rotate!);
    return pages[(id, page)] ?? (throw const QuarkFailure('离线'));
  }

  @override
  Future<QuarkStream> open(String fileId) async {
    entered?.complete();
    await hold?.future;
    return QuarkStream('https://example.org/$fileId', const {});
  }

  @override
  void close() {}
}

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final vault = <String, String>{};
  late QuarkStore store;
  late QuarkBinding a;
  late _Drive drive;
  var minute = 0;
  Future<void> tick({bool force = true}) =>
      QuarkIndex.refresh('爸爸', force: force, now: () => DateTime(2026, 1, 1, 0, minute), createClient: drive.create);
  Future<void> scan() => QuarkIndex.check('爸爸', a, createClient: drive.create);
  Future<QuarkDirectory> root() async => (await QuarkIndex.directories('爸爸', a)).single;
  Future<List<IndexedVideo>> read() => QuarkIndex.read('爸爸');
  Future<int> reload() async => QuarkIndex.update('爸爸', a, await root(), createClient: drive.create);
  setUp(() async {
    minute = 0;
    vault.clear();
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
    store = QuarkStore('爸爸');
    a = await store.bind('A', '网盘', 'session-A');
    drive = _Drive();
  });
  tearDown(() => messenger.setMockMethodCallHandler(_vault, null));

  test('a large first account leaves the second a turn, resuming each draft independently', () async {
    final other = _Drive();
    await store.bind('B', '备用', 'session-B');
    final firstRoots = List.generate(18, (i) => QuarkItem('d$i', '剧集$i', folder: true));
    drive.pages[('share', 1)] = QuarkPage(firstRoots, false, total: firstRoots.length);
    for (final item in firstRoots) {
      drive.pages[(item.id, 1)] = QuarkPage([QuarkItem('v${item.id}', '正片.mp4', folder: false)], false, total: 1);
    }
    final turns = <String>[];
    Future<void> sync() => QuarkIndex.refresh(
      '爸爸',
      createClient: (session, onSession) {
        turns.add(session);
        return (session == 'session-A' ? drive : other).create(session, onSession);
      },
    );
    await sync();
    expect(turns, hasLength(7));
    expect(other.calls, [('0', 1), ('share', 1), ('root', 1)]);
    expect(await QuarkIndex.accountStats('爸爸'), [
      {'slot': 0, 'state': 'pending', 'expired': false, 'folders': 18, 'files': 2},
      {'slot': 1, 'state': 'ready', 'expired': false, 'folders': 1, 'files': 1},
    ]);
    expect(await QuarkIndex.accountStats('妈妈'), isEmpty);
    expect(await QuarkIndex.accountStats('儿童'), isEmpty);
    for (var step = 0; step < 4; step++) {
      turns.clear();
      await sync();
      expect(turns.length, lessThanOrEqualTo(8));
    }
    expect(await read(), hasLength(19));
    expect(other.calls, hasLength(3));
    expect(drive.calls, hasLength(20));
    expect((await QuarkIndex.accountStats('爸爸')).first['files'], 18);
    expect((await QuarkIndex.accountStats('爸爸')).first['state'], 'ready');
  });

  test('cancelled first scan rotates before next slice, reports faults without exposing titles', () async {
    final other = _Drive();
    await store.bind('B', '备用', 'session-B');
    final turns = <String>[];
    Future<void> sync({bool cancel = false}) => QuarkIndex.refresh(
      '爸爸',
      force: true,
      active: () => !cancel || turns.isEmpty,
      createClient: (session, onSession) {
        turns.add(session);
        return (session == 'session-A' ? drive : other).create(session, onSession);
      },
    );
    await sync(cancel: true);
    expect(turns, ['session-A']);
    drive.error = const QuarkFailure('离线');
    turns.clear();
    await sync();
    expect(turns.first, 'session-B');
    expect((await QuarkIndex.accountStats('爸爸')).map((row) => row['state']), ['retry', 'ready']);
    drive.error = null;
    drive.pages[('0', 1)] = const QuarkPage([], false, total: 0, verifiedEmpty: true);
    await sync();
    expect((await QuarkIndex.accountStats('爸爸')).map((row) => row['state']), ['missing', 'ready']);
    drive.pages[('0', 1)] = _home;
    other.error = const QuarkFailure('该账号过期', expired: true);
    await sync();
    final rows = await QuarkIndex.accountStats('爸爸');
    expect(rows, [
      {'slot': 0, 'state': 'ready', 'expired': false, 'folders': 1, 'files': 1},
      {'slot': 1, 'state': 'expired', 'expired': true, 'folders': 1, 'files': 1},
    ]);
    expect(jsonEncode(rows), isNot(anyOf(contains('session-'), contains('备用'), contains('银河'))));
    final folder = await root();
    await QuarkIndex.share('爸爸', a, folder.key, '妈妈', true);
    expect(await QuarkIndex.read('妈妈'), hasLength(1));
    expect(await QuarkIndex.accountStats('妈妈'), isEmpty);
    await QuarkIndex.remove('爸爸', a, folder.key);
    expect((await QuarkIndex.accountStats('爸爸')).first['files'], 0);
    expect((await QuarkIndex.accountStats('爸爸')).first['folders'], 0);
  });

  test('v1 whole-entry journal is partitioned once, loose files and outside paths remain invisible', () async {
    final key = vault.keys.firstWhere((s) => s.startsWith('quark.v1.') && s.split('.').length == 4);
    final slot = key.split('.').last;
    Map<String, dynamic> legacy(String token, String id, int pages) => {
      'id': token,
      'owner': '爸爸',
      'slot': slot,
      'fid': id,
      'names': [id],
      'date': 1,
      'grants': ['妈妈'],
      'titles': {'a': '原手改片名'},
      'live': {'id': token, 'n': pages, 'v': 1},
    };
    vault['qi.directories.v1'] = jsonEncode([legacy('legacy', 'share', 2), legacy('other', 'outside', 1)]);
    vault['qi.page.legacy.0'] = jsonEncode({
      'more': false,
      'items': [
        ['root', '电视剧', true],
        ['loose', '散片.mp4'],
      ],
    });
    vault['qi.page.legacy.1'] = jsonEncode({
      'more': false,
      'items': [
        ['a', _one.name],
      ],
    });
    vault['qi.page.other.0'] = jsonEncode({
      'more': false,
      'items': [
        ['private', '其他目录.mp4'],
      ],
    });
    expect(await read(), isEmpty);
    await tick();
    final migrated = (await read()).single;
    expect(migrated.name, _one.name);
    expect(migrated.overrideTitle, '原手改片名');
    expect((await QuarkIndex.read('妈妈')).single.name, _one.name);
    expect(vault['qi.page.legacy.1'], isNull);
    expect(vault['qi.page.other.0'], isNotNull);
    await tick();
    expect((await read()).single.directoryKey, migrated.directoryKey);
    expect(drive.calls, [('0', 1), ('share', 1), ('share', 1)]);
  });

  test('repeated failures cannot starve later folders in the same account', () async {
    drive.pages[('share', 1)] = QuarkPage(
      [
        for (var i = 0; i < 10; i++) QuarkItem('missing$i', '离线$i', folder: true),
        const QuarkItem('root', '可用', folder: true),
      ],
      false,
      total: 11,
    );
    await tick(force: false);
    expect(drive.calls, hasLength(8));
    expect(await read(), isEmpty);
    await tick(force: false);
    expect(drive.calls, hasLength(16));
    expect((await read()).single.name, '银河.mp4');
    expect((await QuarkIndex.accountStats('爸爸')).single['state'], 'retry');
    for (var i = 0; i < 10; i++) {
      drive.pages[('missing$i', 1)] = const QuarkPage([], false, total: 0, verifiedEmpty: true);
    }
    await tick(force: false);
    await tick(force: false);
    expect((await QuarkIndex.accountStats('爸爸')).single['state'], 'ready');
    expect(drive.calls.where((e) => e.$1 == 'root'), hasLength(1));
  });

  test('exact root, recursive one-shot import and stop on partial draft', () async {
    await store.setFolder(a, 'outside', '全部文件');
    const exact = QuarkItem('share', '来自：分享', folder: true);
    final wrong = [
      const QuarkItem('wrong', '来自:分享', folder: true),
      const QuarkItem('trim', '来自：分享 ', folder: true),
      const QuarkItem('fake', '来自：分享', folder: false),
      const QuarkItem('other', '分享', folder: true),
    ];
    drive.pages[('0', 1)] = QuarkPage(wrong, false, total: wrong.length);
    await tick();
    expect(drive.calls, [('0', 1)]);
    expect(await read(), isEmpty);
    drive.pages[('0', 1)] = QuarkPage(
      [...wrong, exact, const QuarkItem('duplicate', '来自：分享', folder: true)],
      false,
      total: 6,
    );
    await tick();
    expect(await read(), isEmpty);
    drive.pages[('0', 1)] = QuarkPage([...wrong, exact], false, total: 5);
    drive.pages[('root', 1)] = const QuarkPage([_one, QuarkItem('season', '第一季', folder: true)], false, total: 2);
    drive.rotate = 'renewed';
    await tick();
    expect((await root()).unfinished, isTrue);
    expect(await read(), isEmpty);
    drive.pages[('season', 1)] = const QuarkPage([_two], false, total: 1);
    await tick(force: false);
    expect((await root()).unfinished, isFalse);
    expect((await read()).last.folders, ['电视剧', '第一季']);
    await tick();
    expect(drive.calls.map((e) => e.$1), ['0', '0', '0', 'share', 'root', 'season', 'season', 'share']);
    expect(drive.leases.last, 'renewed');
    expect(vault.entries.where((e) => e.key.startsWith('qi.')).every((e) => !e.value.contains('renewed')), isTrue);
  });

  test('manual refresh only publishes a complete confirmed replacement', () async {
    await scan();
    drive.pages[('root', 1)] = const QuarkPage([], false);
    await expectLater(reload(), throwsA(isA<QuarkStoreError>()));
    expect((await read()).single.name, _one.name);
    drive.pages[('root', 1)] = const QuarkPage([_two], false, total: 1);
    await expectLater(
      QuarkIndex.update(
        '爸爸',
        a,
        await root(),
        createClient: drive.create,
        confirm: (add, remove) async {
          expect((add, remove), (1, 1));
          return false;
        },
      ),
      throwsA(isA<QuarkStoreError>()),
    );
    expect((await read()).single.name, _one.name);
    await reload();
    expect((await read()).single.name, _two.name);
    drive.pages[('root', 1)] = const QuarkPage([], false, verifiedEmpty: true, total: 0);
    await reload();
    expect(await read(), isEmpty);
    drive.pages[('root', 1)] = _movies;
    await tick();
    expect(await read(), isEmpty);
  });

  test('two trusted top-level absences, no scan on rename or child-only change', () async {
    await scan();
    final before = (await read()).single;
    await QuarkIndex.correct('爸爸', a, before.directoryKey, '人工片名');
    await QuarkIndex.record('爸爸', before, const Duration(seconds: 7), const Duration(minutes: 44));
    drive.calls.clear();
    drive.pages[('share', 1)] = const QuarkPage([QuarkItem('root', '改为新名称', folder: true), _two], false, total: 2);
    drive.pages[('root', 1)] = const QuarkPage([], false, total: 0, verifiedEmpty: true);
    await tick();
    final renamed = (await read()).single;
    expect(renamed.folders, ['改为新名称']);
    expect(renamed.overrideTitle, '人工片名');
    expect(renamed.key, before.key);
    expect(drive.calls, [('share', 1)]);
    const empty = QuarkPage([], false, total: 0, verifiedEmpty: true);
    drive.pages[('share', 1)] = empty;
    await tick();
    expect(await read(), isEmpty);
    expect((await QuarkIndex.read('爸爸', ownedOnly: true, includeMissing: true)).single.available, isFalse);
    minute = 9;
    await tick();
    expect(vault.values.join(), contains('人工片名'));
    minute = 10;
    for (final invalid in const [
      QuarkPage([], false),
      QuarkPage([], false, total: 2),
      QuarkPage([_one, _one], false, total: 2),
      QuarkPage([_one], false, total: 2),
      QuarkPage([_one], false, total: 1, page: 2),
      QuarkPage([_one], false, total: 1, parentId: 'outside'),
    ]) {
      drive.pages[('share', 1)] = invalid;
      await tick();
      expect(vault.values.join(), contains('人工片名'));
    }
    drive.pages[('share', 1)] = _top;
    await tick();
    expect((await read()).single.overrideTitle, '人工片名');
    drive.pages[('share', 1)] = empty;
    await tick();
    minute = 19;
    await tick();
    expect(vault.values.join(), contains('人工片名'));
    minute = 20;
    await tick();
    expect(vault.values.join(), isNot(contains('人工片名')));
    expect(vault.values.join(), isNot(contains(_one.name)));
    expect(await QuarkIndex.read('爸爸', ownedOnly: true, includeMissing: true), isEmpty);
    expect(drive.calls.every((c) => c.$1 == 'share'), isTrue);
  });

  test('100 directories of 100 videos, add only one new series, no old content visits', () async {
    final old = List.generate(100, (i) => QuarkItem('show$i', '作品$i', folder: true));
    drive.pages[('share', 1)] = QuarkPage(old, false, total: 100);
    for (var i = 0; i < 100; i++) {
      drive.pages[('show$i', 1)] = QuarkPage(
        List.generate(100, (j) => QuarkItem('ep$i-$j', '作品$i.E$j.mkv', folder: false)),
        false,
        total: 100,
      );
    }
    for (var i = 0; i < 14; i++) {
      final count = drive.calls.length;
      await tick(force: false);
      expect(drive.calls.length - count, lessThanOrEqualTo(8));
    }
    expect(drive.calls.length, 102);
    expect(await read(), hasLength(10000));
    drive.calls.clear();
    drive.pages[('share', 1)] = QuarkPage(old, true, total: 102);
    drive.pages[('share', 2)] = const QuarkPage([_one, QuarkItem('new', '新剧', folder: true)], false, total: 102);
    drive.pages[('new', 1)] = QuarkPage(
      List.generate(12, (i) => QuarkItem('new$i', i == 11 ? '待辨.mkv' : 'E$i.mkv', folder: false)),
      false,
      total: 12,
    );
    minute = 10;
    await tick();
    minute = 11;
    await tick(force: false);
    expect(drive.calls, [('share', 1), ('share', 2), ('new', 1)]);
    expect(await read(), hasLength(10012));
    drive.calls.clear();
    final generation = QuarkIndex.changes.value;
    await tick();
    expect(drive.calls, [('share', 1), ('share', 2)]);
    expect(QuarkIndex.changes.value, generation);
  });

  test('large entry page budget persists boundary and rejects pagination drift', () async {
    for (var n = 1; n <= 10; n++) {
      drive.pages[('share', n)] = QuarkPage(
        List.generate(100, (i) => QuarkItem('loose$n-$i', '散片.mp4', folder: false)),
        n < 10,
        total: 1000,
      );
    }
    await tick();
    expect(drive.calls.length, 8);
    final valid = drive.pages[('share', 7)]!;
    drive.pages[('share', 7)] = drive.pages[('share', 1)]!;
    await tick();
    expect(drive.calls.last, ('share', 7));
    drive.pages[('share', 7)] = valid;
    drive.calls.clear();
    await tick();
    await tick();
    expect(drive.calls.map((e) => e.$2), [1, 2, 3, 4, 5, 6, 7, 8, 8, 9, 10]);
    expect(await read(), isEmpty);
  });

  test('removed collection stays hidden until deliberate single-package restore', () async {
    await scan();
    final r = await root();
    await QuarkIndex.remove('爸爸', a, r.key);
    drive.calls.clear();
    await tick();
    expect(await read(), isEmpty);
    expect(drive.calls, [('share', 1)]);
    await reload();
    expect((await read()).single.name, _one.name);
  });

  test('owner progress and corrections, grant/revoke during a pending stream', () async {
    await scan();
    final r = await root();
    await QuarkIndex.correct('爸爸', a, r.key, '银河计划');
    expect((await read()).single.overrideTitle, '银河计划');
    await QuarkIndex.correct('爸爸', a, r.key, ' 银河 ', fileId: 'a');
    final item = (await read()).single;
    expect(item.overrideTitle, '银河');
    await QuarkIndex.record('爸爸', item, const Duration(seconds: 42), const Duration(minutes: 5));
    expect((await read()).single.rank, 0);
    expect(await QuarkIndex.read('妈妈'), isEmpty);
    await expectLater(QuarkIndex.share('爸爸', a, r.key, '儿童', true), throwsA(isA<QuarkStoreError>()));
    await QuarkIndex.share('爸爸', a, r.key, '妈妈', true);
    final visible = (await QuarkIndex.read('妈妈')).single;
    expect(visible.position, Duration.zero);
    expect(visible.rank, -1);
    await QuarkIndex.record('妈妈', visible, const Duration(seconds: 88), const Duration(minutes: 5));
    expect((await read()).single.position, const Duration(seconds: 42));
    drive.entered = Completer<void>();
    drive.hold = Completer<void>();
    final pending = QuarkIndex.open('妈妈', visible, createClient: drive.create);
    await drive.entered!.future;
    await QuarkIndex.share('爸爸', a, r.key, '妈妈', false);
    drive.hold!.complete();
    await expectLater(pending, throwsA(isA<QuarkStoreError>()));
    expect(await QuarkIndex.read('妈妈'), isEmpty);
    await QuarkStore.clearHistory('爸爸');
    expect((await read()).single.rank, -1);
  });

  test('expired auth keeps catalogue, unbinding mid-scan prevents late repopulation', () async {
    await scan();
    final old = (await read()).single;
    drive.error = const QuarkFailure('过期', expired: true);
    await expectLater(scan(), throwsA(isA<QuarkFailure>()));
    expect((await read()).single.available, isFalse);
    a = await store.bind('A', '网盘', 'new-session', expectedId: 'A');
    expect((await read()).single.available, isTrue);
    drive.error = null;
    drive.entered = Completer<void>();
    drive.hold = Completer<void>();
    final pending = scan();
    await drive.entered!.future;
    await store.remove(a);
    drive.hold!.complete();
    await expectLater(pending, throwsA(isA<QuarkStoreError>()));
    expect(vault, isEmpty);
    expect(await read(), isEmpty);
    await expectLater(QuarkIndex.open('爸爸', old, createClient: drive.create), throwsA(isA<QuarkStoreError>()));
  });

  test('two roots de-duplicate by file ID within binding, never between bindings', () async {
    await scan();
    drive.pages[('other', 1)] = _movies;
    drive.pages[('share', 1)] = const QuarkPage(
      [QuarkItem('root', '电视剧', folder: true), QuarkItem('other', '电影', folder: true)],
      false,
      total: 2,
    );
    await scan();
    expect(await read(), hasLength(1));
    final b = await store.bind('B', '备用', 'session-B');
    await QuarkIndex.check('爸爸', b, createClient: drive.create);
    expect(await read(), hasLength(2));
    await store.remove(a);
    expect((await read()).single.name, _one.name);
  });

  test('WebDAV is opt-in for the household only and never regrants after a change of root', () async {
    final account = CloudAccount('https://example.org/movies', 'user', 'test-password');
    const items = [CloudEntry('星河/第一集.mp4'), CloudEntry('音乐.mp3'), CloudEntry('电影.srt')];
    await CloudLibrary(account, items).save();
    expect(await LegacyIndex.read('家庭'), isEmpty);
    await LegacyIndex.setEnabled('家庭', true);
    expect(await LegacyIndex.read('游客'), isEmpty);
    expect(await LegacyIndex.read('儿童'), isEmpty);
    final file = (await LegacyIndex.read('家庭')).single;
    expect(file.folders, ['movies', '星河']);
    expect(file.key, startsWith('dav.'));
    expect(file.key, isNot(contains('星河')));
    await expectLater(LegacyIndex.open('游客', file), throwsA(isA<QuarkFailure>()));
    expect((await LegacyIndex.open('家庭', file)).headers, isNotEmpty);
    await LegacyIndex.record('家庭', file, const Duration(seconds: 11), const Duration(minutes: 80));
    expect((await LegacyIndex.read('家庭')).single.position, const Duration(seconds: 11));
    await LegacyIndex.clearHistory('家庭');
    expect((await LegacyIndex.read('家庭')).single.rank, -1);
    await (await CloudLibrary.read())!.refreshed(account, items).save();
    expect((await LegacyIndex.read('家庭')).single.key, file.key);
    await (await CloudLibrary.read())!.refreshed(account.at('sub'), items).save();
    expect(await LegacyIndex.read('家庭'), isEmpty);
    await expectLater(LegacyIndex.open('家庭', file), throwsA(isA<QuarkFailure>()));
    await LegacyIndex.setEnabled('家庭', true);
    await CloudLibrary.disconnect();
    expect(await LegacyIndex.read('家庭'), isEmpty);
  });
}
