import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/agent_client.dart';
import 'package:ghosten_player/pages_tv/living/trial.dart';
import 'package:ghosten_player/pages_tv/living/trial_frames.dart';

class _Probe extends Fake implements HttpClient {
  final endpoints = <Uri>[];

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    endpoints.add(url);
    throw const FormatException('private error');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('living/trial');
  final rows = <Map<String, dynamic>>[];
  setUp(() {
    rows.clear();
    Trial.testSink = rows.add;
  });
  tearDown(() {
    Trial.reset();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('trial events cannot change enrolled endpoints or expose failed agent requests', () async {
    const name = 'g-0123456789abcdef.local';
    final probe = _Probe();
    final api = AgentTransport.forTest(probe, name: name, port: 18443);
    for (final entry
        in {
          'capabilities': 'capabilities',
          'commands?wait=0': 'commands',
          'jobs/private': 'job',
          'rescue/private': 'rescue',
          'cache/profile': 'cache',
          'follow': 'follow',
          'private': 'other',
        }.entries) {
      await expectLater(api.call('GET', entry.key), throwsFormatException);
      expect(probe.endpoints.last, Uri.parse('https://$name:18443/v1/${entry.key}'));
      expect(rows.last['event'], entry.value);
      expect(rows.last['status'], 'error');
      expect(rows.last['metrics'], {'reason': 5});
    }
    expect(rows.toString(), isNot(contains(name)));
    expect(rows.toString(), isNot(contains('private')));
  });

  test('no free text, arbitrary event, out of range duration or non-finite metric is serialized', () {
    Trial.event('app', 'sensitive');
    Trial.event('anything', 'startup');
    Trial.event('app', 'startup', status: 'unexpected');
    Trial.event('app', 'startup', metrics: {'token': 1});
    Trial.event('app', 'startup', metrics: {'count': -1});
    Trial.event('app', 'startup', metrics: {'count': double.nan});
    Trial.event('app', 'startup', trace: 'https://example.org/private');
    Trial.event('app', 'startup', ms: 700000000);
    expect(rows, isEmpty);
    final span = Trial.start('app', 'startup');
    span.end(status: Trial.failure(TimeoutException('secret payload')));
    span.end();
    expect(rows, hasLength(1));
    expect(rows.single['status'], 'timeout');
    expect(rows.single['trace'], matches(RegExp(r'^[a-f0-9]{16}$')));
    expect(rows.toString(), isNot(contains('secret')));
  });

  test('one sample is never 60fps and idle intervals are outside the interaction', () {
    final w = InteractionWindow(1000, TrialScene.library);
    w.sample(200, 300, 400, 950);
    w.sample(3000, 3100, 3000, 9100);
    w.sample(1000000, 1, 1, 1000020);
    w.emit();
    final data = rows.single['metrics'] as Map;
    expect(data['frames'], 1);
    expect(data.containsKey('fps'), isFalse);
    expect(data['input_us'], 8100);
  });

  test('interaction spans include slow frames and preserve vsync boundaries', () {
    final w = InteractionWindow(1, TrialScene.player);
    w.sample(1000, 18000, 1800, 21000);
    w.sample(17667, 1000, 17000, 35667);
    w.sample(67667, 1000, 1000, 69667);
    w.sample(67667, 1000, 1000, 69667);
    w.emit();
    final m = rows.single['metrics'] as Map;
    expect(m['intervals'], 2);
    expect(m['max_gap_us'], 50000);
    expect(m['over_budget'], 1);
    expect(m['over_33ms'], 1);
    expect(m['slow_raster'], 1);
    expect(m['build_p95_us'], 18000);
    expect(m['fps'], 30);
    expect(rows.single['status'], 'warn');
  });

  test('bounded queue and retry after a failed channel call count the loss', () async {
    Trial.reset();
    Trial.bind();
    final sent = <Map<dynamic, dynamic>>[];
    var unavailable = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'batch');
      final batch = call.arguments as List;
      expect(batch.length, lessThanOrEqualTo(32));
      if (unavailable) throw PlatformException(code: 'no_device');
      sent.addAll(batch.cast<Map<dynamic, dynamic>>());
      return batch.length;
    });
    Trial.event('app', 'startup');
    await Trial.flush();
    unavailable = false;
    Trial.event('app', 'resume');
    await Trial.flush();
    expect(sent[0]['event'], 'dropped');
    expect((sent[0]['metrics'] as Map)['count'], 1);
    expect(sent[1]['event'], 'resume');
    for (int i = 0; i < 1024; i++) {
      Trial.event('app', 'resume');
    }
    await Future<void>.delayed(const Duration(milliseconds: 15));
    await Trial.flush();
    expect(sent.length, lessThanOrEqualTo(292));
    expect((sent.where((e) => e['event'] == 'dropped').last['metrics'] as Map)['count'], greaterThan(500));
  });
}
