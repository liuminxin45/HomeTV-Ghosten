part of 'library.dart';

String _slot(EpisodeSlot id) => jsonEncode([id.$1, id.$2, id.$3]);
int? _serialCode(EpisodeSlot slot) =>
    slot.$1 > 0 && slot.$2 > 0 && slot.$2 < 10000 && slot.$3.isEmpty ? slot.$1 * 10000 + slot.$2 : null;

/// Reconcile snapshots by episode identity, including the season. A newly
/// discovered mirror and a removed/restored episode never cause new alerts.
void _observe(Map<String, dynamic> state, Set<int> visible, {int? legacyCount}) {
  final old =
      (state['known'] as List<dynamic>?)?.cast<int>().toSet() ??
      (visible.toList()..sort()).take(legacyCount ?? visible.length).toSet();
  final fresh = visible.difference(old);
  final unseen =
      (state['news'] as List<dynamic>? ?? const []).cast<int>().toSet()
        ..removeWhere((value) => !visible.contains(value.abs()));
  final high = <int, int>{};
  for (final code in old) {
    final s = code ~/ 10000;
    if ((high[s] ?? 0) < code) high[s] = code;
  }
  for (final code in fresh) {
    unseen.add(code < (high[code ~/ 10000] ?? 0) ? -code : code);
  }
  state['known'] = old.union(visible).toList()..sort();
  state['news'] = unseen.toList()..sort();
}

extension MemberWatching on LivingLibrary {
  Map<String, dynamic>? _readState(VodTitle title) {
    final projection = _cinema;
    if (projection == null || !projection.groups.containsKey(title.id)) return null;
    final row = projection.book.rows[projection.idFor(title)] as Map<String, dynamic>?;
    return row?['watch'] as Map<String, dynamic>?;
  }

  Map<String, dynamic>? _state(Work work) => work.online == null ? null : _readState(work.online!);

  Map<String, dynamic> _writable(Work work) {
    final t = work.online, p = _cinema;
    if (kids || t == null || p == null || !p.groups.containsKey(t.id)) throw StateError('作品不可用');
    final row = p.book.rows.putIfAbsent(p.idFor(t), () => <String, dynamic>{}) as Map<String, dynamic>;
    return (row['watch'] ??= <String, dynamic>{}) as Map<String, dynamic>;
  }

  void _afterPlayback(CinemaProjection p, VodTitle t, int i) {
    final state = _readState(t);
    if (state == null) return;
    state.remove('manual');
    state.remove('hidden');
    (state['watched'] as Map<String, dynamic>?)?.remove(_slot(p.episodeFor(t, i)));
  }

  Set<int> _regular(CinemaProjection data, VodTitle title) => {
    for (final (i, _) in title.episodes.indexed)
      if (_serialCode(data.episodeFor(title, i)) case final code?) code,
  };

  void _projectWatching(CinemaProjection data) {
    // An upgrade has no reliable dates for its initial catalogue. A zero
    // baseline prevents a rescan, a new route or a play from implying import.
    final book = data.book;
    final baseline = book.firstAdditions == null;
    final additions = book.firstAdditions ??= <String, int>{};
    if (baseline) book.dirty = true;
    final stamp = baseline ? 0 : DateTime.now().millisecondsSinceEpoch;
    _metadata.clear();
    for (final source in _subscriptions) {
      for (final t in source.titles) {
        _metadata[t.id] = t;
      }
    }
    for (final t in data.titles) {
      final id = data.idFor(t);
      if (!additions.containsKey(id)) {
        additions[id] = stamp;
        book.dirty = true;
      }
      final row = data.book.rows[id] as Map<String, dynamic>?;
      var state = row?['watch'] as Map<String, dynamic>?;
      // v1.5.3 used "favorite" for both actions. Migrate once, before the
      // first independent favorite edit. Never infer future follows from it.
      final legacy = t.series && t.favorite && state?['follow'] == null;
      if (legacy) {
        final entry = data.book.rows.putIfAbsent(id, () => <String, dynamic>{}) as Map<String, dynamic>;
        state = (entry['watch'] ??= <String, dynamic>{}) as Map<String, dynamic>;
        state['follow'] = true;
        data.book.dirty = true;
      }
      if (state == null) continue;
      if (state['follow'] == true) {
        final before = jsonEncode([state['known'], state['news']]);
        _observe(state, _regular(data, t), legacyCount: legacy && t.seenEpisodes > 0 ? t.seenEpisodes : null);
        if (jsonEncode([state['known'], state['news']]) != before) data.book.dirty = true;
      }
      final flags = state['watched'] as Map<String, dynamic>?;
      final manual = state['manual'] as String?;
      if (flags != null || manual != null) {
        for (final (i, e) in t.episodes.indexed) {
          final slot = _slot(data.episodeFor(t, i));
          e.watchedOverride = flags?[slot] as bool?;
          if (manual == slot) t.last = i;
        }
      }
    }
  }

