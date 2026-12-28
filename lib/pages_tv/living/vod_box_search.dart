// SPDX-License-Identifier: GPL-3.0
// Derived from MisaTV v1.7.1 by yagami-hue and contributors, commit 30c3b0c2:
// lib/services/search_service.dart, matching/text_key.dart and
// matching/title_matching.dart. https://github.com/yagami-hue/MisaTV
// Modified for the Ghosten vault, direct CMS feeds and TV remote navigation.
part of 'vod_library.dart';

class VodBoxResults {
  const VodBoxResults(this.titles, this.completed, this.total, this.failed, this.hasNext);
  final List<VodTitle> titles;
  final int completed;
  final int total;
  final int failed;
  final bool hasNext;
}

/// Each round owns its sockets and timers. Stale replies cannot emit into
/// another member's view. Only explicit selection persists search results.
class VodBoxSearch {
  VodBoxSearch({
    this.read,
    this.roundBudget = const Duration(seconds: 20),
    this.siteTimeout = const Duration(seconds: 9),
  });
  final VodBoxReader? read;
  final Duration roundBudget;
  final Duration siteTimeout;
  static const _emitInterval = Duration(milliseconds: 80);
  final _lastPage = <(String, String), int>{};
  final _failures = <String, int>{};
  final _cooldown = <String, DateTime>{};
  int _generation = 0;
  void Function()? _stop;

  void cancel() {
    _stop?.call();
    _stop = null;
  }

