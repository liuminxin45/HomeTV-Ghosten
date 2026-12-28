// SPDX-License-Identifier: GPL-3.0
// Adapted from yagami-hue/MisaTV v1.7.1 (30c3b0c2), lib/services/
// cms_source.dart (_buildUri), config_parser.dart (collection and lives)
// and lib/core/utils/json_utils.dart (comments and trailing commas).
// https://github.com/yagami-hue/MisaTV/tree/v1.7.1/lib/services
// Ghosten Living: only declarative HTTPS feeds. No remote runtimes, headers,
// parse prefixes or control over the device's networking from a subscription.
part of 'vod_library.dart';

typedef VodBoxReader = Future<String> Function(Uri url);

class VodBoxLive {
  const VodBoxLive(this.name, this.url, this.epg);
  final String name;
  final String url;
  final String epg;
}

class VodBoxReport {
  final sources = <VodSource>[];
  final lives = <VodBoxLive>[];
  int skipped = 0;
  int failed = 0;
  int plugins = 0;
  String get summary => [
    '点播 ${sources.length}',
    '直播 ${lives.length}',
    if (skipped > 0) '跳过 $skipped${plugins > 0 ? '（含插件 $plugins）' : ''}',
    if (failed > 0) '失败 $failed',
  ].join('  ·  ');
}

bool _isCms(Uri endpoint) => endpoint.path.contains('/provide/vod') || endpoint.queryParameters.containsKey('ac');

// Preserve unrelated repeated and encoded query components (MisaTV CmsSource).
Uri _cmsUri(Uri base, Map<String, String> params) {
  final pending = Map<String, String>.of(params);
  final query = <String>[];
  String encode(String key, String value) => '${Uri.encodeQueryComponent(key)}=${Uri.encodeQueryComponent(value)}';
  if (base.hasQuery && base.query.isNotEmpty) {
    for (final part in base.query.split('&')) {
      final key = Uri.decodeQueryComponent(part.split('=').first);
      if (!params.containsKey(key)) {
        query.add(part);
      } else if (pending.containsKey(key)) {
        query.add(encode(key, pending.remove(key)!));
      }
    }
  }
  for (final entry in pending.entries) {
    query.add(encode(entry.key, entry.value));
  }
  return base.replace(query: query.join('&'));
}

// Many archives contain comments or trailing commas. Preserve string contents
// byte for byte, including https://, hash marks and escaped quotes.
String _cleanConfig(String input) {
  final out = StringBuffer();
  var inString = false;
  var escape = false;
  var pendingComma = false;
  for (var i = 0; i < input.length; i++) {
    final c = input[i];
    if (inString) {
      out.write(c);
      if (escape) {
        escape = false;
      } else if (c == r'\') {
        escape = true;
      } else if (c == '"') {
        inString = false;
      }
      continue;
    }
    final next = i + 1 < input.length ? input[i + 1] : '';
    if (c == '#' || (c == '/' && next == '/')) {
      while (i < input.length && input[i] != '\n' && input[i] != '\r') {
        i++;
      }
      out.write(' ');
      continue;
    }
    if (c == '/' && next == '*') {
      final end = input.indexOf('*/', i + 2);
      if (end < 0) throw const FormatException('订阅格式错误。');
      i = end + 1;
      out.write(' ');
      continue;
    }
    if (pendingComma) {
      if (c == ' ' || c == '\r' || c == '\n' || c == '\t') continue;
      if (c != ']' && c != '}') out.write(',');
    }
    pendingComma = c == ',';
    if (c == '"') inString = true;
    if (!pendingComma) out.write(c);
  }
  if (pendingComma) out.write(',');
  return out.toString();
}

Map<String, dynamic> _decodeDocument((String, String) req) {
  final text = normalizeOpenFeed(req.$1, req.$2).trim();
  Object? data;
  try {
    data = jsonDecode(text);
  } on FormatException {
    try {
      data = jsonDecode(_cleanConfig(text));
    } on FormatException {
      throw const FormatException('订阅不是有效的 JSON。');
    }
  }
  if (data is List<dynamic>) return {'urls': data};
  if (data is! Map<String, dynamic>) throw const FormatException('需要 JSON 订阅。');
  for (final key in const ['data', 'config']) {
    final wrapper = data[key];
    if (wrapper is Map<String, dynamic> && wrapper['urls'] != null && data['sites'] == null) return wrapper;
  }
  return data;
}