  bool hidden(Work w) =>
      w.online == null ? (_prefs.getBool('$_scope.hidden.${w.id}') ?? false) : _state(w)?['hidden'] == true;
  bool watched(Work w, int index) {
    if (w.online case final title?) return title.episodes.elementAtOrNull(index)?.watched ?? false;
    return _prefs.getBool('$_scope.watched.${w.id}') ?? false;
  }

  bool following(Work w) => !kids && (w.online?.series ?? false) && _state(w)?['follow'] == true;
  List<int> unread(Work w) => (_state(w)?['news'] as List<dynamic>? ?? const []).cast<int>();
  bool _available(VodEpisode e) => e.routes.any((route) {
    final url = route.url;
    if (url.startsWith('private:')) return _cinema?.privateFiles[url]?.available ?? false;
    return url.startsWith('https://') || url.startsWith('http://');
  });

  // Observed season/episode keys, never a provider's advertised episode
  // total. A gap fill is different from a new high episode.
  // Both label and action use the same verified, unwatched episode.
  // A noncontiguous update is an explicit choice, never an autoplay target.
  ({int index, int code, bool recovered})? playableUpdate(Work work) {
    final data = _cinema, title = work.online;
    if (data == null || title == null || !following(work)) return null;
    final pending = unread(work).toSet();
    if (pending.isEmpty) return null;
    int best = -1, latest = 0;
    for (final (i, e) in title.episodes.indexed) {
      if (e.watched) continue;
      final code = _serialCode(data.episodeFor(title, i));
      if (code == null || code <= latest || (!pending.contains(code) && !pending.contains(-code)) || !_available(e)) {
        continue;
      }
      best = i;
      latest = code;
    }
    return best < 0 ? null : (index: best, code: latest, recovered: pending.contains(-latest));
  }

  String homeUpdate(Work work) {
    final change = playableUpdate(work);
    if (change == null) return '';
    final latest = change.code;
    final season = latest ~/ 10000;
    final prefix = season > 1 ? '第 $season 季 · ' : '';
    return '$prefix${change.recovered ? '补齐' : '新增'}第 ${latest % 10000} 集';
  }

  DateTime? addedOn(Work work) {
    final data = _cinema;
    final title = work.online;
    if (kids || data == null || title == null || _online[work.id] != work || _demoIds.contains(work.id)) return null;
    final time = data.book.firstAdditions?[data.idFor(title)] ?? 0;
    return time <= 0 || time > DateTime.now().millisecondsSinceEpoch ? null : DateTime.fromMillisecondsSinceEpoch(time);
  }

  List<Work> get tracked {
    final list = _online.values.where(following).toList();
    list.sort((a, b) {
      final change =
          unread(a).isEmpty == unread(b).isEmpty
              ? 0
              : unread(a).isEmpty
              ? 1
              : -1;
      return change != 0 ? change : b.online!.updatedAt.compareTo(a.online!.updatedAt);
    });
    return list;
  }