  Stream<VodBoxResults> search(
    Iterable<VodSource> sources,
    String keyword, {
    int page = 1,
    List<String> titles = const [],
    Future<List<String>>? deferredTitles,
    ConfirmedWork? confirmed,
  }) {
    cancel();
    final generation = ++_generation;
    final query = keyword.trim();
    // Each expansion shares the same three workers, deadline and station
    // counters. Keep the literal spelling for English names and native search.
    final terms = {
      if (titles.length > 2) query,
      ...titles.where((s) => s.isNotEmpty && s.length <= 100).take(4),
      query,
    };
    var rankKey = _queryKey(terms.first);
    if (page == 1) _lastPage.clear();
    final sites = sources.where((s) => s.cms && s.searchable).toList();
    final requests = [
      for (final term in terms)
        for (final site in sites)
          if (page <= (_lastPage[(site.id, term)] ?? 100)) (site, term),
    ];
    if (query.isEmpty || query.length > 100 || requests.isEmpty || page < 1 || page > 100) {
      return Stream.value(const VodBoxResults([], 0, 0, 0, false));
    }
    final remaining = <String, int>{};
    for (final (site, _) in requests) {
      remaining[site.id] = (remaining[site.id] ?? 0) + 1;
    }
    final total = remaining.length;
    final responded = <String>{};
    final clients = <HttpClient>{};
    // Reuse connected sockets for later spellings within this round only.
    // Never share a client between concurrent probes or different sites.
    final idle = <String, HttpClient>{};
    final controller = StreamController<VodBoxResults>();
    Timer? emitTimer;
    Timer? budgetTimer;
    var closed = false;
    var completed = 0;
    var failures = 0;
    var next = 0;
    var firstResponse = true;
    var firstHit = true;
    var hasNext = false;
    final items = <VodTitle>[];
    bool stale() => closed || generation != _generation;

    void emit() {
      emitTimer?.cancel();
      emitTimer = null;
      if (stale()) return;
      firstResponse = false;
      if (items.isNotEmpty) firstHit = false;
      final titles = _rankResults(_mergeTitles(items), rankKey);
      controller.add(VodBoxResults(titles, completed, total, failures, hasNext));
    }

    void notify() {
      // An empty or failed station must not consume the expedited first hit.
      if (firstResponse || (firstHit && items.isNotEmpty)) {
        emit();
      } else {
        emitTimer ??= Timer(_emitInterval, emit);
      }
    }

    void stop() {
      if (closed) return;
      closed = true;
      emitTimer?.cancel();
      budgetTimer?.cancel();
      for (final c in clients) {
        c.close(force: true);
      }
      if (generation == _generation) _stop = null;
      unawaited(controller.close());
    }

    void finish() {
      if (stale()) return;
      failures = total - responded.length;
      completed = total;
      emit();
      stop();
    }

    Future<void> probe(VodSource source, String term) async {
      final endpoint = Uri.parse(parseVodSourceAddress(source.address));
      final client = idle.remove(source.id) ?? (HttpClient()..connectionTimeout = const Duration(seconds: 5));
      clients.add(client);
      Future<String> request(Uri url) {
        if (stale() || !clients.contains(client)) throw const HttpException('已停止搜索');
        return read?.call(url) ?? VodSource._readPage(client, url);
      }

      final offered = <String>{};
      void accept(VodSource result, {bool partial = false}) {
        if (stale() || !clients.contains(client)) return;
        _failures.remove(source.id);
        _cooldown.remove(source.id);
        responded.add(source.id);
        _lastPage[(source.id, term)] = result.pageCount;
        hasNext = hasNext || (page < 100 && result.pageCount > page);
        result.labelRoutes(source.name);
        final previous = {for (final t in source.titles) t.id: t};
        final before = items.length;
        for (final t in result.titles) {
          if (!offered.add(t.id) || (confirmed != null && !confirmed.accepts(t))) continue;
          final old = previous[t.id];
          if (old != null) _restoreTitle(t, old);
          items.add(t);
        }
        if (partial && before != items.length) notify();
      }

      Future<VodSource> fetch() async {
        final uri = _cmsUri(endpoint, {'ac': 'detail', 'wd': term, 'pg': '$page'});
        final text = await request(uri);
        return _feedPage(
          text,
          source.address,
          source.id,
          page,
          cms: true,
          read: request,
          onPlayable: (page) => accept(page, partial: true),
        );
      }

      try {
        accept(await fetch().timeout(siteTimeout));
        if (!stale() && !idle.containsKey(source.id)) idle[source.id] = client;
      } on Exception {
        if (offered.isEmpty) rethrow;
        // A slow detail fallback cannot erase a playable row or pagination.
      } finally {
        if (idle[source.id] != client) {
          clients.remove(client);
          client.close(force: true);
        }
      }
    }

    Future<void> appendExpansions(Future<List<String>> loading) async {
      final names = await loading.onError((Object _, StackTrace _) => const <String>[]);
      if (stale()) return;
      final extra = names.where((name) => name.isNotEmpty && name.length <= 100).take(4).toSet()..removeAll(terms);
      if (extra.isEmpty) return;
      rankKey = _queryKey(extra.first);
      // Only the first literal job can already be running. No station is
      // marked done until all spellings have joined this same page budget.
      requests.insertAll(next, [
        for (final name in extra)
          for (final site in sites) (site, name),
      ]);
      for (final id in remaining.keys) {
        remaining[id] = remaining[id]! + extra.length;
      }
    }

    Future<void> worker({Future<void>? pending}) async {
      while (!stale() && next < requests.length) {
        final (source, term) = requests[next++];
        final until = _cooldown[source.id];
        final cooling = until != null && until.isAfter(DateTime.now());
        if (!cooling) {
          try {
            await probe(source, term);
          } on Exception {
            if (stale()) return;
            _lastPage[(source.id, term)] = page;
          }
        }
        if (stale()) return;
        if (pending != null) {
          if (firstHit && items.isNotEmpty) notify();
          await pending;
          pending = null;
          if (stale()) return;
        }
        if ((remaining[source.id] = remaining[source.id]! - 1) == 0) {
          completed++;
          if (!responded.contains(source.id)) {
            failures++;
            if (!cooling) {
              final n = (_failures[source.id] ?? 0) + 1;
              _failures[source.id] = n;
              if (n >= 2) _cooldown[source.id] = DateTime.now().add(const Duration(seconds: 30));
            }
          }
        }
        if (completed == total) {
          finish();
        } else {
          notify();
        }
      }
    }

    _stop = stop;
    controller.onCancel = stop;
    controller.onListen = () {
      if (stale()) return;
      budgetTimer = Timer(roundBudget, finish);
      if (page == 1 && deferredTitles != null) {
        final pending = appendExpansions(deferredTitles);
        unawaited(worker(pending: pending));
        unawaited(
          pending.then((_) {
            if (stale()) return;
            unawaited(worker());
            unawaited(worker());
          }),
        );
      } else {
        for (var i = 0; i < min(3, requests.length); i++) {
          unawaited(worker());
        }
      }
    };
    return controller.stream;
  }
}