Future<Map<String, dynamic>> _decodeBox(String text, String address) async {
  if (text.length > _limit) throw const FormatException('订阅内容过大。');
  return text.length > 16384 ? compute(_decodeDocument, (text, address)) : _decodeDocument((text, address));
}

typedef _FeedRequest = (Map<String, dynamic>, String, String, int, bool);

VodSource _parseFeed(_FeedRequest req) => VodSource._parseData(
  req.$1,
  address: req.$2,
  id: req.$3,
  page: req.$4,
  cms: req.$5,
  allowEmpty: req.$5 && req.$1['titles'] == null,
);

Future<List<VodTitle>> _details(
  Uri endpoint,
  String id,
  Iterable<String> ids,
  VodBoxReader read, {
  void Function(List<VodTitle>)? onPlayable,
}) async {
  final keys = ids.where((s) => s.isNotEmpty && !s.contains(',')).toSet();
  if (keys.isEmpty) return [];
  Future<List<VodTitle>> request(Set<String> requested) async {
    final uri = _cmsUri(endpoint, {'ac': 'detail', 'ids': requested.join(',')});
    final doc = await _decodeBox(await read(uri), endpoint.toString());
    final page = await _feedPage('', endpoint.toString(), id, 1, cms: true, doc: doc);
    return page.titles.where((t) => requested.contains(t.id.substring(id.length + 1))).toList();
  }

  if (keys.length == 1) return request(keys);
  final byId = <String, VodTitle>{};
  Future<void> collect(Set<String> requested) async {
    try {
      for (final title in await request(requested)) {
        byId[title.id.substring(id.length + 1)] = title;
      }
    } on Exception {
      // Some sites implement only a single id. Keep other successful rows.
    }
  }

  await collect(keys);
  final remaining = keys.where((key) => !byId.containsKey(key)).take(6).toList();
  // A live search already has three workers. Stay within that limit even
  // when a station silently ignores all but one ID per details request.
  final step = onPlayable == null ? 2 : 1;
  var reported = 0;
  for (var i = 0; i < remaining.length; i += step) {
    if (onPlayable != null && reported < byId.length) {
      onPlayable(byId.values.skip(reported).toList());
      reported = byId.length;
    }
    await Future.wait([
      for (final key in remaining.skip(i).take(step)) collect({key}),
    ]);
  }
  if (byId.isEmpty) throw const FormatException('该站暂时无法提供分集详情。');
  return [
    for (final key in keys)
      if (byId[key] case final t?) t,
  ];
}

Future<VodSource> _feedPage(
  String text,
  String address,
  String id,
  int page, {
  required bool cms,
  VodBoxReader? read,
  void Function(VodSource)? onPlayable,
  Map<String, dynamic>? doc,
}) async {
  final data = doc ?? await _decodeBox(text, address);
  if (cms && data['list'] == null && data['class'] is List<dynamic>) data['list'] = <dynamic>[];
  final rows = data['list'] ?? data['titles'];
  final request = (data, address, id, page, cms);
  final result =
      rows is List<dynamic> && (rows.length > 40 || text.length > 16384)
          ? await compute(_parseFeed, request)
          : _parseFeed(request);
  if (read == null || !result.cms || rows is! List<dynamic>) return result;
  final missing = rows
      .whereType<Map<String, dynamic>>()
      .where((e) => e['vod_play_url'] == null || e['vod_play_url'] == '')
      .map((e) => _field(e['vod_id'], 120))
      .where((i) => i.isNotEmpty)
      .take(24);
  if (missing.isNotEmpty) {
    if (result.titles.isNotEmpty) onPlayable?.call(result);
    try {
      final seen = result.titles.map((t) => t.id).toSet();
      void add(List<VodTitle> details) => result.titles.addAll(details.where((t) => seen.add(t.id)));
      final details = await _details(
        Uri.parse(address),
        id,
        missing,
        read,
        onPlayable: onPlayable == null ? null : (partial) {
          add(partial);
          onPlayable(result);
        },
      );
      add(details);
    } on Exception {
      if (result.titles.isEmpty) rethrow;
    }
  }
  if (rows.isNotEmpty && result.titles.isEmpty) {
    throw const FormatException('此站点没有可用的 HTTPS 播放直链。');
  }
  return result;
}