  String episodeStatus(Work w) {
    final t = w.online;
    if (t == null || !t.series) return '';
    final changes = unread(w);
    if (changes.isNotEmpty) {
      final code = changes.last;
      final season = code.abs() ~/ 10000;
      final prefix = season > 1 ? '第 $season 季 · ' : '';
      return '$prefix${code < 0 ? '补齐第' : '更新至'} ${code.abs() % 10000} 集';
    }
    if (t.missingNext case final n?) return '第 $n 集暂缺';
    if (t.nextSeason) return '下一季可看';
    if (t.episodes.every((e) => e.watched)) return w.info['completed'] == '1' ? '已完结' : '已追平';
    if (t.episodes[t.resumeIndex].resume > Duration.zero || w.continuing) {
      return t.episodes[t.resumeIndex].name;
    }
    return EpisodeInventory.fromTitle(t, w.info).collectionLabel;
  }

  Future<void> _commit(Work w, void Function(Map<String, dynamic> state) edit) async {
    final p = _cinema;
    if (p == null || _online[w.id]?.online != w.online || w.online == null) throw StateError('作品已更新');
    final state = _writable(w);
    final before = jsonEncode(state);
    edit(state);
    if (jsonEncode(state) == before) return;
    _generation++;
    p.book.dirty = true;
    try {
      await p.book.save();
    } on Object {
      state
        ..clear()
        ..addAll(jsonDecode(before) as Map<String, dynamic>);
      rethrow;
    }
    if (_cinema != p) return;
    _revision++;
    _watchChanged();
  }

  Future<void> setFavorite(Work w, bool value) async {
    if (saved(w) != value) await toggle(w);
  }

  Future<void> setHidden(Work w, bool value) async {
    if (w.online == null) {
      if (!_catalog.containsKey(w.id)) throw StateError('作品已更新');
      await _prefs.setBool('$_scope.hidden.${w.id}', value);
      _watchChanged();
    } else {
      await _commit(w, (state) => state['hidden'] = value);
    }
  }

  Future<void> setFollowing(Work w, bool value) async {
    final t = w.online, data = _cinema;
    if (t == null || !t.series || data == null || kids) throw StateError('剧集不可用');
    if (following(w) == value) return;
    final actual = resolve(w);
    if (actual == null) throw StateError('剧集已移除');
    final ids = <String>{
      for (final origin in data.sources[t.id] ?? const <VodTitle>[]) ...[origin.id, ...origin.origins.values],
    };
    final name = member;
    if (ids.isNotEmpty) {
      final store = VodLibrary(name);
      await store.loadSources();
      if (_cinema != data || name != member) throw StateError('成员已切换');
      for (final s in store.sources) {
        for (final title in s.titles.where((t) => ids.contains(t.id))) {
          if (value) {
            s.followed.add(title.id);
          } else {
            s.followed.remove(title.id);
          }
        }
      }
      await store.saveSources();
    }
    if (_cinema != data || name != member) throw StateError('成员已切换');
    await _commit(actual, (state) {
      state['follow'] = value;
      state['news'] = <int>[];
      state['known'] = value ? (_regular(data, t).toList()..sort()) : <int>[];
    });
  }

  Future<void> markUpdatesRead(Work w) async {
    if (unread(w).isNotEmpty) await _commit(w, (state) => state['news'] = <int>[]);
  }