String _normalizeWidth(String value) => value
    .replaceAllMapped(RegExp(r'[\uFF01-\uFF5E]'), (m) => String.fromCharCode(m.group(0)!.codeUnitAt(0) - 0xFEE0))
    .replaceAll('\u3000', ' ');

String _compact(String value) =>
    _normalizeWidth(value).toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

final _metadataTag = RegExp(r'[【\[（(]([^】\]）)]*)[】\]）)]');
final _metadataValue = RegExp(
  r'^(?:\d{4}|\d*[kp]|hd|hd中字|4k|国语|國語|粤语|粵語|日语|英语|中字|中英双字|简体|繁体|超清|高清|蓝光|藍光|完整版|全集|完结|完結|无删减|無刪減|杜比|hdr|内嵌字幕|內嵌字幕)(?:[\s+/·-].*)?$',
  caseSensitive: false,
);
final _releaseNoise = RegExp(
  r'\b(?:2160p|1440p|1080p|1080i|720p|576p|480p|4k|8k|uhd|hdr10\+?|hdr|hevc|x265|x264|av1|web-?dl|web-?rip|bluray|blu-?ray|remux|bdrip|hdtv)\b',
  caseSensitive: false,
);
final _statusSuffix = RegExp(
  r'(?:\s*(?:全\s*\d+\s*[集话話]|更新(?:至|到)\s*(?:第)?\s*\d+\s*[集话話]?|已?完结|已?完結|全集))\s*$',
  caseSensitive: false,
);

// Name keys are cached per immutable title, never globally by source. This
// avoids running Unicode regexes on every frame or streamed site response.
final _identities = Expando<_WorkIdentity>();
_WorkIdentity _identity(VodTitle item) => _identities[item] ??= _WorkIdentity(item);

final _seasonTitle = RegExp(r'第\s*([零一二三四五六七八九十\d]+)\s*季|(?:season\s*|s)(\d{1,2})\s*$', caseSensitive: false);
final _categoryPrefix = RegExp(r'^(?:国产剧|内地剧|古装剧|港台剧|电视剧|连续剧|电影|剧集|日剧|韩剧|美剧|动漫|纪录片|网络剧)\s*[·•:：|｜\-]\s*');
// These dynastic-drama labels are only considered when separated from
// a complete title. Never strip arbitrary franchises at a colon or dot.
final _dramaPrefix = RegExp(r'^(?:后宫|後宮)\s*[·•‧:：|｜\-]\s*(.{3,})$');
final _genericAlias = RegExp(
  r'^(?:未知|无|暂无|暂无别名|正片|电影|连续剧|电视剧|完整版|全集|null|none|unknown|n/?a|第?\d+[季集]?|\d{4}|(?:国语|粤语|英语|普通话)版?)$',
  caseSensitive: false,
);

String _season(Match match) {
  final value = match[1] ?? match[2]!;
  final count = int.tryParse(value);
  if (count != null) return '第$count季';
  const digits = '零一二三四五六七八九';
  final parts = value.split('十');
  if (parts.length == 1 && value.length == 1) return '第${digits.indexOf(value)}季';
  if (parts.length != 2 || parts.any((s) => s.length > 1)) return match.group(0)!;
  final tens = parts.first.isEmpty ? 1 : digits.indexOf(parts.first);
  return '第${tens * 10 + digits.indexOf(parts.last)}季';
}

String _plainTitle(String raw) {
  var value = _normalizeWidth(raw).replaceAll(RegExp(r'<[^>]*>'), '').trim();
  value = value.replaceAllMapped(_metadataTag, (m) => _metadataValue.hasMatch(m[1]!.trim()) ? ' ' : m[0]!);
  value = value.replaceAll(_releaseNoise, ' ').replaceAll(_statusSuffix, '').trim();
  value = value.replaceAllMapped(_seasonTitle, _season);
  value = value.replaceAllMapped(RegExp(r'第\s*0*(\d+)\s*([集话話期回季])'), (m) => '第${m[1]}${m[2]}');
  return value.replaceAllMapped(RegExp(r'[Ss]\s*0*(\d{1,2})\s*[Ee]\s*0*(\d{1,4})'), (m) => 'S${m[1]}E${m[2]}');
}

