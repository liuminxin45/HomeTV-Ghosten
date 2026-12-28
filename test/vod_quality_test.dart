import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/vod_quality.dart';
import 'package:ghosten_player/pages_tv/living/vod_retry.dart';

class _Fake implements VodProbe {
  _Fake(this.callback, [this.close]);
  final Future<VodSample?> Function(Uri uri) callback;
  final void Function()? close;
  @override
  Future<VodSample?> sample(Uri uri) => callback(uri);
  @override
  void cancel() => close?.call();
}

VodEpisode episode(int n, {bool pinned = false}) => VodEpisode(
  '第$n集',
  'https://a.example.org/$n.m3u8',
  sourceId: 'A',
  primary: '一号',
  pinned: pinned,
  alternatives: [
    VodRoute('二号', 'https://a.example.org/backup/$n.m3u8', sourceId: 'A'),
    VodRoute('专线', 'https://b.example.org/$n.m3u8', sourceId: 'B'),
  ],
);

void main() {
  test('segment rate ignores TCP first burst and tiny or instant replies', () {
    expect(VodHttpProbe.transferRate(1024, 50), isNull);
    expect(VodHttpProbe.transferRate(16000, 2), isNull);
    expect(VodHttpProbe.transferRate(40000, 80), 4000);
  });

  test('each episode uses its own probes and failed playback advances even when the playlist looked good', () async {
    final quality = VodQuality();
    Future<VodSample?> fake(Uri url) async {
      if (url.path.startsWith('/backup')) return null;
      if (url.host.startsWith('a.')) return const VodSample(50, 70);
      return url.path.startsWith('/1') ? null : const VodSample(100, 240);
    }

    VodRetry plan(int i) => VodRetry(episode(i), race: VodRace(quality: quality, createProbe: () => _Fake(fake)));
    final one = plan(1);
    await one.prepare();
    expect(one.index, 0);
    one.started(const Duration(milliseconds: 360));
    one.confirm();
    final two = plan(2);
    await two.prepare();
    expect(two.index, 0);
    expect(two.advance(transient: false), isTrue);
    expect(two.index, 2);
    expect(two.episode.route, 0);
    two.confirm();
    expect(two.episode.route, 2);
    expect(quality.label(two.episode.routes.first), '近期失败');
    final three = plan(3);
    await three.prepare();
    expect(three.index, 2);
    expect(three.advance(transient: true), isTrue);
    expect(three.index, 0);
    expect(three.advance(transient: true), isTrue);
    expect(three.index, 1);
    expect(three.advance(transient: true), isFalse);
  });

  test('prefers faster server within a site; private, credentials and pinned routes are never probed', () async {
    final item = episode(1);
    final calls = <Uri>[];
    final quality = VodQuality();
    VodRace race() => VodRace(
      quality: quality,
      createProbe:
          () => _Fake((u) async {
            calls.add(u);
            return u.path.startsWith('/backup') ? const VodSample(40, 90) : const VodSample(350, 400);
          }),
    );
    item.routes.addAll(const [
      VodRoute('本地', 'https://10.0.0.2/a', sourceId: 'D'),
      VodRoute('私有', 'https://pan.example.org/a'),
      VodRoute('口令', 'https://user@pan.example.org/a', sourceId: 'E'),
    ]);
    final plan = VodRetry(item, race: race());
    await plan.prepare();
    expect(plan.index, 1);
    expect(quality.label(plan.current), '90 ms');
    expect(quality.label(item.routes.first), '400 ms');
    await VodRetry(episode(2, pinned: true), race: race()).prepare();
    expect(calls.length, 3);
  });

  test('concurrency and deadline bounded; no route is lost on cancellation or timeout', () async {
    final next = Completer<VodSample?>();
    var active = 0;
    final race = VodRace(
      quality: VodQuality(),
      budget: const Duration(milliseconds: 45),
      createProbe:
          () => _Fake((u) {
            active++;
            return next.future;
          }, () => active--),
    );
    final item = episode(3);
    for (var i = 0; i < 8; i++) {
      item.routes.add(VodRoute('备用$i', 'https://a.example.org/$i.mp4', sourceId: 'A'));
    }
    final plan = VodRetry(item, race: race);
    final future = plan.prepare();
    expect(active, 3);
    await future;
    expect(active, 0);
    final visited = {plan.index};
    while (plan.advance(transient: false)) {
      visited.add(plan.index);
    }
    expect(visited.length, item.routes.length);
    next.complete(const VodSample(1, 1));
    final pending = Completer<VodSample?>();
    final cancelled = VodRetry(episode(4), race: VodRace(createProbe: () => _Fake((u) => pending.future)));
    final selecting = cancelled.prepare();
    cancelled.cancel();
    await selecting.timeout(const Duration(milliseconds: 200));
    pending.complete(null);
    expect(cancelled.index, 0);
  });

  test('HLS probes follow one variant and one segment without accepting HTML or private targets', () async {
    final endpoint = Uri.parse('https://cdn.example.org/master.m3u8');
    var count = 0;
    Future<Uint8List> read(Uri uri, int limit) async {
      count++;
      if (uri.path == '/clip.ts') {
        expect(limit, 64 * 1024);
        return Uint8List(564)
          ..[0] = 0x47
          ..[188] = 0x47
          ..[376] = 0x47;
      }
      expect(limit, 16384);
      return utf8.encode(
        uri.path == '/master.m3u8'
            ? '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=150\nmedia.m3u8\n'
            : '#EXTM3U\n#EXTINF:2\nclip.ts\n',
      );
    }

    expect(await VodHttpProbe.inspect(endpoint, read), isTrue);
    expect(count, 3);
    expect(await VodHttpProbe.inspect(endpoint, (u, n) async => utf8.encode('<html>not a stream</html>')), isFalse);
    expect(
      await VodHttpProbe.inspect(
        endpoint,
        (u, n) async => utf8.encode('#EXTM3U\n#EXTINF:2\nhttps://127.0.0.1/one.ts\n'),
      ),
      isFalse,
    );
    expect(await VodHttpProbe.inspect(endpoint, (u, n) async => utf8.encode('....ftypisom')), isTrue);
  });

  if (const bool.fromEnvironment('VERIFY_VOD_QUALITY')) {
    test('live bounded HLS sample for each configured public provider', () async {
      final text = await File('docs/living/v132/three-sites.json').readAsString();
      final sites = (await VodBox.searchSubscription(text)).sources;
      final result = await VodBoxSearch().search(sites, '武林外传').last;
      final show = result.titles.singleWhere((t) => t.year == '2006' && t.name == '武林外传');
      final item = show.episodes[1];
      final probes = await Future.wait(
        item.routes.map((r) async {
          final probe = VodHttpProbe();
          try {
            final sample = await probe.sample(Uri.parse(r.url)).timeout(const Duration(seconds: 8));
            stdout.writeln('site ${r.label} first byte ${sample?.firstByteMs} media ${sample?.mediaMs}');
            return sample;
          } on Object catch (e) {
            stdout.writeln('probe ${r.label} exception ${e.runtimeType}');
            return null;
          } finally {
            probe.cancel();
          }
        }),
      );
      expect(probes.whereType<VodSample>(), isNotEmpty);
      final plan = VodRetry(item);
      expect(plan.needsProbe, isTrue);
      await plan.prepare();
      stdout.writeln('current ${plan.current.label} ${VodQuality.shared.label(plan.current) ?? 'unmeasured'}');
    }, timeout: const Timeout(Duration(seconds: 45)));
  }
}