class VodBox {
  VodBox._();

  /// Discover TVBox sites without fetching home pages or sending a query.
  /// A pasted JSON document is kept in memory only. Each chosen site has
  /// its own address and can subsequently be removed independently.
  static Future<VodBoxReport> searchSubscription(
    String input, {
    Iterable<VodSource> existing = const [],
    VodBoxReader? read,
    String name = '',
    bool cms = false,
  }) async {
    final job = _Import(existing, read, searchOnly: true);
    try {
      final value = input.trim();
      if (value.startsWith('{') || value.startsWith('[')) {
        if (value.length > 10000) throw const FormatException('请用 HTTPS 地址导入较大的订阅。');
        return await job.run(const _Candidate('', ''), collection: await _decodeBox(value, ''));
      }
      final address = parseVodSourceAddress(value);
      return await job.run(_Candidate(address, name, cms: cms));
    } on FormatException {
      rethrow;
    } on Exception {
      throw const FormatException('订阅读取失败，请检查网络和地址。');
    } finally {
      job.client.close(force: true);
    }
  }

  /// A local TVBox urls collection. Its children use the same network and
  /// validation path as a user-provided remote collection.
  static Future<VodBoxReport> openCinema({Iterable<VodSource> existing = const [], VodBoxReader? read}) async {
    final operation = _Import(existing, read);
    try {
      return await operation.run(
        const _Candidate('', ''),
        collection: {
          'urls': [
            for (final item in openFeeds.entries) {'name': item.key, 'url': item.value},
          ],
        },
      );
    } finally {
      operation.client.close(force: true);
    }
  }

  /// Discovery does not mutate any member data. The caller commits only after
  /// the import completes. A valid but empty CMS can still be searched.
  static Future<VodBoxReport> importAddress(
    String address, {
    Iterable<VodSource> existing = const [],
    bool cms = false,
    String name = '',
    bool searchable = true,
    VodBoxReader? read,
  }) async {
    final url = parseVodSourceAddress(address);
    final operation = _Import(existing, read);
    try {
      return await operation.run(_Candidate(url, name, cms: cms || _isCms(Uri.parse(url)), searchable: searchable));
    } on FormatException {
      rethrow;
    } on Exception {
      throw const FormatException('订阅读取失败，请检查网络或地址。');
    } finally {
      operation.client.close(force: true);
    }
  }

  /// A new item inherits the old bookmark. Only the selected title enters
  /// the vault so abandoned searches never replace the user's own catalogue.
  static VodTitle retain(Iterable<VodSource> sources, VodTitle title) {
    final owner = sources.where((s) => title.id.startsWith('${s.id}:')).firstOrNull;
    if (owner == null) return title;
    final i = owner.titles.indexWhere((t) => t.id == title.id);
    if (i != -1) {
      final old = owner.titles[i];
      if (identical(old, title)) return title;
      if (title.updatedAt < old.updatedAt || !title.favorite && old.favorite && title.updatedAt == 0) {
        _restoreTitle(title, old);
      }
      owner.titles[i] = title;
    } else {
      if (owner.retained.length >= 64) {
        final index = owner.titles.indexWhere(
          (t) => owner.retained.contains(t.id) && !owner.followed.contains(t.id) && !t.favorite && t.updatedAt == 0,
        );
        if (index >= 0) owner.retained.remove(owner.titles.removeAt(index).id);
      }
      owner.titles.add(title);
      owner.retained.add(title.id);
    }
    return title;
  }