String _nameKey(String name) => _compact(name).replaceAll('傳', '传').replaceAll('後宮', '后宫');

String _queryKey(String query) {
  final title = _plainTitle(query).replaceFirst(_categoryPrefix, '');
  final key = _nameKey(_dramaPrefix.firstMatch(title)?[1] ?? title);
  return key == '后宫甄嬛传' ? '甄嬛传' : key;
}

/// A confirmed title is a narrow search, unlike keyboard or initials search.
/// Match complete normalized names, never a synopsis, actor, genre or token.
/// These keys are only admission criteria. They do not become merge IDs.
final class ConfirmedWork {
  ConfirmedWork(String title, Iterable<String> aliases, this.year, this.series)
    : _edition = _nameKey(workEdition(simplifiedMedia(title))) {
    _verified.addAll([title, ...workAliases(title)].map(_key));
    _verified.remove('');
    for (final alias in aliases) {
      final key = _key(alias);
      if (!_genericAlias.hasMatch(key) && key.runes.length >= 3) _aliases.add(key);
    }
  }

  final int year;
  final bool series;
  final String _edition;
  final _verified = <String>{}, _aliases = <String>{};
  static final _year = RegExp(r'[(【\[]\s*(18[89]\d|19\d{2}|20\d{2}|2100)(?:年)?\s*[)】\]]');
  static final _label = RegExp(
    r'^[【\[(]?(?:国产剧|大陆剧|内地剧|古装剧|电视剧|连续剧|电影|剧集|动漫|港剧|美剧|韩剧|日剧|独播|优酷|爱奇艺|腾讯视频|芒果TV|高清|蓝光|4k|1080p)[】\])\s·:：|丨-]+'
    r'|[【\[(\s·:：|丨-]*(?:国语|粤语|普通话|双语|中字|中英双字|高清|蓝光|完整版|全集|未删减|4k|1080p|全\d+集|更新至\d+集)版?[】\])\s]*$',
    caseSensitive: false,
  );
  static final _release = RegExp(r'^(18[89]\d|19\d{2}|20\d{2}|2100)(?:$|年|[-/.])');
  static final _showCategory = RegExp(r'剧|綜藝|综艺|连续|番剧|电视剧|劇');
  static final _notFeature = RegExp(r'短剧|短劇|解说|花絮|预告|速看|精华|片段|番外|衍生|reaction', caseSensitive: false);

  static String _key(String text) {
    final normalized = simplifiedMedia(normalizeMediaText(text));
    var plain = _plainTitle(normalized.replaceAll(workEditionPattern, ' '));
    for (var i = 0; i < 3; i++) {
      final cleaned = plain.replaceAll(_label, '').trim();
      if (cleaned == plain) break;
      plain = cleaned;
    }
    final base = plain.replaceAll(_year, ' ').trim();
    return _nameKey(base.isEmpty ? plain : base).replaceAll('後宫', '后宫');
  }

  bool _exact(String name) {
    final key = _key(name);
    return _verified.contains(key) || _aliases.contains(key);
  }

  bool acceptsFilm(String name, String original, int release) =>
      !series && (release == 0 || year == release) && (_exact(name) || _exact(original));

  bool accepts(VodTitle t, {int release = 0}) {
    final explicit = _release.firstMatch(t.year.trim())?[1];
    final label = simplifiedMedia(normalizeMediaText(t.name));
    final labelled = _year.firstMatch(label)?[1];
    final known = {
      if (release > 0) release,
      if (explicit != null) int.parse(explicit),
      if (labelled != null && _nameKey(label) != labelled) int.parse(labelled),
    };
    if (known.any((value) => value != year)) return false;
    if (_edition.isNotEmpty && _edition != _nameKey(workEdition(label))) return false;
    if (_filmCategory.hasMatch(t.category) ? series : (_showCategory.hasMatch(t.category) || _episodic(t)) && !series) {
      return false;
    }
    if (_exact(label)) return true;
    // Bare aliases on undated material are too weak to identify a work.
    if (known.isEmpty ||
        _notFeature.hasMatch(label) ||
        _notFeature.hasMatch(t.category) ||
        _seasonTitle.hasMatch(label)) {
      return false;
    }
    final canonical = knownWorkTitle(label);
    if (canonical != null && !_exact(canonical)) return false;
    return t.aliases.any((alias) => _verified.contains(_key(alias)));
  }
}