  Future<void> setWatched(Work w, int index, bool value, {bool through = false}) async {
    final title = w.online;
    if (title == null) {
      if (index != 0 || !_catalog.containsKey(w.id)) throw StateError('作品已更新');
      await _prefs.setBool('$_scope.watched.${w.id}', value);
      _watchChanged();
      return;
    }
    final p = _cinema;
    if (p == null || index < 0 || index >= title.episodes.length) throw StateError('选集已更新');
    final slot = p.episodeFor(title, index);
    if (through && _serialCode(slot) == null) throw StateError('请选择有集号的正片');
    final affected = <int>[];
    for (final (i, _) in title.episodes.indexed) {
      final n = p.episodeFor(title, i);
      if (i == index || through && n.$1 == slot.$1 && n.$2 > 0 && n.$2 <= slot.$2 && n.$3.isEmpty) affected.add(i);
    }
    await _commit(w, (state) {
      final flags = (state['watched'] ??= <String, dynamic>{}) as Map<String, dynamic>;
      for (final i in affected) {
        flags[_slot(p.episodeFor(title, i))] = value;
      }
      // A partial episode outside the selected range takes priority.
      if (title.episodes[title.last].resume == Duration.zero || affected.contains(title.last)) {
        state['manual'] = _slot(slot);
      }
    });
    if (p != _cinema) return;
    for (final i in affected) {
      title.episodes[i].watchedOverride = value;
    }
    if (_state(w)?['manual'] == _slot(slot)) title.last = index;
    if (!_subRecent.contains(w)) _subRecent = [..._subRecent, w];
    _watchChanged();
  }
}

extension LivingDiscovery on LivingLibrary {
  List<VodTitle> _candidates(VodTitle t) {
    final originals = _cinema?.sources[t.id] ?? const <VodTitle>[];
    final ids = <String>{
      for (final source in originals) ...[source.id, ...source.origins.values],
    };
    return [
      for (final id in ids)
        if (_metadata[id] case final candidate?) candidate,
      if ((_cinema?.hasPrivate(t) ?? false) ? _artwork?.match(t) : _artwork?.packaged(t) case final card?) card,
    ];
  }

  List<VodTitle> metadataChoices(Work work) {
    final title = work.online;
    if (title == null || kids) return [];
    return [..._candidates(title), if (_cinema?.hasPrivate(title) ?? false) ...?_artwork?.alternatives(title)];
  }

  String? metadataSelection(Work work) => _state(work)?['infoId'] as String?;
  Future<void> chooseMetadata(Work w, String? sourceId) async {
    final p = _cinema;
    if (sourceId != null && sourceId.isNotEmpty && !metadataChoices(w).any((t) => t.id == sourceId)) {
      throw StateError('资料不可用');
    }
    await _commit(w, (state) {
      if (sourceId == null) {
        state.remove('infoId');
      } else {
        state['infoId'] = sourceId;
      }
    });
    if (p != null && p == _cinema) {
      _project(p.titles);
      _watchChanged();
    }
  }

  Map<String, String> _infoFor(VodTitle title) {
    final pinned = _readState(title)?['infoId'] as String?;
    final choices = _candidates(title);
    if (pinned != null && pinned.isNotEmpty && (_cinema?.hasPrivate(title) ?? false)) {
      choices.addAll(_artwork?.alternatives(title) ?? []);
    }
    final info = <String, String>{};
    for (final candidate in choices) {
      if (pinned != null && pinned != candidate.id) continue;
      final source = _subscriptions.where((s) => candidate.id.startsWith('${s.id}:')).firstOrNull;
      final external = CinemaMetadata.external(candidate);
      if (source == null && !external) continue;
      final tag = external ? candidate.info['catalog']! : source!.name.trim();
      void add(String field, String? value) {
        if (value == null || value.isEmpty || info.containsKey(field)) return;
        info[field] = value;
        info['source.$field'] = candidate.id;
        if (candidate.info.containsKey('fetched')) info['time.$field'] = candidate.info['fetched']!;
        if (candidate.info.containsKey('language')) info['language.$field'] = candidate.info['language']!;
      }

      for (final field in candidate.info.entries) {
        if (field.key.startsWith('rank') ||
            !external && const {'episodeTotal', 'episodeUpdated', 'seasonSizes'}.contains(field.key)) {
          continue;
        }
        add(field.key, field.value);
      }
      if (!info.containsKey('rank') && _validRank(candidate.info)) {
        for (final field in candidate.info.entries.where((e) => e.key.startsWith('rank'))) {
          add(field.key, field.value);
        }
      }
      add('genre', candidate.category);
      add('poster', candidate.poster);
      add('description', candidate.description);
      if (tag.isNotEmpty && candidate.rating.isNotEmpty && !info.containsKey('rating')) {
        add('rating', candidate.rating);
        add('ratingSource', tag);
      }
      if (source != null && source.stale) {
        final last = DateTime.fromMillisecondsSinceEpoch(source.checkedAt);
        info['check'] = source.checkedAt == 0 ? '更新暂不可用' : '上次核对 ${last.month} 月 ${last.day} 日';
      }
    }
    if (pinned == null) _attachRelease(title, info);
    if (pinned != null) {
      info.putIfAbsent('description', () => '');
      info.putIfAbsent('poster', () => '');
    }
    return info;
  }

