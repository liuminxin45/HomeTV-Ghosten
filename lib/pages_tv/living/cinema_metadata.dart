import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'episode_inventory.dart';
import 'media_text.dart';
import 'naming_index.dart' show Data, safeFragment, tag;
import 'public_catalog.dart';
import 'public_releases.dart';
import 'series_images.dart';
import 'trial.dart';
import 'vod_library.dart';

typedef CatalogGet = Future<Data> Function(Uri uri);
typedef MovieQuery = ({String title, bool series, String year});
typedef _Selection = ({Data? hit, bool ambiguous});

/// Catalog data is display-only. Never import playback URLs, episode lists,
/// arbitrary image hosts or client headers from a metadata provider.
final class CinemaMetadata {
  CinemaMetadata(
    this.member, {
    CatalogGet? fetch,
    DateTime Function()? clock,
    Future<PublicCatalog> Function()? catalog,
  }) : _fetch = fetch ?? _download,
       _supplement = catalog == null && fetch == null,
       _catalog = catalog ?? (fetch == null ? loadPublicCatalog : null),
       _clock = clock ?? DateTime.now;
  final String member;
  final bool _supplement;
  static const _policy = 24;
  final _series = <String, List<Data>>{};
  static final _counter = RegExp(r'^[0-9]{1,4}$');
  static String? _count(Object? value) => _counter.hasMatch('$value') && int.parse('$value') > 0 ? '$value' : null;
  static bool _airing(Data card) {
    final total = int.tryParse('${card['episodeTotal']}');
    final updated = int.tryParse('${card['episodeUpdated']}');
    return total != null && updated != null && updated < total;
  }

  final CatalogGet _fetch;
  final Future<PublicCatalog> Function()? _catalog;
  PublicCatalog _bundle = PublicCatalog.empty;
  final _fallback = <String, VodTitle?>{};
  final DateTime Function() _clock;
  static const _vault = MethodChannel('living/vault');
  String get _key => 'art.v1.${tag(member)}';
  final Map<String, Data> _saved = {};
  final Map<String, VodTitle> _cards = {};
  final _list = <String, Map<String, Data>>{};
  int _page = 0;
  int _pauseUntil = 0;
  int get _now => _clock().millisecondsSinceEpoch;
  int _after(Duration duration) => _now + duration.inMilliseconds;
  static const _provider = '360影视';
  static const _pages = [
    (2, 'rankhot'),
    (1, 'rankhot'),
    (2, 'rankpoint'),
    (4, 'rankhot'),
    (3, 'rankhot'),
    (1, 'rankpoint'),
  ];
  static final _titleChars = RegExp(r'^[\u3400-\u9fffA-Za-z0-9 ·：:！!？\-，,、（）()]+$');
  static final _reject = RegExp(
    r'网盘|分享|链接|下载|提取|私人|剪辑|群聊|同学|录像|压缩|合集|全集|全\d+集|S\d+E\d+|(?:1080|2160|720)p|BluRay|WEB-DL|[0-9]{5,}',
    caseSensitive: false,
  );

  static String key(MovieQuery q) => jsonEncode([_norm(q.title), q.series, q.year]);
  static MovieQuery query(VodTitle t) => (title: t.name.split(' · ').first.trim(), series: t.series, year: t.year);
  static bool validTitle(String s) =>
      safeFragment(s, 48) &&
      _titleChars.hasMatch(s) &&
      !_reject.hasMatch(s) &&
      !specialMedia.hasMatch(s) &&
      RegExp(r'[\u3400-\u9fffA-Za-z]').hasMatch(s);
  static String _norm(String s) => catalogName(s);

