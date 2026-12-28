import 'dart:async';
import 'dart:convert';

import 'agent_client.dart';
import 'naming_index.dart';
import 'search_titles.dart';
import 'watch_hub.dart' show DiscoverTitle;

final _job = RegExp(r'^s_[0-9a-f]{32}$');
final _nonTitle = RegExp(r'\.(?:[a-z]{2,}|mp4|m3u8|7z)\b|来自[：:]分享', caseSensitive: false);
final _word = RegExp(r'[A-Za-z0-9\u3400-\u9fff]');

bool canLookUpTitle(Object? text) =>
    text is String && safeFragment(text, 64) && _word.hasMatch(text) && !_nonTitle.hasMatch(text);

/// A hint never supplies a URL, route, playback state or persisted alias.
/// Selection starts a regular search with the approved public spellings.
final class TitleHint {
  const TitleHint._(this.title, this.aliases, this.year, this.series, this.summary, this.key, this.poster);
  final String key, poster;

  final String title, summary;
  final List<String> aliases;
  final int year;
  final bool series;

  static TitleHint? parse(Object? row) {
    if (row is! Data) return null;
    final name = row['title'], year = row['year'], type = row['type'], names = row['aliases'];
    if (name is! String ||
        !canLookUpTitle(name) ||
        year is! int ||
        year < 1888 ||
        year > 2100 ||
        (type != 'movie' && type != 'series') ||
        names is! List ||
        names.length > 4) {
      return null;
    }
    final aliases = names.whereType<String>().where(canLookUpTitle).toSet()..remove(name);
    final summary = row['summary'];
    return TitleHint._(
      name,
      List.unmodifiable(aliases),
      year,
      type == 'series',
      summary is String && safeFragment(summary, 140) ? summary : '',
      row['key'] is String && RegExp(r'^[A-Za-z0-9._-]{1,96}$').hasMatch(row['key'] as String)
          ? row['key'] as String
          : '',
      row['poster'] is String ? DiscoverTitle.art(row['poster'] as String) : '',
    );
  }
}

typedef FilmLookup =
    Future<List<TitleHint>> Function(Data request, String owner, bool Function() active, void Function(String) stage);

bool validMovieInput(String text) =>
    safeFragment(text, 160) &&
    _word.hasMatch(text) &&
    !_nonTitle.hasMatch(text) &&
    !RegExp(r'网盘|文件夹|相册|账号|密码|转存|口令|下载地址|手机号|本地文件|私密|取消查询').hasMatch(text);

