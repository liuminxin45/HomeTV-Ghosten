import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/quark_store.dart';

const _vault = MethodChannel('living/vault');
const _total = Duration(hours: 1);
const _start = Duration(seconds: 8);
const _later = Duration(minutes: 6);
const _secret = 'session=fixture-A';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final data = <String, String>{};
  late QuarkStore store;
  var failWrite = false;
  final storeError = throwsA(isA<QuarkStoreError>());

  setUp(() {
    store = QuarkStore('家庭');
    failWrite = false;
    data.clear();
    messenger.setMockMethodCallHandler(_vault, (call) async {
      if (call.method == 'write') {
        final params = call.arguments as Map<Object?, Object?>;
        final key = params['key']! as String;
        final value = params['value']! as String;
        if (failWrite && value.contains(_secret)) throw PlatformException(code: 'vault', message: value);
        data[key] = value;
        return null;
      }
      final key = call.arguments as String;
      switch (call.method) {
        case 'read':
          return data[key];
        case 'contains':
          return data.containsKey(key);
        case 'delete':
          data.remove(key);
          return null;
        default:
          throw MissingPluginException();
      }
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(_vault, null));

  // Each widget test runs in a separate fake async zone. An idle store must
  // never enqueue a new operation on a completed future in the previous zone.
  for (var run = 1; run <= 2; run++) {
    testWidgets('the write queue releases its previous zone after draining, run $run', (tester) async {
      final save = store.bind('A', '甲', _secret);
      await tester.pump();
      expect(store.accounts, hasLength(1));
      await save;
    });
  }

  test('same display name, account ID or file ID cannot cross viewer and binding boundaries', () async {
    expect(await QuarkStore.bound('家庭'), isFalse);
    final a = await store.bind('stable:user:id-A', '小李', _secret);
    final b = await store.bind('stable:user:id-B', '小李', 'session=fixture-B');
    final other = QuarkStore('小李');
    final c = await other.bind(a.id, a.name, 'session=fixture-C');
    expect(await QuarkStore.bound('家庭'), isTrue);
    expect(a.folderId, '0');
    expect(a.folderName, '全部文件');
    await store.rename(a, ' 家人 ');
    await store.setFolder(a, 'dir-A', '旅行');
    await store.record(a, 'shared', '旅行.mp4', _start, _total);
    await store.record(b, 'shared', '旅行.mp4', _later, _total);
    await other.remove(a);
    await other.refreshSession(a, 'wrong');
    expect(other.position(c, 'shared'), Duration.zero);
    expect(other.accounts.single.session, 'session=fixture-C');
    expect(store.position(c, 'shared'), Duration.zero);
    final reopened = QuarkStore('家庭');
    await reopened.load();
    expect(reopened.accounts.map((a) => a.label), ['家人', '小李']);
    expect(reopened.accounts.first.folderId, 'dir-A');
    expect(reopened.accounts.last.folderId, '0');
    expect(reopened.position(a, 'shared'), _start);
    expect(reopened.position(b, 'shared'), _later);
    expect(data.keys, hasLength(5));
    expect(data.keys, everyElement(matches(RegExp(r'^[a-zA-Z0-9_.-]{1,96}$'))));
    expect(data.keys.join(), isNot(anyOf(contains(a.id), contains(b.id), contains(_secret))));
    expect(data.values.where((value) => value.contains(_secret)), hasLength(1));
    expect(a.toString(), isNot(contains(_secret)));
    expect(() => jsonEncode(a), throwsA(isA<JsonUnsupportedObjectError>()));
  });

  test('reauthorization validates stable identity, keeps preferences and rejects late callbacks', () async {
    final a = await store.bind('account-A', '麦麦', _secret);
    final b = await store.bind('account-B', '麦麦', 'preserve');
    await store.rename(a, '家里的盘');
    await store.setFolder(a, 'dir', '旅行');
    await store.record(a, 'file', '冬日', _start, _total);
    await store.expire(a);
    expect(a.expired, isTrue);
    expect(data.values.join(), isNot(contains(_secret)));
    await store.refreshSession(a, 'stale');
    expect(a.expired, isTrue);
    await expectLater(store.bind(b.id, b.name, 'wrong', expectedId: a.id), storeError);
    expect(b.session, 'preserve');
    final stale = QuarkStore('家庭');
    await stale.load();
    final current = await store.bind(a.id, '新名字', 'fresh', expectedId: a.id);
    await expectLater(stale.bind(a.id, '旧名字', 'late', expectedId: a.id), storeError);
    await store.refreshSession(a, 'stale');
    await store.record(a, 'file', '冬日', _later, _total);
    await store.expire(a);
    await store.remove(a);
    await store.load();
    expect(store.accounts, [current, b]);
    expect(current.session, 'fresh');
    expect(current.name, '新名字');
    expect(current.label, '家里的盘');
    expect(current.folderName, '旅行');
    expect(store.position(current, 'file'), _start);
    await store.rename(current, '');
    expect(current.label, '新名字');
    await store.bind(current.id, current.name, 'again');
    expect(store.accounts, hasLength(2));
    expect(store.accounts.first.session, 'again');
    expect(current.session, isEmpty);
  });

  test('removing one binding invalidates an old route even after re-adding the same ID', () async {
    final a = await store.bind('A', '甲', _secret);
    final b = await store.bind('B', '乙', 'another');
    await store.record(a, 'same', '家庭录像', _start, _total);
    await store.record(b, 'same', '随手拍', _later, _total);
    final oldRoute = QuarkStore('家庭');
    await oldRoute.load();
    final old = oldRoute.accounts.first;
    await store.remove(a);
    expect(a.session, isEmpty);
    expect(a.recent, isEmpty);
    expect(data.values.join(), isNot(anyOf(contains(_secret), contains('家庭录像'))));
    await oldRoute.refreshSession(old, 'late');
    await expectLater(oldRoute.bind('A', '甲', 'late', expectedId: 'A'), storeError);
    final replacement = await store.bind('A', '甲', 'new');
    await oldRoute.remove(old);
    await oldRoute.expire(old);
    await oldRoute.record(old, 'same', '家庭录像', _later, _total);
    await store.load();
    expect(store.accounts, [b, replacement]);
    expect(replacement.recent, isEmpty);
    expect(replacement.session, 'new');
    expect(store.position(b, 'same'), _later);
    await store.remove(replacement);
    expect(await QuarkStore.bound('家庭'), isTrue);
    await store.remove(b);
    expect(await QuarkStore.bound('家庭'), isFalse);
    expect(data, isEmpty);
  });

  test('concurrent routes merge progress, preferences and refreshed sessions in call order', () async {
    final a = await store.bind('A', '甲', _secret);
    final player = QuarkStore('家庭');
    await player.load();
    final playing = player.accounts.single;
    await Future.wait([
      store.rename(a, '个人盘'),
      player.record(playing, '1', '开场', _start, _total),
      store.record(a, '2', '结尾', _start, _total),
      player.refreshSession(playing, 'refreshed'),
      store.setFolder(a, 'root', '影视'),
      player.record(playing, '1', '开场', _later, _total),
    ]);
    await store.load();
    expect(a.session, 'refreshed');
    expect(a.label, '个人盘');
    expect(a.folderId, 'root');
    expect(a.recent.map((b) => b.id), ['1', '2']);
    expect(a.recent.first.position, _later);
    expect(a.recent.first.total, _total);
    await store.record(a, '2', '结尾', _total - const Duration(milliseconds: 300), _total);
    expect(a.recent.first.id, '2');
    expect(store.position(a, '2'), Duration.zero);
    await store.record(a, '1', '开场', Duration.zero, Duration.zero);
    expect(store.position(a, '1'), _later);
  });

  test('clearing a viewer’s history does not restore stale snapshots or erase settings', () async {
    final a = await store.bind('A', '甲', _secret);
    final b = await store.bind('B', '乙', 'keep');
    final other = QuarkStore('爷爷');
    final c = await other.bind('A', '甲', 'other');
    await store.record(a, '1', '一', _start, _total);
    await store.record(b, '2', '二', _later, _total);
    await other.record(c, '1', '一', _later, _total);
    await store.setFolder(a, 'selected', '作品');
    await QuarkStore.clearHistory('家庭');
    await store.refreshSession(a, 'newer');
    expect(a.recent, isEmpty);
    expect(b.recent, isEmpty);
    expect(a.folderId, 'selected');
    expect(b.session, 'keep');
    await other.load();
    expect(other.position(c, '1'), _later);
  });

  test('history is bounded and most recently played is first', () async {
    final a = await store.bind('A', '甲', _secret);
    for (var i = 0; i < 105; i++) {
      await store.record(a, '$i', '第$i集', _start, _total);
    }
    await store.load();
    expect(a.recent, hasLength(100));
    expect(a.recent.first.id, '104');
    expect(a.recent.last.id, '5');
    expect(store.position(a, '4'), Duration.zero);
  });

  test('failed vault writes leave no orphan, reveal no credentials and do not poison later operations', () async {
    failWrite = true;
    final safe = throwsA(isA<QuarkStoreError>().having((e) => e.message, 'message', isNot(contains(_secret))));
    await expectLater(store.bind('A', '甲', _secret), safe);
    expect(data, isEmpty);
    expect(store.accounts, isEmpty);
    failWrite = false;
    final a = await store.bind('A', '甲', _secret);
    failWrite = true;
    await expectLater(store.rename(a, '失败'), safe);
    expect(a.label, '甲');
    failWrite = false;
    await store.rename(a, '成功');
    expect(a.label, '成功');
    final entry = data.keys.firstWhere((k) => data[k]!.contains(_secret));
    data[entry] = 'malformed $_secret';
    await expectLater(store.load(), safe);
  });

  test('empty identities, unauthenticated sessions and child profiles cannot bind', () async {
    await expectLater(store.bind('', '空账号', _secret), storeError);
    await expectLater(store.bind('id', '未授权', ' '), storeError);
    await expectLater(QuarkStore('儿童').bind('id', '小孩', _secret), storeError);
    expect(data, isEmpty);
    expect(await QuarkStore.bound('儿童'), isFalse);
  });
}