typedef _WorkScope = (String, bool, String, bool, String);
typedef _WorkKey = (_WorkScope, String);

class _WorkIdentity {
  _WorkIdentity(VodTitle item) {
    final title = _plainTitle(item.name);
    final series = _episodic(item);
    final nameSeason = _seasonTitle.firstMatch(title);
    final labelSeason =
        item.episodes.isEmpty ? null : _episodeSeason.firstMatch(_normalizeWidth(item.episodes.first.name));
    final year =
        item.year.trim().isNotEmpty
            ? item.year.trim()
            : RegExp(r'[【\[(]\s*(\d{4})\s*[】\])]').firstMatch(_normalizeWidth(item.name))?[1] ?? '';
    final season = nameSeason ?? labelSeason;
    final marker = season == null ? '' : _season(season);
    // A film split into parts is not the series of the same name/year.
    scope = (year, series, marker, series && _filmCategory.hasMatch(item.category), _nameKey(workEdition(item.name)));

    void add(String raw, {bool primary = false}) {
      final name = _nameKey(raw);
      if (!primary && (name.runes.length < 2 || _genericAlias.hasMatch(name))) return;
      final suffix = _seasonTitle.firstMatch(raw);
      if (suffix != null && _season(suffix) != marker) return;
      if (name.isNotEmpty) names.add(name);
      final unlabelled = raw.replaceFirst(_categoryPrefix, '');
      if (unlabelled != raw && unlabelled.runes.length >= 3) names.add(_nameKey(unlabelled));
      if (series) {
        final core = _dramaPrefix.firstMatch(unlabelled)?[1];
        if (core != null) names.add(_nameKey(core));
      }
      for (final alias in workAliases(unlabelled)) {
        names.add(_nameKey(alias));
      }
    }

    add(title, primary: true);
    if (names.isEmpty) names.add(_nameKey(item.name).isEmpty ? item.name : _nameKey(item.name));
    for (final alias in item.aliases) {
      add(_plainTitle(alias));
    }
    names.remove('');
  }
  final names = <String>{};
  late final _WorkScope scope;
}

bool _sameWork(VodTitle a, VodTitle b) {
  if (identical(a, b)) return true;
  if (!a.subscribed || !b.subscribed) return false;
  if (a.id == b.id) return true;
  final left = _identity(a);
  final right = _identity(b);
  return left.scope == right.scope && left.names.any(right.names.contains);
}

bool _matchesName(VodTitle title, String query) {
  final key = _queryKey(query);
  if (key.isEmpty) return query.trim().isEmpty;
  return _identity(title).names.any((s) => s.contains(key));
}

int _rank(VodTitle item, String query) {
  var best = 3;
  for (final name in _identity(item).names) {
    if (name == query) return 0;
    if (name.startsWith(query)) {
      best = 1;
    } else if (best == 3 && name.contains(query)) {
      best = 2;
    }
  }
  return best;
}

// Preserve server order within each relevance group. Strong alternate titles
// rank just like the primary name, so a slower site can still supply a match.
List<VodTitle> _rankResults(List<VodTitle> items, String query) {
  if (query.isEmpty || items.length < 2) return items;
  final groups = List.generate(4, (_) => <VodTitle>[]);
  for (final item in items) {
    groups[_rank(item, query)].add(item);
  }
  return [for (final group in groups) ...group];
}

final _episodeLabel = RegExp(r'^(?:第|ep?)?\s*0*(\d+)\s*(?:集|话|話)?$');
final _episodeSeason = RegExp(r'^(?:[Ss]|第)\s*([零一二三四五六七八九十\d]+)\s*(?:[Ee]|季)');
final _filmCategory = RegExp(r'电影|電影|片$');

int? _episodeNumber(String label) {
  final normalized = _normalizeWidth(label).trim().toLowerCase();
  final numbered = episodeNumber(normalized);
  if (numbered != null && numbered.season == 1 && !_episodeSeason.hasMatch(normalized)) return numbered.number;
  final match = _episodeLabel.firstMatch(normalized);
  return match == null ? null : int.tryParse(match.group(1)!);
}