  static bool sameWork(VodTitle a, VodTitle b) => identical(a, b) || a.id.isNotEmpty && a.id == b.id || _sameWork(a, b);
  static bool matchesName(VodTitle title, String query) => _matchesName(title, query);

  // The cinema projection already carries its verified aliases. Plain local
  // retrieval doesn't need to rebuild a route/season merge identity per title.
  static String localQueryKey(String query) => _queryKey(simplifiedMedia(query));
  // Avoid Unicode property matching on the common Han and ASCII paths.
  // Other writing systems use the full Unicode normalizer.
  static final _outsideSimple = RegExp(r'[^\u3400-\u9FFF\x00-\x7F]');
  static final _simpleSeparators = RegExp(r'[^a-z0-9\u3400-\u9FFF]+');

  static String _localName(String value) {
    final text = simplifiedMedia(value);
    if (_outsideSimple.hasMatch(text)) return _nameKey(text);
    return text.toLowerCase().replaceAll(_simpleSeparators, '');
  }

  static String localNames(VodTitle title) => [
    _localName(title.name),
    for (final alias in title.aliases)
      if (alias != title.name) _localName(alias),
  ].join('\u0000');

  static bool sameEpisode(String a, String b) => _episodeKey(a) == _episodeKey(b);
  static List<VodTitle> merge(Iterable<VodTitle> titles) => _mergeTitles(titles);
}

class _Candidate {
  const _Candidate(this.url, this.name, {this.depth = 0, this.cms = false, this.searchable = true});
  final String url;
  final String name;
  final int depth;
  final bool cms;
  final bool searchable;
}

class _Import {
  _Import(Iterable<VodSource> sources, this.custom, {this.searchOnly = false})
    : seen = sources.map((s) => s.address).toSet();
  final bool searchOnly;
  final VodBoxReader? custom;
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  final report = VodBoxReport();
  final Set<String> seen;
  final children = <_Candidate>[];
  final sites = <_Candidate>[];
  final clock = Stopwatch()..start();
  static const budget = Duration(seconds: 35);

  Future<String> read(Uri uri) {
    final left = budget - clock.elapsed;
    if (left <= Duration.zero) throw TimeoutException('读取超时');
    const timeout = Duration(seconds: 10);
    return (custom?.call(uri) ?? VodSource._readPage(client, uri)).timeout(left < timeout ? left : timeout);
  }

  Future<VodBoxReport> run(_Candidate first, {Map<String, dynamic>? collection}) async {
    if (!seen.add(first.url)) {
      report.skipped++;
      return report;
    }
    await _visit(first, collection: collection);
    // Walk collections breadth first, then probe their CMS endpoints in
    // parallel. Both stages are bounded even for cyclic, nested catalogues.
    for (var i = 0; i < children.length; i++) {
      await _tryVisit(children[i]);
    }
    var next = 0;
    Future<void> worker() async {
      while (next < sites.length) {
        await _tryVisit(sites[next++]);
      }
    }

    await Future.wait(List.generate(min(3, sites.length), (_) => worker()));
    return report;
  }

  Future<void> _tryVisit(_Candidate site) async {
    try {
      await _visit(site);
    } on Exception {
      report.failed++;
    }
  }

