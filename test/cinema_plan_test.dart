import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema_plan.dart';
import 'package:ghosten_player/pages_tv/living/cinema_quality.dart';
import 'package:ghosten_player/pages_tv/living/quark_api.dart';
import 'package:ghosten_player/pages_tv/living/quark_index.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/vod_quality.dart';

class _Probe implements VodProbe {
  _Probe(this.sampleUri, {this.onCancel});
  final Future<VodSample?> Function(Uri) sampleUri;
  final void Function()? onCancel;
  @override
  Future<VodSample?> sample(Uri uri) => sampleUri(uri);
  @override
  void cancel() => onCancel?.call();
}

VodRoute _station(int line, int episode) =>
    VodRoute('线路$line', 'https://v$line.example.org/$episode.m3u8', sourceId: 'site');
const _a = VodRoute('1080P', 'private:q.slotA.file1');
const _b = VodRoute('1080P', 'private:q.slotB.file1');
const _secret = QuarkStream('https://lease.example.org/stream?sig=sample', {'Cookie': 'local-only'});

CinemaPlan _plan(
  List<VodRoute> routes, {
  CinemaQuality? history,
  CinemaResolver? resolve,
  VodProbe Function()? probe,
  bool preflight = false,
  Duration leaseTtl = const Duration(seconds: 75),
  int? lock,
  bool Function()? valid,
}) {
  final first = routes.first;
  final item = VodEpisode(
    '第 2 集',
    first.url,
    primary: first.name,
    sourceId: first.sourceId,
    alternatives: routes.skip(1).toList(),
  );
  final plan = CinemaPlan(
    item,
    history ?? CinemaQuality('测试成员'),
    resolve ?? (_, _) => fail('Public selection tried a private resolver'),
    valid: valid ?? () => true,
    probe: probe ?? () => fail('Non-public candidate sent to probe'),
    preflight: preflight,
    leaseTtl: leaseTtl,
    lock: lock,
  );
  addTearDown(plan.cancel);
  return plan;
}