  bool _validRank(Map<String, String> info) {
    final rank = int.tryParse(info['rank'] ?? '') ?? 0;
    final date = DateTime.tryParse(info['rankDate'] ?? '');
    if (rank < 1 || date == null || info['rankSource'] == null || info['rankRegion'] == null) return false;
    final age = DateTime.now().difference(date);
    return !age.isNegative && age.inDays < 1;
  }

  /// Only show the latest dated list for each category. Mixing ranks across
  /// different providers or regions would falsely imply a single chart.
  Map<String, List<Work>> _charts() {
    final result = <String, List<Work>>{};
    for (final series in [false, true]) {
      final rows = _online.values.where((w) => w.online!.series == series && _validRank(w.info)).toList();
      if (rows.isEmpty) continue;
      String group(Work w) => '${w.info['rankDate']} ${w.info['rankRegion']} ${w.info['rankSource']}';
      rows.sort((a, b) => group(b).compareTo(group(a)));
      final best = group(rows.first);
      rows.removeWhere((w) => group(w) != best);
      rows.sort((a, b) => int.parse(a.info['rank']!).compareTo(int.parse(b.info['rank']!)));
      final info = rows.first.info;
      final date = DateTime.parse(info['rankDate']!);
      final label = series ? '热播剧集' : '热门电影';
      result['$label · ${info['rankRegion']} · ${date.month} 月 ${date.day} 日 · ${info['rankSource']}'] = rows;
    }
    return result;
  }

  String _cardKey(Work w) {
    if (w.online case final title?) {
      final key = _cinema?.groups[title.id] ?? title.id;
      return (!title.series && w.year > 0 && films.any((f) => f.title == w.title && f.year == w.year))
          ? '${w.title}:${w.year}'
          : key;
    }
    return w.isMusic ? w.id : '${w.title}:${w.year}';
  }

  static final _separator = RegExp(r'[,，、/／|；;\s]+');
  Iterable<String> _tags(Work w) sync* {
    for (final label in [w.genre, w.info['genres'], w.info['tags']]) {
      if (label == null) continue;
      for (final token in label.split(_separator).take(8)) {
        if (token.length > 1 && !const {'电视剧', '电影', '剧集', '其他', '未知', '网盘'}.contains(token)) {
          yield 'genre:$token';
        }
      }
    }
    // Retain full names including spaces. Do not match two unrelated people
    // just because they share a surname or share a name with a genre.
    for (final actor in w.castNames.take(16)) {
      if (actor != '未知') yield 'cast:$actor';
    }
    for (final name in (w.info['director'] ?? '').split(_actorSplit).take(5)) {
      if (name.isNotEmpty && name != '未知' && !name.contains('://')) yield 'director:$name';
    }
  }

