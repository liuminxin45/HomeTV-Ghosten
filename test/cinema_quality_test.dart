import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema_quality.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/vod_quality.dart';

VodRoute _file(String slot, int episode, {String format = '1080P · 粤语'}) =>
    VodRoute(format, 'private:q.$slot.file-$episode');
VodRoute _tv(String line, int episode, {String site = 'owner', String host = 'cdn.example.net'}) => VodRoute(
  line,
  'https://$host/secret-path/${Uri.encodeComponent(line)}/$episode.m3u8?token=secret-token',
  sourceId: site,
  sourceName: 'hidden provider',
);

VodEpisode _episode(List<VodRoute> routes, {int? previous}) {
  final first = routes.first;
  return VodEpisode(
    '正片',
    first.url,
    primary: first.name,
    sourceId: first.sourceId,
    sourceName: first.sourceName,
    alternatives: routes.skip(1).toList(),
    route: previous ?? 0,
    position: previous == null ? 0 : 17000,
    duration: previous == null ? 0 : 3600000,
  );
}

void main() {
  test('3.11 backoff only applies to the exact link, never to a whole subscription', () {
    var clock = DateTime(2026, 11, 9, 16);
    final q = CinemaQuality('a', now: () => clock);
    final broken = _tv('1080P', 1), other = _tv('1080P', 2);
    q.failure(broken);
    expect(q.unavailable(broken), isFalse);
    q.failure(broken);
    expect(q.unavailable(broken), isTrue);
    q.failure(broken);
    expect(q.cooling(broken), isTrue);
    expect(q.cooling(other), isFalse);
    expect(q.order(_episode([broken, other])).first, 1);
    clock = clock.add(const Duration(seconds: 61));
    expect(q.cooling(broken), isFalse);
    q.failure(broken);
    clock = clock.add(const Duration(minutes: 4));
    expect(q.cooling(broken), isTrue);
    q.success(broken, const Duration(seconds: 1));
    expect(q.unavailable(broken), isFalse);
  });
  test('only reliable playback shortens probes and repeated stalls predict reserves', () {
    var clock = DateTime(2026, 12, 1, 19);
    final quality = CinemaQuality('a', now: () => clock);
    final route = _tv('primary', 1), next = _tv('primary', 2);
    quality.success(route, const Duration(seconds: 1));
    expect(quality.reliable(next), false);
    quality.success(route, const Duration(milliseconds: 900));
    expect(quality.reliable(next), true);
    quality.flow(route, 30, 3);
    expect(quality.needsReserve(next), false);
    quality.flow(route, 30, 4);
    expect(quality.needsReserve(next), true);
    expect(quality.needsReserve(_tv('primary', 2, host: 'second.example.org')), false);
    quality.failure(route);
    expect(quality.reliable(next), false);
    clock = clock.add(const Duration(days: 1));
    expect(quality.needsReserve(next), false);
  });
  test('station identifiers and numeric metadata do not imply a resolution', () {
    for (final name in ['360资源', '360zy', '360', '线路720', '4800kbps', 'S01E1080', '第2160集', '1080测速', '4Kbps']) {
      expect(CinemaQuality.versionLabel(_tv(name, 1), 0), '版本 1', reason: name);
    }
    for (final pair
        in {
          '360资源 · 1080P': '1080P',
          '360p': '360P',
          '1920×1080': '1080P',
          '1280x720': '720P',
          'UHD': '4K',
          '2160p60': '4K',
          '超清4K': '4K',
        }.entries) {
      expect(CinemaQuality.versionLabel(_tv(pair.key, 1), 0), '版本 1 · ${pair.value}', reason: pair.key);
    }
  });
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const vault = MethodChannel('living/vault');
  final data = <String, String>{};
  late DateTime now;
  var offline = false;
  var writes = 0;
  CinemaQuality profile([String who = 'viewer-one']) => CinemaQuality(who, now: () => now);
  setUp(() {
    now = DateTime.utc(2026, 12, 22, 11);
    data.clear();
    offline = false;
    writes = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, (call) async {
      if (offline) throw PlatformException(code: 'vault');
      if (call.method == 'read') return data[call.arguments];
      if (call.method == 'write') {
        final args = call.arguments as Map;
        data[args['key'] as String] = args['value'] as String;
        writes++;
      }
      return null;
    });
  });
  tearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(vault, null));

  test('sustained evening stalls cool all mirrors across restarts, not other members or daytime', () async {
    final e = _episode([_tv('a', 1), _tv('b', 1, site: 'other'), _tv('c', 1, host: 'b.example.org')]);
    now = DateTime(2026, 12, 22, 20);
    final q = profile();
    q.flow(e.routes.first, 30, 7);
    await q.flush();
    final loaded = profile();
    await loaded.load();
    expect(loaded.order(e).first, 2);
    expect(data.values.single, isNot(contains('example')));
    expect(profile('someone').order(e).first, 0);
    now = now.add(const Duration(hours: 12));
    expect(loaded.order(e).first, 0);
    now = now.add(const Duration(days: 8, hours: 12));
    expect(loaded.order(e).first, 0);
  });

  test(
    'remember exact compatible cut despite reordered servers, without affecting a different episode or account',
    () async {
      final first = profile();
      final a = _tv('one', 2), b = _tv('two', 2), c = _tv('three', 2);
      final e = _episode([a, b, c], previous: 0);
      first.differentCut(e, a);
      first.success(b, const Duration(seconds: 6), total: const Duration(hours: 1));
      await first.flush();
      expect(data.values.single, isNot(contains('secret')));
      final fresh = profile();
      await fresh.load();
      final reordered = _episode([a, c, b], previous: 0);
      expect(fresh.order(reordered, samples: {0: const VodSample(10, 40)}), [2, 1, 0]);
      expect(fresh.order(_episode([_tv('one', 3), _tv('two', 3)], previous: 0)).first, 0);
      final other = profile('other');
      await other.load();
      expect(other.order(reordered).first, 0);
      reordered.duration = 3800000;
      expect(fresh.order(reordered).first, 0);
      reordered.duration = 3600000;
      fresh.failure(b, stalled: true);
      expect(fresh.order(reordered).first, 1);
      now = now.add(const Duration(days: 31));
      expect(fresh.order(reordered).first, 0);
    },
  );

  test('cold order keeps private resolution lazy, deduplicates and preserves original indices', () {
    final q = profile();
    final file = _file('a', 1);
    final e = _episode([_tv('默认', 1), _file('b', 1, format: '4K · REMUX'), file, file, _file('c', 1)]);
    expect(q.order(e), [2, 4, 0, 1]);
    expect(e.route, 0);
    expect(e.routes.length, 5);
    final mixed = _episode([_tv('默认', 1), file, _tv('备用', 1, host: 'other.example.net')], previous: 0);
    expect(q.order(mixed), [0, 1, 2]);
    final same = _episode([_file('a', 1), _file('b', 1)], previous: 1);
    expect(q.order(same), [1, 0]);
  });

  test('fresh latency can outrank a slow cloud file but never confirms playback or leaks into history', () async {
    final q = profile();
    final e = _episode([_file('a', 1), _tv('1', 1), _tv('2', 1, host: 'fast.example.net')]);
    expect(q.order(e, samples: {1: const VodSample(400, 2100), 2: const VodSample(20, 200)}), [2, 0, 1]);
    await q.flush();
    expect(data, isEmpty);
    expect(q.order(e), [0, 1, 2]);
    q.success(e.routes[0], const Duration(seconds: 7));
    q.success(e.routes[1], const Duration(milliseconds: 520));
    expect(q.order(e), [1, 2, 0]);
  });

  test('slowdowns affect the same account and quality, independent of episode ID, member or audio', () async {
    final q = profile();
    final a = _file('slot-a', 8), b = _file('slot-b', 8);
    q.success(a, const Duration(milliseconds: 400));
    q.failure(a, stalled: true);
    q.success(b, const Duration(milliseconds: 950));
    await q.flush();
    final other = profile('viewer-two');
    await other.load();
    final next = _episode([_file('slot-a', 9), _file('slot-b', 9)]);
    expect(other.order(next), [0, 1]);
    final cold = profile();
    await cold.load();
    expect(cold.order(next), [1, 0]);
    final sameBinding = _episode([
      _file('slot-a', 10),
      _file('slot-a', 11, format: '1080P · 国语'),
      _file('slot-a', 12, format: '720P · 粤语'),
    ]);
    expect(cold.order(sameBinding), [1, 2, 0]);
    now = now.add(const Duration(days: 31));
    expect(cold.order(next), [0, 1]);
    final expired = profile();
    await expired.load();
    expect(expired.order(next), [0, 1]);
  });

  test('server, line and site remain distinct and a transient stall cools down before a decoder rejection', () async {
    final q = profile();
    q.failure(_tv('line-one', 1), unsupported: true);
    q.failure(_tv('line-two', 1), stalled: true);
    await q.flush();
    final cold = profile();
    await cold.load();
    final routes = [
      _tv('line-one', 2),
      _tv('line-two', 2),
      _tv('line-one', 2, host: 'fast.example.net'),
      _tv('line-one', 3, site: 'other-site'),
      _tv('line-three', 4),
    ];
    final e = _episode(routes, previous: 1);
    expect(cold.order(e, samples: {0: const VodSample(1, 8)}), [2, 3, 4, 1, 0]);
    now = now.add(const Duration(minutes: 8));
    expect(cold.order(e), [1, 2, 3, 4, 0]);
    cold.success(routes.first, const Duration(milliseconds: 250));
    expect(cold.order(_episode(routes)).first, 0);
    final raw = data.toString();
    for (final secret in [
      'line-one',
      'line-two',
      'secret-token',
      'secret-path',
      'owner',
      'cdn.example',
      'viewer-one',
      'hidden provider',
      'https:',
    ]) {
      expect(raw, isNot(contains(secret)));
    }
  });

  test('prior audio is preferred on fallback and successful heavy playback can overcome conservative defaults', () {
    final q = profile();
    final item = _episode([_file('a', 1), _file('b', 1, format: '1080P · 国语'), _file('c', 1)], previous: 0);
    q.failure(item.routes.first);
    expect(q.order(item), [2, 1, 0]);
    final heavy = _file('d', 1, format: '4K · AV1');
    final choices = _episode([heavy, _file('e', 1), _file('f', 1, format: '720P'), _file('g', 1, format: '8K')]);
    expect(q.order(choices), [1, 2, 0, 3]);
    q.success(heavy, const Duration(milliseconds: 430));
    expect(q.order(choices).first, 0);
  });

  test('display uses a bounded whitelist with no URL, provider or file identifiers', () async {
    final q = profile();
    final route = _file('private_account', 1, format: 'guest token XYZ /name/secret.mkv 2160P · 粤语 x265');
    expect(q.label(route, 1), '版本 2 · 4K · 粤语 · HEVC');
    expect(CinemaQuality.versionLabel(_tv('http://hidden.example/t.php?source=home', 1), 0), '版本 1');
    q.success(route, const Duration(seconds: 1));
    await q.flush();
    for (final secret in ['XYZ', 'private_account', 'file-1', 'private:', 'secret.mkv', '粤语', 'x265']) {
      expect(data.toString(), isNot(contains(secret)));
    }
  });

  test('bounded snapshot, locked vault, invalid cache, and retried writes do not block selection', () async {
    final q = profile();
    for (int i = 0; i < 300; i++) {
      q.failure(_file('binding-$i', 1), unsupported: true);
    }
    final e = _episode([_file('binding-299', 2), _file('binding-0', 2)]);
    expect(q.order(e), [1, 0]);
    offline = true;
    await q.flush();
    await q.load();
    expect(q.order(e), [1, 0]);
    offline = false;
    await q.flush();
    await q.flush();
    expect(writes, 1);
    expect((jsonDecode(data.values.single) as Map).length, 256);
    final key = data.keys.single;
    data[key] = 'invalid';
    final fresh = profile();
    await fresh.load();
    expect(fresh.order(e), [0, 1]);
    data[key] = jsonEncode({
      '0' * 64: [123, -10, 20, 32],
    });
    await fresh.load();
    expect(fresh.order(e), [0, 1]);
  });
}