void main() {
  testWidgets('slow lease yields to a verified same-cut prefix once and late lease cannot replace it', (t) async {
    final gate = Completer<QuarkStream>();
    QuarkTicket? old;
    final plan = _plan(
      [_a, _station(2, 1)],
      resolve: (_, ticket) {
        old = ticket;
        return gate.future;
      },
      probe: () => _Probe((_) async => const VodSample(2, 3)),
    );
    plan.item
      ..position = 61000
      ..duration = 120000;
    await plan.prepare();
    expect(plan.index, 0);
    expect(plan.hotBackup, isTrue);
    final open = plan.open();
    await t.pump(const Duration(milliseconds: 1501));
    expect((await open)?.url, _station(2, 1).url);
    expect(old!.cancelled, isTrue);
    gate.complete(_secret);
    await t.pump();
    expect(plan.index, 1);
    expect(plan.advance(), isTrue);
    expect(plan.index, 0);
  });

  test('verified cloud beats a fast prefix but never a lock', () async {
    final routes = [_station(1, 1), _a];
    final plan = _plan(
      routes,
      resolve: (_, _) async => _secret,
      probe: () => _Probe((_) async => const VodSample(4, 8)),
    );
    await plan.prepare();
    expect(plan.index, 1);
    expect((await plan.open())?.url, _secret.url);
    final locked = _plan(routes, lock: 0);
    await locked.prepare();
    expect(locked.index, 0);
  });

  test('probe budget spans origin mirrors, stall recovery retains the originals', () async {
    final hosts = <String>[];
    final plan = _plan(
      [for (var i = 0; i < 7; i++) VodRoute('a$i', 'https://a.example.net/$i.mp4', sourceId: 's$i'), _station(2, 1)],
      probe:
          () => _Probe((uri) async {
            hosts.add(uri.host);
            return const VodSample(3, 5);
          }),
    );
    await plan.prepare();
    expect(hosts.take(2), ['a.example.net', 'v2.example.org']);
    expect(plan.index, 0);
    expect(plan.advance(stalled: true), isTrue);
    expect(plan.index, 7);
    expect(plan.advance(), isTrue);
    expect(plan.index, 1);
  });

  test('seek recovery tries a different rendition within the lock without rewriting history', () async {
    const variants = ['original', 'super', 'high'];
    var calls = 0;
    final plan = _plan(
      [_a, _b],
      lock: 0,
      resolve: (route, ticket) async {
        expect(route.url, _a.url);
        expect(ticket.playback.seek, isTrue);
        expect(ticket.playback.exclude, variants.take(calls).toSet());
        return QuarkStream('https://lease.example.org/stream', const {}, rendition: variants[calls++]);
      },
    );
    plan.item
      ..position = 120000
      ..duration = 240000;
    await plan.prepare();
    for (var i = 0; i < variants.length; i++) {
      expect((await plan.open())?.rendition, variants[i]);
      expect(plan.advance(transient: true), i < 2);
    }
    expect(calls, 3);
    expect(plan.item.position, 120000);
  });

  test('only adjacent episodes in the same season are eligible for preflight', () {
    expect(consecutiveEpisodes('第 1 季 第 09 集', 'S01E10'), isTrue);
    expect(consecutiveEpisodes('EP09', '第 10 集'), isTrue);
    expect(consecutiveEpisodes('S01E09', 'S02E10'), isFalse);
    expect(consecutiveEpisodes('9', '11'), isFalse);
    expect(consecutiveEpisodes('第 9 集', '第 9 集'), isFalse);
    expect(consecutiveEpisodes('预告01', '预告02'), isFalse);
  });

  test('race samples at most six with two workers and keeps untested and inconclusive lines', () async {
    final calls = <int>[];
    var active = 0, peak = 0;
    final gate = Completer<void>();
    final routes = [for (int i = 0; i < 9; i++) _station(i, 1)];
    final plan = _plan(
      [...routes, routes.first],
      probe:
          () => _Probe((uri) async {
            final i = routes.indexWhere((r) => r.url == uri.toString());
            calls.add(i);
            if (++active > peak) peak = active;
            await gate.future;
            if (i == 0) return null;
            if (i == 1) throw StateError('temporary');
            return i == 5 ? const VodSample(10, 35) : const VodSample(210, 510);
          }, onCancel: () => active--),
    );
    final preparing = plan.prepare();
    expect(active, 2);
    gate.complete();
    await preparing;
    expect(peak, 2);
    expect(active, 0);
    expect(calls, [0, 1, 2, 3, 4, 5]);
    expect(plan.index, 5);
    expect((await plan.open())!.url, routes[5].url);
    final used = <int>{};
    while (plan.available) {
      expect(used.add(plan.index), isTrue);
      plan.advance(stalled: true);
    }
    expect(used, unorderedEquals(List.generate(9, (i) => i)));
    expect(await plan.open(), isNull);
    expect(plan.advance(), isFalse);
    expect(plan.item.route, 0);
    expect(plan.item.position, 0);
  });

  test('real stall on a fast server changes preference for the next episode, not the rest of the site', () async {
    final quality = CinemaQuality('甲');
    CinemaPlan watch(int episode) => _plan(
      [_station(0, episode), _station(1, episode)],
      history: quality,
      probe:
          () => _Probe((uri) async => uri.host.startsWith('v1.') ? const VodSample(20, 45) : const VodSample(170, 230)),
    );
    final first = watch(1);
    await first.prepare();
    expect(first.index, 1);
    quality.success(first.current, const Duration(milliseconds: 300));
    expect(first.advance(stalled: true), isTrue);
    expect(first.index, 0);
    final next = watch(2);
    await next.prepare();
    expect(next.index, 0);
    expect(next.advance(), isTrue);
    expect(next.index, 1);
  });

  test('a fast public sample can win over a pending private request without sharing any account data', () async {
    final gate = Completer<QuarkStream>();
    final sampled = <String>[];
    final tickets = <QuarkTicket>[];
    final public = _station(0, 1);
    final plan = _plan(
      [
        _a,
        _b,
        public,
        const VodRoute('legacy', 'private:dav.id', sourceId: 'site'),
        const VodRoute('local', 'https://192.168.1.4/video', sourceId: 'site'),
        const VodRoute('auth', 'https://user@protected.example.org/video', sourceId: 'site'),
        const VodRoute('manual', 'https://local.example.org/original'),
      ],
      probe:
          () => _Probe((uri) async {
            sampled.add(uri.toString());
            return const VodSample(10, 20);
          }),
      resolve: (route, ticket) {
        tickets.add(ticket);
        return gate.future;
      },
    );
    await plan.prepare();
    expect(sampled, [public.url]);
    expect(tickets, hasLength(1));
    final stream = await plan.open();
    expect(stream!.url, public.url);
    expect(stream.headers, isEmpty);
    expect(tickets.single.cancelled, isTrue);
    gate.complete(_secret);
    await Future<void>.delayed(Duration.zero);
    expect(plan.current.url, public.url);
  });

  test('refresh happens once per lease, decoder errors skip refresh and the last transient retry is bounded', () async {
    final files = <String>[];
    final plan = _plan(
      [_a, _b],
      resolve: (route, ticket) async {
        files.add(route.url);
        return _secret;
      },
    );
    await plan.prepare();
    await plan.open();
    expect(plan.advance(refresh: true), isTrue);
    await plan.open();
    expect(plan.advance(refresh: true), isTrue);
    await plan.open();
    expect(files, [_a.url, _a.url, _b.url]);
    expect(plan.advance(unsupported: true, refresh: true, transient: true), isFalse);
    final only = _plan([_station(1, 2)]);
    await only.prepare();
    expect(only.advance(transient: true), isTrue);
    expect(only.advance(transient: true), isFalse);
  });

  test('manual lock bypasses all probes and cannot switch to another account after failure', () async {
    final calls = <String>[];
    final plan = _plan(
      [_a, _b, _station(1, 1)],
      lock: 1,
      resolve: (r, t) async {
        calls.add(r.url);
        return _secret;
      },
    );
    await plan.prepare();
    expect(plan.index, 1);
    expect(plan.hasBackup, isFalse);
    expect(await plan.open(), same(_secret));
    expect(plan.advance(unsupported: true), isFalse);
    expect(calls, [_b.url]);
  });

  test('preflight lease is single use and an index change forces fresh authorization', () async {
    var count = 0;
    Future<QuarkStream> lease(VodRoute route, QuarkTicket ticket) async {
      count++;
      return QuarkStream('https://lease.example.org/$count', const {});
    }

    final fresh = _plan([_a], preflight: true, resolve: lease);
    await fresh.prepare();
    expect(fresh.stale, isFalse);
    expect((await fresh.open())!.url, endsWith('/1'));
    expect(count, 1);
    expect((await fresh.open())!.url, endsWith('/2'));
    final stale = _plan([_b], preflight: true, resolve: lease);
    await stale.prepare();
    expect(count, 3);
    final generation = QuarkIndex.changes.value;
    addTearDown(() => QuarkIndex.changes.value = generation);
    QuarkIndex.changes.value++;
    expect(stale.stale, isTrue);
    expect((await stale.open())!.url, endsWith('/4'));
    expect(count, 4);
  });

  test('expired preflight requests a new lease even when account and index are unchanged', () async {
    var calls = 0;
    final plan = _plan(
      [_a],
      preflight: true,
      leaseTtl: Duration.zero,
      resolve: (r, t) async => QuarkStream('https://lease.example.org/${++calls}', const {}),
    );
    await plan.prepare();
    expect(calls, 1);
    expect(plan.stale, isTrue);
    expect((await plan.open())!.url, endsWith('/2'));
    expect(calls, 2);
  });

  test('a mismatched episode skips the route without penalizing it in future selections', () async {
    final quality = CinemaQuality('乙');
    final plan = _plan([_a, _b], history: quality);
    await plan.prepare();
    expect(plan.index, 0);
    expect(plan.advance(incompatible: true, refresh: true), isTrue);
    expect(plan.index, 1);
    expect(quality.order(plan.item), [0, 1]);
  });

  testWidgets('preflight timeout preserves the missed candidate without marking it unhealthy', (tester) async {
    final gate = Completer<QuarkStream>();
    final quality = CinemaQuality('甲');
    final calls = <QuarkTicket>[];
    final plan = _plan(
      [_a, _b],
      preflight: true,
      history: quality,
      resolve: (r, t) {
        calls.add(t);
        return gate.future;
      },
    );
    final preparing = plan.prepare();
    await tester.pump(const Duration(seconds: 4));
    await preparing;
    expect(calls.single.cancelled, isTrue);
    expect(plan.index, 1);
    expect(quality.order(plan.item), [0, 1]);
    expect(plan.advance(unsupported: true), isTrue);
    expect(plan.index, 0);
    gate.complete(_secret);
    await tester.pump();
    expect(await plan.open(), same(_secret));
    expect(calls, hasLength(2));
  });

  test('cancel stops a pending preflight and ignores late private and public completions', () async {
    final sample = Completer<VodSample?>();
    final file = Completer<QuarkStream>();
    late QuarkTicket lease;
    var stopped = false;
    final plan = _plan(
      [_a, _station(1, 1)],
      preflight: true,
      resolve: (r, t) {
        lease = t;
        return file.future;
      },
      probe: () => _Probe((uri) => sample.future, onCancel: () => stopped = true),
    );
    final warm = plan.prepare();
    plan.cancel();
    await warm;
    expect(lease.cancelled, isTrue);
    expect(stopped, isTrue);
    file.complete(_secret);
    sample.complete(const VodSample(10, 10));
    await Future<void>.delayed(Duration.zero);
    expect(plan.active, isFalse);
    expect(plan.advance(), isFalse);
    expect(await plan.open(), isNull);
  });

  test('revocation while waiting for a private lease prevents playback and retry', () async {
    var valid = true;
    final file = Completer<QuarkStream>();
    final plan = _plan([_a, _b], valid: () => valid, resolve: (r, t) => file.future);
    await plan.prepare();
    final pending = plan.open();
    valid = false;
    file.complete(_secret);
    expect(await pending, isNull);
    expect(plan.advance(), isFalse);
    expect(await plan.open(), isNull);
  });

  test('edition boundaries apply before any preflight including across equivalent labels', () async {
    final leases = <String>[];
    final plan = _plan(
      [
        const VodRoute('导演版', 'private:q.one.director'),
        const VodRoute('院线版', 'private:q.two.cinema'),
        const VodRoute("director's cut", 'private:q.three.director'),
        _station(1, 1),
      ],
      preflight: true,
      resolve: (r, t) async {
        leases.add(r.url);
        return _secret;
      },
    );
    await plan.prepare();
    expect(plan.index, 0);
    expect(plan.advance(stalled: true), isTrue);
    expect(plan.index, 2);
    await plan.open();
    expect(plan.advance(stalled: true), isFalse);
    expect(leases, ['private:q.one.director', 'private:q.three.director']);
  });

  test('learned mismatch is excluded on resume, unlockable by deliberate start over', () async {
    final q = CinemaQuality('edition');
    final item = VodEpisode('第1集', _a.url, position: 15000, duration: 60000);
    q.differentCut(item, item.routes.first);
    CinemaPlan make(bool restart) =>
        CinemaPlan(item, q, (r, t) async => _secret, valid: () => true, fromStart: restart);
    final resume = make(false);
    await resume.prepare();
    expect(resume.available, isFalse);
    expect(resume.incompatible, isTrue);
    final restart = make(true);
    await restart.prepare();
    expect(restart.available, isTrue);
    expect(item.position, 15000);
  });

  test('preflight starts two public probes, revocation prevents starting later work', () async {
    var allowed = true;
    var calls = 0;
    final signal = Completer<void>();
    final plan = _plan(
      [for (var i = 0; i < 8; i++) _station(i, 1)],
      preflight: true,
      valid: () => allowed,
      probe:
          () => _Probe((uri) async {
            calls++;
            await signal.future;
            return const VodSample(5, 6);
          }),
    );
    final pending = plan.prepare();
    expect(calls, 2);
    allowed = false;
    signal.complete();
    await pending;
    expect(calls, 2);
    expect(await plan.open(), isNull);
    expect(plan.item.position, 0);
  });

  test('measured congestion and repeated failures matter after one recovery', () async {
    final q = CinemaQuality('history');
    final item = _plan([_station(0, 1), _station(1, 1)]).item;
    expect(q.order(item, samples: const {0: VodSample(15, 100, prefixKbps: 300), 1: VodSample(25, 130)}), [1, 0]);
    for (var i = 0; i < 4; i++) {
      q.failure(item.routes.first);
      q.success(item.routes.first, const Duration(milliseconds: 500));
      q.success(item.routes.last, const Duration(milliseconds: 500));
    }
    expect(q.order(item), [1, 0]);
  });
}