  Future<void> _visit(_Candidate entry, {Map<String, dynamic>? collection}) async {
    final endpoint = Uri.parse(entry.url);
    final cms = entry.cms || _isCms(endpoint);
    if (searchOnly && cms) {
      if (!entry.searchable || report.sources.length >= 64) {
        report.skipped++;
        return;
      }
      final random = Random.secure();
      final id = base64Url.encode(List.generate(12, (_) => random.nextInt(256)));
      final name = _field(entry.name, 32).replaceAll(RegExp(r'[\u{10000}-\u{10ffff}]', unicode: true), '').trim();
      report.sources.add(
        VodSource._(id, entry.url, name.isEmpty ? endpoint.host : name, [], 0, 0, cms: true, searchOnly: true),
      );
      return;
    }
    final uri = cms ? _cmsUri(endpoint, {'ac': 'detail', 'pg': '1'}) : endpoint;
    final text = collection == null ? await read(uri) : '';
    final doc = collection ?? await _decodeBox(text, entry.url);
    if (!cms && doc['titles'] == null && doc['list'] == null) {
      if (!const ['sites', 'urls', 'storeHouse', 'lives', 'live'].any(doc.containsKey)) {
        throw const FormatException('请使用 TVBox 订阅、影片片单或 CMS 接口。');
      }
      for (final key in const ['urls', 'storeHouse', 'sites', 'lives', 'live']) {
        final group = doc[key];
        if (group == null) continue;
        if (group is List<dynamic>) {
          for (final element in group) {
            _collect(entry, key, element);
          }
        } else if (group is Map<String, dynamic>) {
          for (final element in group.entries) {
            _collect(entry, key, element.value, name: element.key);
          }
        } else {
          report.skipped++;
        }
      }
      return;
    }
    if (searchOnly) {
      report.skipped++;
      return;
    }
    final random = Random.secure();
    final id = base64Url.encode(List.generate(12, (_) => random.nextInt(256)));
    final result = await _feedPage(text, entry.url, id, 1, cms: cms || doc['list'] != null, read: read, doc: doc);
    result.labelRoutes(entry.name.isEmpty ? result.name : entry.name);
    report.sources.add(
      VodSource._(
        id,
        entry.url,
        entry.name.isEmpty ? result.name : _field(entry.name, 32),
        result.titles,
        1,
        result.pageCount,
        cms: result.cms,
        searchable: entry.searchable,
      ),
    );
  }

  String? _resolve(String base, Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return null;
    try {
      final path = raw.trim();
      if (!path.startsWith(RegExp(r'^(?:https://|/|\./|\.\./)', caseSensitive: false)) &&
          !RegExp(r'^[\w./-]+\.(json|xml|m3u8?)$', caseSensitive: false).hasMatch(path)) {
        return null;
      }
      final value = parseVodSourceAddress(Uri.parse(base).resolve(path).toString());
      if (RegExp(r'\.(jar|py|js|apk|dex)$', caseSensitive: false).hasMatch(Uri.parse(value).path)) return null;
      return value;
    } on FormatException {
      return null;
    }
  }

  void _collect(_Candidate parent, String key, Object? value, {String name = ''}) {
    final map = value is Map<String, dynamic> ? value : <String, dynamic>{'url': value};
    final site = key == 'sites';
    final live = key == 'live' || key == 'lives';
    final type = map['type']?.toString();
    final address = site ? map['api'] ?? map['url'] : map['url'] ?? map['api'] ?? map['sourceUrl'];
    final url = _resolve(parent.url, address);
    if (type == '3' ||
        map['jar'] != null ||
        _field(map['playUrl'], 128).isNotEmpty ||
        (address is String && (address.startsWith('csp_') || RegExp(r'\.(jar|py|js)$').hasMatch(address)))) {
      report.plugins++;
      report.skipped++;
      return;
    }
    if (url == null ||
        (site && type != '1' && type != '4' && !(type == null && _isCms(Uri.parse(url)))) ||
        (live && type != null && type != '0' && type != '1')) {
      report.skipped++;
      return;
    }
    final label = _field(map['name'] ?? name, 32);
    final searchable = map['searchable']?.toString().trim().toLowerCase();
    if (searchOnly && (live || searchable == '0' || searchable == 'false')) {
      report.skipped++;
      return;
    }
    if (live) {
      if (report.lives.length >= 16 || report.lives.any((a) => a.url == url)) {
        report.skipped++;
        return;
      }
      final epg = _resolve(parent.url, map['epg']) ?? '';
      report.lives.add(VodBoxLive(label.isEmpty ? Uri.parse(url).host : label, url, epg));
      return;
    }
    if ((site ? sites.length >= (searchOnly ? 64 : 16) : children.length >= 8 || parent.depth >= 2) || !seen.add(url)) {
      report.skipped++;
      return;
    }
    (site ? sites : children).add(
      _Candidate(
        url,
        label,
        cms: site,
        depth: parent.depth + 1,
        searchable: searchable != '0' && searchable != 'false',
      ),
    );
  }
}
