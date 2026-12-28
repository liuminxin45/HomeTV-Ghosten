import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/quark_store.dart';
import 'package:ghosten_player/pages_tv/living/trial.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/voice_session.dart';

class _Fake extends VoiceSession {
  _Fake() : super('trial-secret', () => true, (_, _) {}, (_, _) async => {}, (_) {});
  void prepare() {
    acceptCapabilities({
      'voiceProvider': 'qwen',
      'voiceConfigured': true,
      'voice275': true,
      'grantRef': 'paired',
    }, 'paired');
    handleAgentLine(jsonEncode({'type': 'ready', 'mode': 'duplex', 'provider': 'qwen'}));
  }

  void message(String type) => handleAgentLine(jsonEncode({'type': type, 'text': 'trial-secret'}));
}

void main() {
  final rows = <Map<String, dynamic>>[];
  setUp(() {
    rows.clear();
    Trial.testSink = rows.add;
  });
  tearDown(() {
    Trial.reset();
    expect(jsonEncode(rows), isNot(contains('trial-secret')));
  });
  testWidgets('voice emits one recognition and first reply per completed turn, never a transcript', (tester) async {
    final fake = _Fake()..prepare();
    fake.message('partial');
    fake.message('partial');
    fake.message('final');
    fake.message('reply');
    fake.message('reply');
    fake.message('final');
    fake.localResponse();
    fake.message('reply');
    fake.stop();
    await tester.pump();
    expect(rows.map((e) => e['event']), ['connect', 'recognize', 'reply', 'recognize', 'reply', 'session']);
    expect(rows.map((e) => e['trace']).toSet(), hasLength(1));
    expect((rows.last['metrics'] as Map<String, num>)['turns'], 2);
    expect((rows[2]['metrics'] as Map<String, num>)['reason'], 1);
    expect((rows[4]['metrics'] as Map<String, num>)['reason'], 3);
    expect(rows[1]['ms'], greaterThanOrEqualTo(0));
    expect(rows[3].containsKey('ms'), isFalse);
  });
  test('ambiguous Quark share returns a bounded reason, not arbitrary arguments', () async {
    final result = await QuarkIndex.importShare('trial-secret', {
      'code': 'trial-secret',
      'passcode': 'trial-secret',
    }, active: () => true);
    expect(result['status'], 'ambiguous');
    final row = rows.single;
    expect(row['event'], 'import');
    expect(row['status'], 'error');
    expect((row['metrics'] as Map<String, num>)['reason'], 8);
  });
  test('multiple stations yield one summary and retain older routes on partial failure', () async {
    final lib = VodLibrary('trial-secret');
    for (final index in [1, 2]) {
      lib.sources.add(
        VodSource.fromJson({
          'id': 'site-$index',
          'address': 'https://example.org/trial-secret/$index',
          'name': 'trial-secret',
          'titles': [],
          'pages': 1,
          'pageCount': 1,
        }),
      );
    }
    final result = await lib.checked(
      fetch: (item) async {
        if (item.id == 'site-1') throw const FormatException('trial-secret');
        return item;
      },
    );
    expect(result.failed, 1);
    expect(result.updated, 1);
    final row = rows.single;
    expect(row['event'], 'sync');
    expect(row['status'], 'warn');
    expect(row['metrics'], {'count': 2, 'success': 1, 'failures': 1, 'skipped': 0});
  });
}