// The same series may still have only one published episode on another site.
bool _episodic(VodTitle item) =>
    item.series ||
    (item.episodes.isNotEmpty &&
        !_filmCategory.hasMatch(item.category) &&
        (_episodeNumber(item.episodes.first.name) != null || _episodeSeason.hasMatch(item.episodes.first.name)));

String _episodeKey(String label) {
  final number = _episodeNumber(label);
  return number == null ? _normalizeWidth(label).trim().toLowerCase() : '第$number集';
}

void _restoreTitle(VodTitle title, VodTitle old) {
  // Retaining a merged result can replace a favourite with a more recent
  // playback from a second provider. The old owner must not overwrite it.
  if (title.updatedAt > old.updatedAt) return;
  title.favorite = old.favorite;
  title.seenEpisodes = old.favorite && old.seenEpisodes == 0 ? old.episodes.length : old.seenEpisodes;
  title.introSeconds = old.introSeconds;
  title.endingSeconds = old.endingSeconds;
  _restorePlayback(title, old);
}

void _restorePlayback(VodTitle title, VodTitle old, {bool overlay = false}) {
  title.updatedAt = old.updatedAt;
  final before = {for (final e in old.episodes) _episodeKey(e.name): e};
  for (final (i, e) in title.episodes.indexed) {
    final prior = before[_episodeKey(e.name)] ?? (!_episodic(old) && !_episodic(title) ? old.episodes.first : null);
    if (prior == null) continue;
    final active = old.episodes[old.last] == prior;
    if (overlay && !active && prior.position == 0 && !prior.pinned) continue;
    e.position = prior.position;
    e.duration = prior.duration;
    if (active) title.last = i;
    final selected = prior.routes[prior.route];
    var match = e.routes.indexWhere((r) => r.url == selected.url);
    if (match < 0) {
      // Identically named servers from another site are not the pinned route.
      match = e.routes.indexWhere((r) => r.sourceId == selected.sourceId && r.name == selected.name);
    }
    if (match >= 0) {
      e.route = match;
      e.pinned = prior.pinned;
    }
  }
}

VodEpisode _cloneEpisode(VodEpisode e) => VodEpisode(
  e.name,
  e.routes.first.url,
  position: e.position,
  duration: e.duration,
  route: e.route,
  pinned: e.pinned,
  subtitle: e.subtitle,
  primary: e.routes.first.name,
  sourceId: e.routes.first.sourceId,
  sourceName: e.routes.first.sourceName,
  alternatives: e.routes.skip(1).toList(),
);