  Map<String, List<Work>> homeRows() {
    final shelves = <String, List<Work>>{}, seen = <String>{};
    bool visible(Work w) => !w.isMusic && _inBrowse(w) && _cinema?.shelfExclusions[w.online?.id] == null && !hidden(w);
    final history = recent.where(visible).toList();
    final saved = favorites.where(visible).toList();
    final following = tracked.where(visible).toList();
    void row(String label, Iterable<Work> source, {int? limit}) {
      final added = source.where((w) => visible(w) && seen.add(_cardKey(w)));
      final values = (limit == null ? added : added.take(limit)).toList();
      if (values.isNotEmpty) shelves[label] = values;
    }

    row(
      '继续观看',
      history.where((w) {
        final t = w.online;
        if (position(w) <= Duration.zero && !w.continuing) return false;
        if (t == null) return true;
        final episode = t.episodes[t.resumeIndex];
        return !episode.watched && _available(episode);
      }),
    );
    if (!kids && prepared.isNotEmpty) row('为你准备好', _online.values.where((w) => prepared.contains(w.id)), limit: 12);
    row('追剧更新', following.where((w) => homeUpdate(w).isNotEmpty));
    final weights = <String, int>{};
    void learn(Work work, int weight) {
      for (final tag in _tags(work).toSet()) {
        final factor =
            tag.startsWith('director:')
                ? 3
                : tag.startsWith('cast:')
                ? 2
                : 1;
        weights[tag] = (weights[tag] ?? 0) + weight * factor;
      }
    }

    bool finished(Work w) => w.online?.episodes.every((e) => e.watched) ?? watched(w, 0);
    if (personalized) {
      for (final w in history.take(16)) {
        final complete = finished(w);
        final portion = progress(w);
        if (complete || portion > 0 || w.continuing || position(w) > Duration.zero) {
          learn(
            w,
            complete
                ? 5
                : w.continuing || portion >= .75
                ? 4
                : portion >= .25
                ? 2
                : 1,
          );
        }
      }
      for (final w in saved.take(16)) {
        learn(w, 3);
      }
      for (final w in following.take(16)) {
        learn(w, 3);
      }
    }
    final recentDates = <Work, DateTime>{
      for (final w in _online.values)
        if (visible(w))
          if (addedOn(w) case final date?) w: date,
    };
    final additions =
        recentDates.keys.toList()..sort((a, b) {
          final order = recentDates[b]!.compareTo(recentDates[a]!);
          return order != 0 ? order : a.id.compareTo(b.id);
        });
    row('最近添加', additions, limit: 8);
    final charts = _charts();
    final ranked = {
      for (final rows in charts.values)
        for (final w in rows) w.id,
    };
    final pool = <Work>[...?groups['今日推荐'], ..._online.values, ...films.skip(1), if (films.isNotEmpty) films.first];
    final ids = <String>{};
    final candidates =
        pool
            .where(
              (w) =>
                  ids.add(w.id) && visible(w) && !seen.contains(_cardKey(w)) && !ranked.contains(w.id) && !finished(w),
            )
            .toList();
    if (weights.isNotEmpty) {
      final scores = <String, int>{
        for (final w in candidates) w.id: _tags(w).toSet().fold(0, (v, tag) => v + (weights[tag] ?? 0)),
      };
      final order = {for (final (i, w) in candidates.indexed) w.id: i};
      candidates.sort((a, b) {
        final score = scores[b.id]!.compareTo(scores[a.id]!);
        return score == 0 ? order[a.id]!.compareTo(order[b.id]!) : score;
      });
    }
    final label =
        kids
            ? '少儿精选'
            : weights.isNotEmpty
            ? '为你推荐'
            : groups.isNotEmpty
            ? '今日推荐'
            : hasPrivateLibrary
            ? '影视库'
            : '精选短片';
    row(label, candidates, limit: groups.isNotEmpty ? 5 : 12);
    for (final chart in charts.entries) {
      row(chart.key, chart.value, limit: 20);
    }
    row('我的收藏', saved);
    for (final entry in groups.entries) {
      if (entry.key != '今日推荐') row(entry.key, entry.value);
    }
    if (shelves.isEmpty) row('观看记录', history);
    if (shelves.isEmpty) row(kids ? '少儿精选' : '重新观看', pool);
    if (!kids && shelves.isNotEmpty && music.isNotEmpty) shelves['随心听'] = music;
    return shelves;
  }
}