/// A film request is constructed from a final utterance or an explicit public submission.
/// No screen, file name, playback history or other private context is included.
Data? movieRequest(String text, {Data? hints, Data? previous, List<TitleHint> visible = const []}) {
  final q = text.trim().replaceAll(RegExp(r'[?？]+$'), '').trim();
  if (!validMovieInput(q) || RegExp(r'^(?:不要|不想|别搜|别找|取消|停止|退出)|^[“《].+[》”]$').hasMatch(q)) return null;
  final follow =
      previous != null &&
      RegExp(r'^(?:不是|不对|不太对|换一批|换几部|再来|再换|还有吗|都不是|是.+(?:版|拍的|年的|导演|演的)|我记得还有|还有一个|只要|要老版|那部是)').hasMatch(q);
  if (!follow && RegExp(r'《[^》]+》').hasMatch(q)) return null;
  final description = RegExp(
    r'剧情是|记不清|想不起|记不住|忘了片名|名字忘了|不记得名字|叫什么|那部.{3,}|有一部|有个.{2,}(?:人|男|女|小孩)|梦里|梦中梦|记忆.{0,5}分开|有个镜头|有一句台词|故事里|讲的是|好像是|那个.{4,}(?:剧|电影|片|的)|回家就忘|卧底.{0,8}(?:天台|警察)',
  ).hasMatch(q);
  final person = RegExp(r'共同出演|合作过|一起演|演过|主演的|执导的|拍过|演的.{0,10}(?:剧|电影|片)|导演的|两个人演').hasMatch(q);
  final preferred = RegExp(
    r'推荐|几部|几档|来点|换一批|近.{0,2}年.{0,12}(?:电影|剧|片)|(?:高分|经典|好看|最新|悬疑|爱情|科幻|古装|喜剧|动作|动画|动漫|国产|犯罪|纪录|恐怖|冒险|文艺|战争)(?:的|类)?(?:电影|剧集|电视剧|片|剧|综艺)$',
  ).hasMatch(q);
  final model = hints?['mode'];
  final mode =
      follow
          ? previous['mode']
          : description
          ? 'clues'
          : person
          ? 'people'
          : preferred
          ? 'discover'
          : const ['clues', 'people', 'discover'].contains(model)
          ? model
          : null;
  if (mode == null) return null;
  final more = RegExp(r'^(换一批|换几部|再来几部|再换|还有吗|都不是)$').hasMatch(q);
  final combined = follow ? (more ? previous['query'] as String : "${previous['query']}，$q") : q;
  if (!validMovieInput(combined)) return null;
  List<String> parts(String name, int max) {
    final raw = hints?[name];
    final prior = follow && previous[name] is List ? (previous[name] as List).whereType<String>() : const <String>[];
    if (raw is! String || raw.isEmpty) return prior.toList();
    return [...prior, ...raw.split(RegExp('[、,，]'))]
        .map((s) => s.trim())
        .where((s) => s.length <= 30 && canLookUpTitle(s) && (name == 'terms' || combined.contains(s)))
        .toSet()
        .take(max)
        .toList();
  }

  final people = parts('people', 3);
  final terms = parts('terms', 8);
  final director = parts('director', 1).firstOrNull ?? (follow ? previous['director'] as String? : null);
  final excluded = <String>{
    if (follow) ...?(previous['exclude'] as List?)?.whereType<String>(),
    if (follow && RegExp(r'换|再来|都不是|还有吗').hasMatch(q)) ...visible.map((h) => h.key).where((s) => s.isNotEmpty),
    if (follow && RegExp(r'^(不对|不是)').hasMatch(q) && visible.isNotEmpty && visible.first.key.isNotEmpty)
      visible.first.key,
  };
  return {
    'mode': mode,
    'query': combined,
    if (people.isNotEmpty) 'people': people,
    if (director != null) 'director': director,
    if (terms.isNotEmpty) 'terms': terms,
    if (excluded.isNotEmpty) 'exclude': excluded.toList().reversed.take(12).toList().reversed.toList(),
  };
}

Future<Data?> _ownerPair(String owner) async {
  final raw = await NamingIndex.storage.invokeMethod<String>('pair');
  if (raw == null) return null;
  final pair = jsonDecode(raw) as Data;
  return pair['owner'] == owner ? pair : null;
}

Future<bool> hasTitlePair(String owner) async {
  try {
    return await _ownerPair(owner) != null;
  } on Object {
    return false;
  }
}

/// Owner and current pairing are rechecked even on a positive cache hit.
final class TitleHintCache {
  TitleHintCache({DateTime Function()? now}) : _now = now ?? DateTime.now;
  final DateTime Function() _now;
  static const capacity = 16;
  final _items = <String, (DateTime, List<TitleHint>)>{};
  (String, String)? _scope;
  String _key(String owner, String grant, String query) {
    if (_scope != (owner, grant)) {
      _items.clear();
      _scope = (owner, grant);
    }
    final now = _now();
    _items.removeWhere((_, e) => !e.$1.isAfter(now));
    return query.trim().toLowerCase();
  }

  List<TitleHint>? get(String owner, String grant, String query) {
    final key = _key(owner, grant, query);
    final entry = _items.remove(key);
    if (entry == null) return null;
    _items[key] = entry;
    return entry.$2;
  }

  void put(String owner, String grant, String query, List<TitleHint> hits) {
    if (hits.isEmpty) return;
    final key = _key(owner, grant, query);
    _items.remove(key);
    if (_items.length >= capacity) _items.remove(_items.keys.first);
    _items[key] = (_now().add(const Duration(minutes: 30)), List.unmodifiable(hits));
  }
}

final _cache = TitleHintCache();

Future<List<TitleHint>> findPairedMovies(
  Data request,
  String owner,
  bool Function() active,
  void Function(String) stage,
) async {
  final query = request['query'];
  if (!active() ||
      query is! String ||
      (request.containsKey('mode') ? !validMovieInput(query) : !canLookUpTitle(query))) {
    return const [];
  }
  final pair = await _ownerPair(owner);
  if (pair == null || !active()) throw const FormatException();
  final api = AgentTransport(pair);
  try {
    final flags = await api.capabilities();
    if (flags['grantRef'] != api.grant ||
        flags['movies35'] != true ||
        flags['titles'] != true ||
        flags['metadata'] != true) {
      throw const FormatException();
    }
    Future<bool> authorized() async => (await _ownerPair(owner))?['grantRef'] == api.grant && active();
    if (!await authorized()) return const [];
    final key = jsonEncode(request);
    final hit = _cache.get(owner, api.grant, key);
    if (hit != null) return hit;
    final result = await pollTitles(
      query,
      active,
      (path, payload) => api.call('POST', path, payload),
      request: request,
      onStage: stage,
    );
    if (!await authorized()) return const [];
    _cache.put(owner, api.grant, key, result);
    return result;
  } finally {
    api.client.close(force: true);
  }
}

