// Opt-in Stage 3.10.0 diagnostic. No account, media storage, application state or audio output.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/vod_quality.dart';

void emit(List<Object?> v) =>
    File(Platform.environment['GHOSTEN_310_COUNTERS']!).writeAsStringSync('${jsonEncode(v)}\n', mode: FileMode.append);
String err(Object e) => e.runtimeType.toString();
final skip = RegExp(
  '擦边|情色|成人|花絮|预告|解说|录屏|片段|音乐|歌曲|弹唱|舞蹈|演唱|混剪|剪辑|短剧包|推广|性感|热舞|电影解说|搬运|影视解说|直播|花絮|拍摄技巧|教程|配音|有声书|翻唱|MV|片尾曲|片头曲|主题曲|广播剧',
  caseSensitive: false,
);

final series = '执笔 有花在洲 时限三天爱上我 盲心千金 心动的他 卿卿三思 以爱为契 千年情劫 噬心 前男友成了我上司'.split(' ');
String canonical(String t) => t.replaceAll(RegExp(r'[\s·.()（）]|(?:19|20)\d\d|第一季|第1季|完整版'), '');
int? number(String label) => episodeNumber(label.replaceAll(RegExp(r'(?:已?完结|大结局|收官)\s*$'), '').trim())?.number;
Future<void> run() async {
  final cfg = File('docs/living/v132/three-sites.json');
  if (!Platform.environment.containsKey('GHOSTEN_310_COUNTERS') ||
      sha256.convert(await cfg.readAsBytes()).toString() !=
          '7ffb211b37c575309b9560014dee0483835dc14a1e1484b62f99ed700724d780') {
    throw StateError('run via tools/short_drama_310_probe.py');
  }
  final data = jsonDecode(await cfg.readAsString()) as Map<String, dynamic>;
  final sets = (data['sites'] as List<dynamic>).cast<Map<String, dynamic>>();

  final cdns = <String, int>{};
  final clients = List.generate(sets.length, (_) => HttpClient()..connectionTimeout = const Duration(seconds: 5));
  Future<Map<int, List<Uri>>> fetch(int j, int i) async {
    final api = Uri.parse(sets[j]['api'] as String);
    final ep = api.replace(queryParameters: {...api.queryParameters, 'ac': 'detail', 'pg': '1', 'wd': series[i]});
    final req = await clients[j].getUrl(ep);
    req.followRedirects = false;
    final res = await req.close().timeout(const Duration(seconds: 9));
    if (res.statusCode != 200) {
      await res.drain();
      throw const HttpException('status');
    }
    final body = BytesBuilder(copy: false);
    await for (final part in res.timeout(const Duration(seconds: 9))) {
      if (body.length + part.length > 2097152) throw const FormatException('large');
      body.add(part);
    }
    final page = VodSource.parse(utf8.decode(body.takeBytes()), address: api.toString(), id: 'p');
    final title =
        page.titles
            .where((v) => canonical(v.name) == series[i] && !skip.hasMatch(v.name) && v.episodes.length >= 5)
            .firstOrNull;
    final result = <int, List<Uri>>{};
    final seen = <String>{};
    if (title == null) return result;
    var unparsed = 0;
    for (final part in title.episodes) {
      final id = number(part.name);
      if (id == null || id < 1 || id > 300) {
        unparsed++;
        continue;
      }
      for (final r in part.routes) {
        final u = Uri.tryParse(r.url);
        if (u == null || u.scheme != 'https' || !u.path.toLowerCase().endsWith('.m3u8')) continue;
        if (!seen.add(u.toString())) continue;
        result.putIfAbsent(id, () => []).add(u);
        cdns.putIfAbsent(u.host, () => cdns.length + 1);
      }
    }
    emit([
      'catalogue',
      i + 1,
      j + 1,
      title.episodes.length,
      result.length,
      unparsed,
      result.keys.fold<int>(0, (a, b) => b > a ? b : a),
      result.values.where((v) => v.length > 1).length,
    ]);
    return result;
  }

  Future<void> check(int i, int position, List<(int, Uri)> options) async {
    int n = 0;
    for (final (site, uri) in options.take(2)) {
      var pl = 0;
      final probe = VodHttpProbe();
      probe.onPlaylist = (_) {
        pl++;
      };
      final watch = Stopwatch()..start();
      bool ok = false;
      int? first, media, kbps;
      String state = 'miss';
      try {
        final r = await probe.sample(uri).timeout(const Duration(seconds: 10));
        ok = r != null;
        first = r?.firstByteMs;
        media = r?.mediaMs;
        kbps = r?.prefixKbps;
        if (ok) state = 'prefix';
      } catch (e) {
        state = err(e);
      } finally {
        probe.cancel();
      }
      emit([
        'segment',
        i + 1,
        position,
        site + 1,
        cdns[uri.host],
        ++n,
        state,
        pl,
        watch.elapsedMilliseconds,
        first,
        media,
        kbps,
      ]);
      if (ok) return;
    }
  }

  try {
    for (var i = 0; i < series.length; i++) {
      final candidates = <(int, Map<int, List<Uri>>)>[];
      final rr = await Future.wait(
        List.generate(3, (j) async {
          try {
            return (j, await fetch(j, i));
          } catch (e) {
            emit(['searchError', i + 1, j + 1, err(e)]);
            return (j, <int, List<Uri>>{});
          }
        }),
      );
      for (final r in rr) {
        if (r.$2.length >= 5) candidates.add(r);
      }
      if (candidates.isEmpty) {
        emit(['noSeries', i + 1]);
        continue;
      }
      final counts = <int, int>{};
      for (final (_, episodes) in candidates) {
        final max = episodes.keys.reduce((a, b) => a > b ? a : b);
        counts[max] = (counts[max] ?? 0) + 1;
      }
      final last = [24, 28, 24, 30, 20, 24, 24, 22, 22, 24][i];
      final picks = [1, 2, 3, (last + 1) ~/ 2, last];
      emit(['series', i + 1, candidates.length, counts.length, last, counts[last] ?? 0]);
      if (!counts.containsKey(last)) {
        emit(['noSeries', i + 1]);
        continue;
      }
      int q = 0;
      Future<void> work() async {
        while (q < picks.length) {
          final at = q++;
          final pos = picks[at];
          final plans = <(int, Uri)>[];
          final hosts = <String>{};
          for (int m = 0; m < candidates.length; m++) {
            final f = candidates[(m + i + at) % candidates.length];
            if (!f.$2.containsKey(last) || f.$2.keys.any((n) => n > last)) continue;
            final route = f.$2[pos]?.firstOrNull;
            if (route != null && hosts.add(route.host)) plans.add((f.$1, route));
          }
          if (plans.isEmpty) {
            emit(['absent', i + 1, pos]);
            continue;
          }
          await check(i, pos, plans);
        }
      }

      await Future.wait([work(), work()]);
    }
  } finally {
    for (final c in clients) {
      c.close(force: true);
    }
  }
  emit(['done', cdns.length]);
}

void main() {
  test('public short series endpoints only', run, timeout: const Timeout(Duration(minutes: 16)));
}