  static Future<Data> _download(Uri url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final request = await client.getUrl(url).timeout(const Duration(seconds: 5));
      request.followRedirects = false;
      request.headers.set('Accept', 'application/json');
      final response = await request.close().timeout(const Duration(seconds: 5));
      if (response.statusCode != 200 || response.contentLength > 1536 * 1024) throw const FormatException();
      final bytes = BytesBuilder(copy: false);
      await for (final c in response.timeout(const Duration(seconds: 4))) {
        if (bytes.length + c.length > 1536 * 1024) throw const FormatException();
        bytes.add(c);
      }
      return await compute(_decode, bytes.takeBytes());
    } finally {
      client.close(force: true);
    }
  }

  static Data _decode(Uint8List data) => jsonDecode(utf8.decode(data)) as Data;

  static String? picture(Object? raw) {
    if (raw is! String || raw.length > 450 || raw.contains(r'\')) return null;
    final uri = Uri.tryParse(raw.startsWith('//') ? 'https:$raw' : raw);
    if (uri == null ||
        !const ['http', 'https'].contains(uri.scheme) ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.path.length < 5) {
      return null;
    }
    // Only the exact CDN URLs in the signed offline film snapshot.
    if (uri.host == 'm.media-amazon.com' && seriesImages.containsKey(raw)) return raw;
    if (uri.host == 'static.tvmaze.com' &&
        RegExp(r'^/uploads/images/(?:original_untouched|medium_portrait)/\d+/\d+\.jpg$').hasMatch(uri.path)) {
      return uri.replace(scheme: 'https').toString();
    }
    if (!RegExp(
      r'^(?:(?:p[0-9]*|p\.ssl|hao[0-9]+)\.qhimg\.com|pic[0-9]+\.iqiyipic\.com|s[0-9]+m[0-9]+\.fenxi\.com|i[0-9]+\.hdslb\.com|[0-9]+img\.mgtv\.com|puui\.qpic\.cn)$',
    ).hasMatch(uri.host)) {
      return null;
    }
    if (!RegExp(r'^/[a-zA-Z0-9_./\-]+$').hasMatch(uri.path)) return null;
    return uri.replace(scheme: 'https').toString();
  }

  static String _text(Object? raw, [int max = 80]) {
    if (raw is List) raw = raw.whereType<String>().take(5).join(' / ');
    if (raw is! String) return '';
    final s = raw.replaceAll(RegExp(r'<[^>]*>'), '').replaceAll(RegExp(r'[\s\x00-\x1f]+'), ' ').trim();
    if (RegExp('https?://|www[.]|二维码|加群|提取码|公众号|添加微信', caseSensitive: false).hasMatch(s)) return '';
    return s.length <= max ? s : String.fromCharCodes(s.runes.take(max));
  }

  static String _year(Object? v) => RegExp(r'^(?:19|20)\d\d').firstMatch('$v')?.group(0) ?? '';
  static Data? _row(Data r, {int? category}) {
    final cat = category ?? int.tryParse('${r['cat_id']}');
    final id = r[category == null ? 'en_id' : 'id'];
    if (!const [1, 2, 3, 4].contains(cat) || id is! String || !RegExp(r'^[a-zA-Z0-9_-]{3,64}$').hasMatch(id)) {
      return null;
    }
    final title = _text(r['titleTxt'] ?? r['title']);
    if (title.isEmpty) return null;
    // Providers occasionally join the update counter of a remake to a
    // different production. Never promote an internally inconsistent row.
    final total = int.tryParse(_count(r['total']) ?? '');
    final released = int.tryParse(_count(r['upinfo']) ?? '');
    if (cat == 2 && total != null && released != null && released > total) return null;
    final score = double.tryParse('${r['score'] ?? r['doubanscore']}');
    final vertical = picture(r['cdnvcover']);
    final image = vertical ?? picture(r['cdncover']) ?? picture(r['cover']);
    final wide = picture(r['cdn_h_cover']) ?? (vertical != null ? picture(r['cdncover']) : null);
    return {
      'providerId': id,
      if (cat == 2) ...{
        if (_count(r['total']) case final total?) 'episodeTotal': total,
        if (_count(r['upinfo']) case final updated?) 'episodeUpdated': updated,
      },
      'cat': '$cat',
      'title': title,
      'year': originalYear('cn.$cat.$id', title, _year(r['year'] ?? r['pubdate'])),
      if (image != null) 'poster': image,
      if (wide != null && wide != image) 'backdrop': wide,
      'description': _text(r['description'] ?? r['comment'], 4096),
      'genre': _text(r['tag'] ?? r['moviecategory'] ?? r['moviecat'] ?? const {3: '综艺', 4: '动漫'}[cat]),
      'region': _text(r['area']),
      'actors': _people(r['actList'] ?? r['actor']),
      'director': _people(r['dirList'] ?? r['director']),
      if (score != null && score > 0 && score <= 10) 'rating': score.toStringAsFixed(1),
    }..removeWhere((k, v) => v == '');
  }

  static _Selection _choose(MovieQuery q, Iterable<Data> rows, [List<Data>? alternatives]) {
    final hits = <String, Data>{};
    final title = _norm(q.title);
    for (final r in rows) {
      if (_norm(r['title'] as String) != title) continue;
      if ((r['cat'] != '1') != q.series) continue;
      if (q.year.isNotEmpty && q.year != r['year']) continue;
      final key = '${r['cat']}:${r['providerId']}';
      hits[key] = {...?hits[key], ...r};
    }
    if (hits.length > 1) alternatives?.addAll(hits.values.take(5));
    return (hit: hits.length == 1 ? hits.values.single : null, ambiguous: hits.length > 1);
  }

  Iterable<Data> _bundled(String title) sync* {
    // Additional release metadata wins over a plain image from the same ID.
    for (final e in _bundle.find(title)) {
      final card = _row({'id': e.id, 'title': e.title, 'year': e.year, 'cover': e.poster}, category: e.category);
      if (card != null) yield card;
    }
    yield* _series[_norm(title)] ?? const <Data>[];
  }

  Future<_Selection> _lookup(MovieQuery q, List<Data> choices) async {
    final json = await _fetch(Uri.https('api.so.360kan.com', '/index', {'kw': q.title}));
    final result = json['data'] as Data?;
    final group = result?['longData'] as Data?;
    if (json['code'] == 0 && result != null && group == null) return (hit: null, ambiguous: false);
    final raw = group?['rows'];
    if (raw is! List) throw const FormatException();
    return _choose(q, raw.whereType<Data>().take(50).map((r) => _row(r)).whereType<Data>(), choices);
  }

  Future<Data> _detail(Data card) async {
    final raw = await _fetch(
      Uri.https('api.web.360kan.com', '/v1/detail', {'cat': card['cat'] as String, 'id': card['providerId'] as String}),
    );
    final info = raw['data'];
    if (info is! Data || _norm(_text(info['title'])) != _norm(card['title'] as String)) return card;
    if (info['ent_id'] != null && info['ent_id'].toString() != card['providerId']) return card;
    final detailYear = originalYear(
      "cn.${card['cat']}.${card['providerId']}",
      card['title'] as String,
      _year(info['pubdate']),
    );
    if (detailYear.isNotEmpty && card['year'] != null && detailYear != card['year']) return card;
    final result = Data.of(card);
    final details = _row({...info, 'id': card['providerId']}, category: int.parse(card['cat'] as String));
    final total = int.tryParse(_count(info['total']) ?? '');
    final released = int.tryParse(_count(info['upinfo']) ?? '');
    if (total != null && released != null && released > total) return {...card, 'conflict': true};
    if (details != null) {
      for (final e in details.entries) {
        final previous = result[e.key];
        final complete =
            const {'description', 'actors', 'director'}.contains(e.key) &&
            previous is String &&
            e.value is String &&
            (e.value as String).length > previous.length;
        if (complete || e.key == 'episodeTotal' || e.key == 'episodeUpdated') {
          result[e.key] = e.value;
        } else {
          result.putIfAbsent(e.key, () => e.value);
        }
      }
    }
    final sites = info['playlinksdetail'];
    if (sites is Map) {
      for (final r in sites.values.whereType<Data>()) {
        final image = picture(r['cdn_h_cover']);
        if (image != null) {
          result['backdrop'] = image;
          break;
        }
      }
    }
    final episodes = info['allepidetail'];
    if (result['backdrop'] == null && episodes is Map) {
      for (final r in episodes.values.whereType<List<dynamic>>().expand((v) => v.whereType<Data>().take(3))) {
        final image = picture(r['v_cover']);
        if (image != null) {
          result['backdrop'] = image;
          break;
        }
      }
    }
    return result;
  }

  // Credits are an ordered list. Cutting a joined list by UTF-16 length can
  // create a fictional last actor. Keep only whole, clean names.
  static String _people(Object? raw) {
    final parts =
        raw is List
            ? raw.whereType<String>()
            : raw is String
            ? raw.split(RegExp(r'[,，、/／|;；]'))
            : const <String>[];
    final people = <String>{};
    for (final name in parts.take(160)) {
      final safe = _text(name, 64);
      if (safe.isNotEmpty && safe.length <= 54 && !const {'无', '未知', '暂无', 'null', '…', '...'}.contains(safe)) {
        people.add(safe);
      }
    }
    return people.join(' / ');
  }

  static bool _usable(Data r) => r['title'] is String && r['providerId'] is String && r['cat'] is String;
  static VodTitle _card(Data info) => VodTitle(
    info['title'] as String,
    [],
    id: 'catalog.${(info['source'] as String?)?.toLowerCase() ?? '360'}.${info['cat']}.${info['providerId']}',
    year: info['year'] as String? ?? '',
    poster: picture(info['poster']),
    category: info['genre'] as String? ?? '',
    description: info['description'] as String? ?? '',
    rating: info['rating'] as String? ?? '',
    info: {
      for (final k in [
        'actors',
        'region',
        'director',
        'fetched',
        'year',
        'episodeTotal',
        'episodeUpdated',
        'seasonSizes',
      ])
        if (info[k] is String) k: info[k] as String,
      if (picture(info['backdrop']) case final image?) 'backdrop': image,
      'language': 'zh',
      'catalog': info['source'] as String? ?? _provider,
    },
  );
  static bool external(VodTitle t) =>
      (t.id.startsWith('catalog.360.') && t.info['catalog'] == _provider) ||
      (t.id.startsWith('catalog.imdb.') && t.info['catalog'] == 'IMDb') ||
      (t.id.startsWith('catalog.tvmaze.') && t.info['catalog'] == 'TVmaze');

  bool _hasSingleLaterSeason(VodTitle title) {
    if (title.episodes.isEmpty) return false;
    final season = EpisodeInventory.numberOf(title.episodes.first.name)?.season;
    return season != null &&
        season > 1 &&
        title.episodes.every((e) => EpisodeInventory.numberOf(e.name)?.season == season);
  }

  VodTitle? packaged(VodTitle title) {
    final q = query(title);
    final candidates = _series[_norm(q.title)];
    if (q.year.isNotEmpty && q.series && candidates != null && _hasSingleLaterSeason(title)) {
      final season = EpisodeInventory.numberOf(title.episodes.first.name)!.season;
      final known = candidates.where((r) => (r['seasonYears'] as Data?)?['$season'] == q.year);
      if (known.length == 1) return _card(known.single);
    }
    final card = _fallbackCard(q, key(q));
    return card != null && _consistent(title, card) ? card : null;
  }

  bool _consistent(VodTitle t, VodTitle card) {
    if (!t.series) return true;
    final fixed = _fallbackCard(query(t), key(query(t)));
    final total = int.tryParse(card.info['episodeTotal'] ?? '');
    // Different years spanning two sources need independent evidence.
    if (fixed != null && fixed.year.isNotEmpty && card.year.isNotEmpty && fixed.year != card.year && t.year.isEmpty) {
      return false;
    }
    if (total == null) return true;
    final inventory = EpisodeInventory.fromTitle(t, card.info);
    return inventory.recorded == 0 || inventory.total == total;
  }

  List<VodTitle> alternatives(VodTitle title) {
    final q = query(title);
    final record = _saved[key(q)];
    if (record?['ambiguous'] == true) {
      return (record?['choices'] as List? ?? []).whereType<Data>().where(_usable).map(_card).toList();
    }
    final cards = <Data>[];
    _choose(q, _bundled(q.title), cards);
    return cards.where((e) => _card(e).id != match(title)?.id).map(_card).toList();
  }

  Data report(VodTitle t) {
    final q = query(t);
    final record = _saved[key(q)];
    final due = record?['due'] as int?;
    final hit = match(t);
    final state =
        !validTitle(q.title)
            ? 'blocked'
            : record?['ambiguous'] == true
            ? 'ambiguous'
            : record?['error'] == true
            ? 'retry'
            : hit != null
            ? (hit.poster == null
                ? 'incomplete'
                : record?['card'] == null
                ? 'catalog'
                : record?['partial'] == true
                ? 'partial'
                : 'matched')
            : record == null
            ? 'waiting'
            : record['direct'] == true
            ? 'missing'
            : 'local';
    return {
      'artState': state,
      'direct': record?['direct'] == true,
      'candidateCount': alternatives(t).length,
      if (due != null) 'retrySeconds': ((due - _now) ~/ 1000).clamp(0, 9999999),
    };
  }

  // A previous negative network lookup must not hide a new bundled match.
  // The fixed snapshot is complete before projection, even while offline.
  VodTitle? match(VodTitle t) {
    final q = query(t);
    final k = key(q);
    final cached = _cards[k];
    if (_saved[k]?['ambiguous'] == true) return null;
    if (cached != null) {
      final safe = _consistent(t, cached);
      if (!safe) return packaged(t);
      final fixed = _fallbackCard(q, k);
      if (fixed == null || fixed.id != cached.id) return cached;
      // Restore release fields even while an old positive record is offline.
      final raw = _saved[k]?['card'];
      if (raw is! Data) return cached;
      return _card({
        ..._series[_norm(q.title)]?.where((e) => e['providerId'] == raw['providerId']).firstOrNull ?? {},
        ...raw,
      });
    }
    return packaged(t);
  }

  VodTitle? _fallbackCard(MovieQuery q, String k) {
    if (identical(_bundle, PublicCatalog.empty) && _series.isEmpty) return null;
    return _fallback.putIfAbsent(k, () {
      final hit = _choose(q, _bundled(q.title)).hit;
      return hit?['poster'] == null ? null : _card(hit!);
    });
  }

  Future<void>? _loading, _seriesLoading;
  // A public subscription with no personal library only needs this small
  // bundled series list. It must never open the member's private art vault.
  bool get hasSeries => _series.isNotEmpty;
  Future<void> loadSeries() => _seriesLoading ??= _loadSeries();
  Future<void> _loadSeries() async {
    if (member == '儿童') return;
    if (_supplement) {
      try {
        final source = jsonDecode(await rootBundle.loadString('assets/living/public_series.json')) as Data;
        for (final row in (source['series'] as List).whereType<Data>()) {
          final card = _row(row, category: 2);
          if (card == null) continue;
          if (row['source'] == 'TVmaze') {
            card['source'] = 'TVmaze';
            card.putIfAbsent('genre', () => '剧集');
            if (row['seasonYears'] case final Data years) card['seasonYears'] = years;
            if (row['seasonSizes'] case final List<dynamic> sizes) {
              if (sizes.length > 1 && sizes.length <= 100 && sizes.every((s) => s is int && s > 0 && s < 1000)) {
                card['seasonSizes'] = sizes.join(',');
              }
            }
          }
          (_series[_norm(card['title'] as String)] ??= []).add(card);
        }
        _fallback.clear();
      } on Object {
        // Optional on devices with an older asset bundle.
      }
    }
  }

  Future<void> load() => _loading ??= _restore();
  Future<void> _restore() async {
    if (member == '儿童') return;
    if (_catalog != null) _bundle = await _catalog();
    await loadSeries();
    if (_supplement) {
      try {
        final source = jsonDecode(await rootBundle.loadString('assets/living/public_movies.json')) as Data;
        for (final row in (source['movies'] as List).whereType<Data>()) {
          final card = _row(row, category: 1);
          if (card == null || card['poster'] == null) continue;
          if (row['source'] == 'IMDb') card['source'] = 'IMDb';
          (_series[_norm(card['title'] as String)] ??= []).add(card);
        }
      } on Object {
        // Older releases have no film supplement.
      }
    }
    _fallback.clear();
    try {
      final value = await _vault.invokeMethod<String>('read', _key);
      if (value == null) return;
      final (records, cards) = value.length > 32000 ? await compute(_unpack, value) : _unpack(value);
      _saved.addAll(records);
      _cards.addAll(cards);
    } on Object {
      /* Metadata is optional and can be rebuilt. */
    }
  }

  static (Map<String, Data>, Map<String, VodTitle>) _unpack(String value) {
    final records = <String, Data>{};
    final cards = <String, VodTitle>{};
    final data = jsonDecode(value) as Data;
    for (final e in data.entries) {
      if (e.value is! Data) continue;
      final record = e.value as Data;
      if (record['due'] is! int) continue;
      final card = record['card'];
      if (card is Data && _usable(card)) cards[e.key] = _card(card);
      records[e.key] = record;
    }
    return (records, cards);
  }

  // Fetch the same public pages for everyone. No filename, work ID, title or
  // search query from the household enters these requests.
  Future<void> _publicPage() async {
    final (cat, sort) = _pages[_page % _pages.length];
    final page = 1 + _page ~/ _pages.length;
    final result = await _fetch(
      Uri.https('api.web.360kan.com', '/v1/filter/list', {
        'catid': '$cat',
        'rank': sort,
        'size': '50',
        'pageno': '$page',
      }),
    );
    final entries = (result['data'] as Data?)?['movies'];
    if (entries is! List) throw const FormatException();
    for (final r in entries.whereType<Data>().take(60)) {
      final item = _row(r, category: cat);
      if (item != null) {
        final title = _norm(item['title'] as String);
        (_list[title] ??= {})['$cat.${item['providerId']}'] = item;
      }
    }
  }

  int _reset = 0;

  /// Keys are normalized work identities. Values are true only for titles
  /// confirmed by the owner's index, never a shared member or a raw path.
  Future<bool> update(Map<MovieQuery, bool> works, {required bool lookup, required bool Function() active}) async {
    if (member == '儿童' || !active()) return false;
    final span = Trial.start('metadata', 'refresh');
    int attempts = 0, hits = 0, failures = 0;
    var cancelled = false;
    try {
      await load();
    } on Object catch (e) {
      span.end(status: Trial.failure(e));
      rethrow;
    }
    if (!active()) return false;
    final live = works.keys.map(key).toSet();
    final before = _saved.length;
    _saved.removeWhere((k, v) => !live.contains(k));
    _cards.removeWhere((k, v) => !live.contains(k));
    _fallback.removeWhere((k, v) => !live.contains(k));
    bool dirty = before != _saved.length, changed = dirty;
    if (_now > _reset) {
      _list.clear();
      _page = 0;
      _reset = _after(const Duration(hours: 24));
    }
    final due =
        works.entries.where((e) {
          final record = _saved[key(e.key)];
          if (!validTitle(e.key.title)) return false;
          if (record == null || record['policy'] != _policy) return true;
          if (lookup && e.value && record['direct'] != true) return true;
          return (record['due'] as int) <= _now;
        }).toList();
    if (due.isNotEmpty) {
      // Retry misses before refreshing cards that already have artwork.
      // Use a stable partition so repeated idle intervals make forward progress.
      final refresh = <MapEntry<MovieQuery, bool>>[];
      due.removeWhere((e) {
        if (_cards[key(e.key)]?.poster == null) return false;
        refresh.add(e);
        return true;
      });
      due.addAll(refresh);
      final local = due.where((e) => !lookup || !e.value).toList();
      if (local.isNotEmpty && _pauseUntil <= _now && _page < _pages.length * 3) {
        // Advance up to three small pages per quiet interval. Keep queries
        // serial and stop as soon as navigation resumes or a page is slow.
        final slice = Stopwatch()..start();
        final pages = local.any((e) => e.key.year.isEmpty) ? 3 : 1;
        for (var i = 0; i < pages && active() && _page < _pages.length * 3 && slice.elapsed.inSeconds < 4; i++) {
          try {
            await _publicPage();
            _page++;
          } on Object {
            failures++;
            // A failed page cannot rule out a remake or a better match.
            // Resume here after cooling down instead of caching a miss for a day.
            _pauseUntil = _after(const Duration(seconds: 45));
            break;
          }
        }
      }
      var calls = 0;
      final timer = Stopwatch()..start();
      for (final entry in due) {
        if (!active()) {
          cancelled = true;
          break;
        }
        final q = entry.key;
        final k = key(q);
        final direct = lookup && entry.value;
        if (!direct && _pauseUntil > _now) continue;
        if (direct && (calls >= 3 || timer.elapsed.inSeconds >= 7)) continue;
        attempts++;
        var old = _saved[k]?['card'] as Data?;
        Data? hit;
        bool ambiguous;
        final choices = <Data>[];
        bool partial = false;
        if (direct) {
          calls++;
          try {
            final selection = await _lookup(q, choices);
            hit = selection.hit;
            ambiguous = selection.ambiguous;
          } on Object {
            if (!active()) {
              cancelled = true;
              break;
            }
            failures++;
            final attempt = ((_saved[k]?['attempt'] as int? ?? 0) + 1).clamp(1, 5);
            _saved[k] = {
              ...?_saved[k],
              'policy': _policy,
              'attempt': attempt,
              'error': true,
              'due': _after(Duration(minutes: [1, 5, 15, 60, 360][attempt - 1])),
              'direct': true,
            };
            dirty = true;
            continue;
          }
          if (hit != null && active()) {
            try {
              hit = await _detail(hit);
              final fixed = _fallbackCard(q, k);
              if (hit['conflict'] == true) {
                hit = null;
                _cards.remove(k);
                old = null;
                changed = true;
              } else if (fixed != null &&
                  q.year.isEmpty &&
                  fixed.year.isNotEmpty &&
                  hit['year'] != null &&
                  fixed.year != hit['year']) {
                choices.addAll([..._bundled(q.title), hit].take(5));
                ambiguous = true;
                hit = null;
              }
            } on Object {
              failures++;
              partial = true;
            }
          }
        } else {
          // No year to disambiguate remakes: finish the fixed pages before matching.
          if (q.year.isEmpty && _page < _pages.length * 3) continue;
          final fresh = _list[_norm(q.title)];
          final selection = _choose(q, [if (fresh != null) ..._bundled(q.title), ...?fresh?.values], choices);
          final selected = selection.hit;
          // Keep snapshot-only hits available through match(), without
          // recording a successful refresh or postponing later detail pages.
          hit =
              selected != null && (fresh?.containsKey('${selected['cat']}.${selected['providerId']}') ?? false)
                  ? selected
                  : null;
          ambiguous = selection.ambiguous;
          if (hit == null && _page < _pages.length * 3) continue;
        }
        if (!active()) {
          cancelled = true;
          break;
        }
        if (ambiguous != (_saved[k]?['ambiguous'] == true) && (_cards.containsKey(k) || _fallbackCard(q, k) != null)) {
          changed = true;
        }
        if (ambiguous) _cards.remove(k);
        if (choices.isNotEmpty) changed = true;
        if (hit != null) {
          hits++;
          hit['fetched'] = _clock().toUtc().toIso8601String();
          if (old != null && old['providerId'] == hit['providerId']) hit = {...old, ...hit};
          _cards[k] = _card(hit);
          changed = true;
        }
        _saved[k] = {
          'policy': _policy,
          if (partial) 'partial': true,
          'due': _after(
            hit == null
                ? const Duration(hours: 12)
                : partial || hit['poster'] == null
                ? const Duration(minutes: 30)
                : _airing(hit)
                ? const Duration(hours: 3)
                : const Duration(days: 7),
          ),
          if (ambiguous) 'choices': choices,
          'direct': direct,
          if (ambiguous) 'ambiguous': true,
          if (!ambiguous && (hit != null || old != null)) 'card': hit ?? old,
        };
        dirty = true;
      }
    }
    if (dirty) {
      // Keep the encrypted file below the vault's 3 MiB limit.
      final recent = Map.fromEntries(_saved.entries.toList().reversed.take(650));
      try {
        final encoded = await compute(_encode, recent);
        if (utf8.encode(encoded).length <= 2900000) {
          await _vault.invokeMethod<void>('write', {'key': _key, 'value': encoded});
        }
      } on Object {
        failures++;
        /* Keep the in-memory projection usable offline. */
      }
    }
    if (due.isNotEmpty || dirty || failures > 0) {
      span.end(
        status:
            cancelled
                ? 'cancel'
                : failures > 0
                ? 'warn'
                : attempts == 0 && !changed
                ? 'skip'
                : 'ok',
        metrics: {'count': due.length, 'attempts': attempts, 'success': hits, 'failures': failures},
      );
    }
    return changed;
  }

  static String _encode(Map<String, Data> value) => jsonEncode(value);
}