// Choose the metadata owner independently from playback eligibility. One
// aggregation pass per group avoids recloning every episode for every site.
VodTitle _combine(List<VodTitle> group) {
  if (group.length == 1) return group.first;
  final owner = group.reduce((a, b) {
    if (a.favorite != b.favorite) return a.favorite ? a : b;
    return b.updatedAt > a.updatedAt ? b : a;
  });
  final episodic = _episodic(owner);
  String key(VodEpisode episode) => episodic ? _episodeKey(episode.name) : '正片';
  final selectedAt = <String, int>{};
  final byEpisode = <String, VodEpisode>{};
  final urls = <String, Set<String>>{};
  final origins = <String, String>{};
  final aliases = <String>{};
  var poster = owner.poster;
  var description = owner.description;
  var rating = owner.rating;
  final entries = [
    owner,
    for (final title in group)
      if (title != owner) title,
  ];
  for (final title in entries) {
    aliases.addAll([title.name, ...title.aliases]);
    for (final row in title.origins.entries) {
      origins.putIfAbsent(row.key, () => row.value);
    }
    final split = title.id.indexOf(':');
    if (split > 0) origins.putIfAbsent(title.id.substring(0, split), () => title.id);
    poster ??= title.poster;
    if (description.isEmpty) description = title.description;
    if (rating.isEmpty) rating = title.rating;

    for (final episode in title.episodes) {
      final id = key(episode);
      final current = byEpisode[id];
      if (current == null) {
        byEpisode[id] = _cloneEpisode(episode);
        selectedAt[id] = title.updatedAt;
        urls[id] = {for (final r in episode.routes) r.url};
        continue;
      }
      final seen = urls[id]!;
      for (final route in episode.routes) {
        if (seen.add(route.url)) current.routes.add(route);
      }
      // A site can be the only one that remembers this particular episode.
      // Prefer a newer successful selection. On equal stamps keep the pin.
      if (title.updatedAt > selectedAt[id]! ||
          (title.updatedAt == selectedAt[id] && !current.pinned && episode.pinned)) {
        final match = current.routes.indexWhere((r) => r.url == episode.url);
        if (match >= 0) {
          current.route = match;
          current.pinned = episode.pinned;
          selectedAt[id] = title.updatedAt;
        }
      }
      if (current.position == 0 && episode.position > 0) {
        current.position = episode.position;
        current.duration = episode.duration;
      }
    }
  }
  aliases.remove(owner.name);
  final episodes = byEpisode.values.toList();
  if (episodic) {
    final numbers = {for (final e in episodes) e: _episodeNumber(e.name)};
    if (numbers.values.every((n) => n != null)) {
      episodes.sort((a, b) => numbers[a]!.compareTo(numbers[b]!));
    }
  }
  final previous = owner.episodes[owner.last];
  final resume = owner.last != 0 || owner.updatedAt != 0 || previous.position != 0;
  final active = byEpisode[key(previous)];
  final merged = VodTitle(
    owner.name,
    episodes,
    aliases: aliases.toList(),
    origins: origins,
    id: owner.id,
    year: owner.year,
    category: owner.category,
    poster: poster,
    rating: rating,
    info: {for (final entry in entries.reversed) ...entry.info},
    description: description,
    favorite: owner.favorite,
    seenEpisodes: owner.favorite && owner.seenEpisodes == 0 ? owner.episodes.length : owner.seenEpisodes,
    updatedAt: owner.updatedAt,
    last: resume && active != null ? episodes.indexOf(active) : 0,
    introSeconds: owner.introSeconds,
    endingSeconds: owner.endingSeconds,
  );
  final recent = group.reduce((a, b) => b.updatedAt > a.updatedAt ? b : a);
  if (recent.updatedAt > owner.updatedAt) _restorePlayback(merged, recent, overlay: true);
  return merged;
}

List<VodTitle> _mergeTitles(Iterable<VodTitle> items) {
  // Refresh a station's own record without resurrecting stale signed URLs.
  // Two private links have no scoped id and must always remain separate.
  final rows = items.toList();
  final latest = <String, int>{};
  for (final (i, t) in rows.indexed) {
    if (!t.subscribed) continue;
    latest[t.id] = i;
    for (final id in t.origins.values) {
      latest[id] = i;
    }
  }
  // A partial refresh of a merged cache entry only supersedes responding
  // stations. Preserve the others as backups, without their stale siblings.
  final list = <VodTitle>[];
  for (final (i, t) in rows.indexed) {
    if (t.origins.length > 1 && t.origins.values.any((id) => latest[id] != i)) {
      for (final origin in t.origins.entries) {
        if (latest[origin.value] != i) continue;
        final fallback = _stationTitle(t, origin.key, origin.value, null);
        if (fallback != null) list.add(fallback);
      }
    } else if (!t.subscribed || latest[t.id] == i) {
      list.add(t);
    }
  }
  if (list.length < 2) return list;
  final names = <_WorkKey, int>{};
  final parents = List<int>.generate(list.length, (i) => i);
  int root(int i) {
    while (parents[i] != i) {
      parents[i] = parents[parents[i]];
      i = parents[i];
    }
    return i;
  }

  // A later site can explicitly link two independently reported names. Join
  // both groups, not only the first match, preserving earliest display order.
  for (final (i, title) in list.indexed) {
    if (!title.subscribed) continue;
    final identity = _identity(title);
    for (final name in identity.names) {
      final index = names.putIfAbsent((identity.scope, name), () => i);
      if (index == i) continue;
      final a = root(i);
      final b = root(index);
      if (a != b) parents[max(a, b)] = min(a, b);
    }
  }
  final groups = <int, List<VodTitle>>{};
  for (final (i, title) in list.indexed) {
    (groups[root(i)] ??= []).add(title);
  }
  return [for (final group in groups.values) _combine(group)];
}