final class TitleLookupIncomplete implements Exception {
  const TitleLookupIncomplete();
}

Future<List<TitleHint>> pollTitles(
  String query,
  bool Function() active,
  Future<Data> Function(String path, Data payload) post, {
  Data? request,
  void Function(String)? onStage,
  Duration interval = const Duration(milliseconds: 90),
  Duration timeout = const Duration(seconds: 130),
}) async {
  if (!active() || (request?['mode'] != null ? !validMovieInput(query) : !canLookUpTitle(query))) return const [];
  final elapsed = Stopwatch()..start();
  final started = await post('search', request ?? {'query': query}).timeout(timeout);
  final id = started['id'];
  if (id is! String || !_job.hasMatch(id)) throw const FormatException();
  var finished = false;
  try {
    if (started['status'] != 'pending') throw const FormatException();
    while (active()) {
      final left = timeout - elapsed.elapsed;
      if (left <= Duration.zero) throw TimeoutException('search');
      final rate =
          interval == Duration.zero || elapsed.elapsedMilliseconds < 300
              ? interval
              : Duration(milliseconds: elapsed.elapsedMilliseconds < 3000 ? 280 : 950);
      await Future<void>.delayed(rate < left ? rate : left);
      if (!active()) break;
      final remaining = timeout - elapsed.elapsed;
      if (remaining <= Duration.zero) throw TimeoutException('search');
      final update = await post('search/poll', {'id': id}).timeout(remaining);
      if (update['id'] != id) throw const FormatException();
      if (update['status'] == 'pending') {
        if (active() && const ['local', 'sources', 'codex'].contains(update['stage'])) {
          onStage?.call(update['stage'] as String);
        }
        continue;
      }
      final items = update['items'];
      if (update['status'] == 'failed') {
        finished = true;
        throw const TitleLookupIncomplete();
      }
      if (update['status'] != 'done' || items is! List || items.length > 5) throw const FormatException();
      finished = true;
      if (!active()) return const [];
      final seen = <(String, int, bool)>{};
      return [
        for (final item in items.map(TitleHint.parse).whereType<TitleHint>())
          if (seen.add((item.key.isEmpty ? item.title : item.key, item.year, item.series))) item,
      ];
    }
    return const [];
  } finally {
    if (!finished) {
      try {
        await post('search/cancel', {'id': id}).timeout(const Duration(seconds: 2));
      } on Object {
        /* The paired PC also expires the request. */
      }
    }
  }
}

/// Expand submitted text exclusively from the public dictionary.
Future<void> warmPublicSpellings(
  String query,
  bool Function() active,
  Future<void> Function(String) submit, {
  Future<List<String>> Function(String) resolve = searchTitles,
}) async {
  if (!active() || query.length < 2 || !canLookUpTitle(query)) return;
  List<String> spellings;
  try {
    spellings = await resolve(query).timeout(const Duration(seconds: 3));
  } on Object {
    spellings = const [];
  }
  final names = spellings.where((s) => s.length >= 2 && canLookUpTitle(s)).toSet();
  if (names.isEmpty) names.add(query);
  for (final name in names.take(2)) {
    if (!active()) return;
    await submit(name);
  }
}

Future<void> warmQuark(String query, String owner, bool Function() active) async {
  if (!active() || query.length < 2 || !canLookUpTitle(query)) return;
  try {
    final pair = await _ownerPair(owner);
    if (pair == null || !active()) return;
    final api = AgentTransport(pair);
    try {
      final caps = await api.capabilities();
      if (caps['pan30'] != true || caps['grantRef'] != api.grant || !active()) return;
      await warmPublicSpellings(query, active, (name) async {
        if ((await _ownerPair(owner))?['grantRef'] != api.grant || !active()) return;
        await api.call('POST', 'rescue/warm', {'query': name});
      });
    } finally {
      api.client.close(force: true);
    }
  } on Object {
    /* Warmup is optional. */
  }
}
