import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/naming_index.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/watch_hub.dart';
import 'package:ghosten_player/pages_tv/living/watch_intent.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const vault = MethodChannel('living/vault');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final w = Work.result(
    VodTitle('城市漫游', [VodEpisode('第1集', 'https://cdn.example.org/sample.mp4')], id: 'id1', category: '剧集'),
  );
  var grant = 'g1';
  late LivingLibrary lib;
  late WatchHub hub;
  late Map<String, String> records;
  setUp(() async {
    records = {};
    grant = 'g1';
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(NamingIndex.storage, (call) async {
      if (call.method == 'pair') return jsonEncode({'owner': '家庭', 'grantRef': grant});
      return null;
    });
    messenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return records[call.arguments as String];
      if (call.method == 'write') {
        final arg = call.arguments as Map;
        records[arg['key'] as String] = arg['value'] as String;
      }
      return null;
    });
    lib = LivingLibrary(await SharedPreferences.getInstance());
    hub = WatchHub.of(lib)..mount();
  });
  test('fragility survives restart only for this grant and has a finite horizon', () async {
    await hub.run(w, 0, const WatchRequest(WatchAction.status));
    expect(hub.fragile(w), isFalse);
    final key = 'viewing.${tag([lib.member, grant])}';
    records[key] = jsonEncode({
      'auto': {},
      'media': {},
      'tasks': {},
      'unstable': {viewingKey(w): DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600},
    });
    hub.unmount();
    hub.mount();
    await hub.run(w, 0, const WatchRequest(WatchAction.status));
    expect(hub.fragile(w), isTrue);
    hub.unmount();
    grant = 'g2';
    hub.mount();
    await hub.run(w, 0, const WatchRequest(WatchAction.status));
    expect(hub.fragile(w), isFalse);
  });
  tearDown(() {
    hub.unmount();
    lib.dispose();
    messenger.setMockMethodCallHandler(NamingIndex.storage, null);
    messenger.setMockMethodCallHandler(vault, null);
  });
  test('explicit stop persists only the member-scoped work key and survives restart', () async {
    await hub.run(w, 0, const WatchRequest(WatchAction.stop));
    final key = 'viewing.${tag(["家庭", grant])}';
    expect(records.keys, [key]);
    final state = jsonDecode(records[key]!) as Data;
    expect(state['auto'], {viewingKey(w): false});
    expect(records[key], isNot(contains('https://')));
    expect(records[key], isNot(contains(w.title)));
    hub.unmount();
    hub.mount();
    await hub.run(w, 0, const WatchRequest(WatchAction.status));
    expect(hub.automatic(w), isFalse);
  });
  test('revoked search cancels a pending task without submission or new grants', () async {
    final key = 'viewing.${tag(["家庭", grant])}';
    records[key] = jsonEncode({
      'media': {},
      'auto': {},
      'tasks': {
        'sample': {'work': viewingKey(w), 'season': 1, 'episode': 1, 'state': 'pending'},
      },
    });
    await hub.run(w, 0, const WatchRequest(WatchAction.status));
    expect(hub.searching(w, 0), isTrue);
    await lib.toggleNetwork();
    expect(hub.searching(w, 0), isFalse);
    expect(hub.actions(w, 0), isEmpty);
    expect(await hub.run(w, 0, const WatchRequest(WatchAction.rescue)), contains('开启联网'));
    expect(await hub.run(w, 0, const WatchRequest(WatchAction.cache)), contains('开启联网'));
    expect(records[key], contains('"cancel"'));
  });
  test('a pairing change detaches the player and never inherits a previous job', () async {
    await hub.run(w, 0, const WatchRequest(WatchAction.stop));
    final session = hub.begin(w);
    grant = 'g2';
    expect(await hub.run(w, 0, const WatchRequest(WatchAction.status)), contains('连接家庭助手'));
    expect(session.cached(0, 0), isNull);
    expect(session.replacement(0), isNull);
    expect(await hub.run(w, 0, const WatchRequest(WatchAction.status)), contains('没有准备任务'));
    expect(records.length, 1);
    session.dispose();
  });
}
