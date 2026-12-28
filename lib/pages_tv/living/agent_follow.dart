part of 'agent_client.dart';

final _privateFollowLabel = RegExp(
  r'\.(?:mp4|m4v|mkv|mov|avi|ts|m2ts|webm|wmv|rmvb?|flv|mpg|mpeg|3gp|iso)$|\d{7,}|[a-z0-9_-]{26,}|(?:cookie|token|session|authorization|账号|用户|验证码)\s*[:=]',
  caseSensitive: false,
);

/// Older PCs see the newest target and one gap. No paths,
/// account slots, watch positions, web addresses or raw episode names.
List<Data> followTargets(
  LivingLibrary library,
  String scope,
  String Function(Work) reference, {
  bool expanded = false,
  CinemaQuality? quality,
  bool Function(Work, int, int)? excluded,
  bool Function(Work, int)? fillSeason,
  int cycle = 0,
}) {
  if (library.kids || !const ['follow', 'recent', 'library'].contains(scope)) return [];
  final recent = library.recent.where((w) => w.online?.series ?? false).take(12).map((w) => w.id).toSet();
  final result = <Data>[];
  final backfill = <Data>[];
  final extra = <List<Data>>[];
  var size = 0;
  for (final w in library.shelfWorks) {
    final t = w.online;
    if (t == null ||
        !t.series ||
        !safeFragment(w.displayTitle, 90) ||
        _privateFollowLabel.hasMatch(w.displayTitle) ||
        library.hidden(w)) {
      continue;
    }
    final kind =
        library.following(w)
            ? 'follow'
            : recent.contains(w.id)
            ? 'recent'
            : 'library';
    if (kind == 'library' && scope != 'library') continue;
    final inventory = EpisodeInventory.fromTitle(t, w.info);
    if (inventory.complete && !expanded) continue;
    // Don't send a private filename masquerading as a public show to the search agent.
    if (kind != 'follow' &&
        (w.year == 0 || inventory.total == null && inventory.updated == null && w.info['id'] == null)) {
      continue;
    }
    final seasons = <int, Set<int>>{};
    final available = <int, Set<int>>{};
    for (final ep in t.episodes) {
      final n = EpisodeInventory.numberOf(ep.name);
      if (n != null && n.number > 0 && n.season > 0 && ep.routes.isNotEmpty) {
        (seasons[n.season] ??= <int>{}).add(n.number);
        final cloud = ep.routes.any((r) => r.url.startsWith('private:q.'));
        final wantsCloud = kind == 'follow' && (fillSeason?.call(w, n.season) ?? false);
        if (ep.pinned || cloud || (!wantsCloud && ep.routes.any((r) => quality?.unavailable(r) != true))) {
          (available[n.season] ??= <int>{}).add(n.number);
        }
      }
    }
    if (seasons.isEmpty) continue;
    final keys = seasons.keys.toList()..sort();
    // The newest regular episode and an older hole are independent.
    // A published total is not a broadcast date. Codex must check release
    // evidence before returning a share for any projected next episode.
    final last = keys.last;
    if (last > 999) continue;
    final high = seasons[last]!.reduce((a, b) => a > b ? a : b);
    final cap = inventory.seasonLength(last) ?? (last == 1 ? inventory.total : null);
    final reported = inventory.updated;
    final ended = w.info['completed'] == '1';
    final latest =
        reported != null && reported > high
            ? reported
            : ended
            ? cap
            : high + 1;
    final hasNew = latest != null && latest > high && latest < 10000 && (cap == null || latest <= cap);
    (int, int)? hole;
    for (final season in keys) {
      final known = seasons[season]!;
      var next = 1;
      while (known.contains(next)) {
        next++;
      }
      final length = inventory.seasonLength(season);
      final history =
          known.any((n) => n > next) || length != null && next <= length || season == last && hasNew && next < latest;
      if (history && next < 10000 && !(season == last && next == latest)) {
        hole = (season, next);
        break;
      }
    }
    if (!expanded && !hasNew && hole == null) continue;
    final ref = reference(w);
    Data make(int season, int episode) => {
      'ref': ref,
      'title': w.displayTitle,
      'year': w.year,
      'season': season,
      'episode': episode,
      'kind': kind,
    };
    if (expanded) {
      final gaps = <Data>[];
      final seen = <(int, int)>{};
      void add(int season, int episode) {
        if (season > 0 &&
            episode > 0 &&
            season <= 999 &&
            episode <= 9999 &&
            seen.add((season, episode)) &&
            excluded?.call(w, season, episode) != true) {
          gaps.add(make(season, episode));
        }
      }

      // A projected next slot is a release check only. The PC must obtain
      // positive air-date evidence before it can propose a transfer.
      if (hasNew && !inventory.complete) add(last, latest);
      for (final season in keys.reversed) {
        final missing = inventory.releasedGaps(season, available[season] ?? const {}, ended: ended).toList();
        if (missing.isEmpty) continue;
        final resume = EpisodeInventory.numberOf(t.episodes[t.resumeIndex.clamp(0, t.episodes.length - 1)].name);
        if (resume != null && resume.season == season && missing.contains(resume.number + 1)) {
          add(season, resume.number + 1);
        }
        add(season, missing.first);
        for (var j = 0; j < missing.length && gaps.length < 20; j++) {
          add(season, missing[(cycle * 16 + j) % missing.length]);
        }
        if (gaps.length >= 20) break;
      }
      if (gaps.isNotEmpty) extra.add(gaps);
      if (extra.length >= 120) break;
      continue;
    }
    final bytes = utf8.encode(w.displayTitle).length + 200;
    if (size + bytes > 60000) break;
    size += bytes;
    if (hasNew) result.add(make(last, latest));
    if (hole != null) {
      final gap = make(hole.$1, hole.$2);
      if (!hasNew) {
        result.add(gap);
      } else {
        backfill.add(gap);
      }
    }
    if (result.length >= 120) break;
  }
  // Round robin. A long drama never consumes all 120 slots.
  for (var i = 0; i < 20 && expanded; i++) {
    for (final list in extra) {
      if (i >= list.length) continue;
      final gap = list[i];
      size += utf8.encode(gap['title'] as String).length + 200;
      if (result.length >= 120 || size > 60000) return result;
      result.add(gap);
    }
  }
  for (final gap in backfill) {
    size += utf8.encode(gap['title'] as String).length + 200;
    if (result.length >= 120 || size > 60000) break;
    result.add(gap);
  }
  return result;
}

bool sameFollowTarget(Data job, Data current) =>
    const ['ref', 'title', 'year', 'kind', 'season', 'episode'].every((k) => job[k] == current[k]);

extension _Follow on LivingAgent {
  Future<void> follow() async {
    final scope = flags['follow25'] as String;
    if (!active() || lib.member != index.member || !await paired()) return;
    final expanded = flags['gaps311'] == true;
    final quality = CinemaQuality(index.member);
    final hub = WatchHub.of(lib);
    if (expanded) await quality.load();
    if (!active() || lib.member != index.member || !lib.networkSearch) return;
    final known = (state['seenCloud311'] as List?)?.whereType<String>().toSet() ?? <String>{};
    String slotKey(Work w, int s, int n) => '${workRef(w)}.$s.$n';
    if (expanded) {
      // Do not recreate deliberately removed Quark files on subsequent sync.
      // An incomplete catalogue can suppress a write, never authorize one.
      for (final w in lib.shelfWorks.where(lib.following).take(120)) {
        if (w.online == null) continue;
        for (final ep in w.online!.episodes) {
          if (!ep.routes.any((r) => r.url.startsWith('private:q.'))) continue;
          final n = EpisodeInventory.numberOf(ep.name);
          if (n != null && known.length < 6000) known.add(slotKey(w, n.season, n.number));
        }
      }
      if (known.length != (state['seenCloud311'] as List?)?.length) {
        state['seenCloud311'] = known.toList();
        await save();
      }
    }
    final cycle = _now ~/ 86400;
    List<Data> targets() => followTargets(
      lib,
      scope,
      workRef,
      expanded: expanded,
      quality: quality,
      cycle: cycle,
      fillSeason: hub.fillsSeason,
      excluded: (w, s, n) => known.contains(slotKey(w, s, n)) || hub.preparingSlot(w, s, n),
    );
    final proofs = (state['followProofs'] ?? <String, dynamic>{}) as Data;
    final before = proofs.length;
    final following = lib.shelfWorks.where((w) => lib.following(w) && !lib.hidden(w)).take(120).map(workRef).toSet();
    proofs.removeWhere((id, v) => v is! Data || !following.contains(v['ref']) || (v['until'] as int) <= _now);
    final played = [
      if (flags['follow257'] == true && flags['importShares'] == true)
        for (final entry in proofs.entries)
          if (FollowPlayback.confirmed((entry.value as Data)['key'] as String)) entry.key,
    ];
    Data payload(List<Data> gaps, dynamic receipt) => {
      if (played.isNotEmpty) 'played': played,
      'items': gaps,
      if (receipt != null) 'ack': receipt,
      if (flags['follow257'] == true)
        'following': [
          for (final work in lib.shelfWorks.where((w) => lib.following(w) && !lib.hidden(w)).take(120)) workRef(work),
        ],
    };
    final scan = expanded ? Trial.start('follow', 'gaps') : null;
    final items = targets();
    scan?.end(metrics: {'count': items.length});
    final ack = state['followAck'];
    final span = Trial.start('follow', 'sync');
    late final Data result;
    try {
      result = await api.call('POST', 'follow', payload(items, ack), null, span.trace);
      span.end(metrics: {'count': items.length, 'ready': result['task'] is Data ? 1 : 0});
    } on Object catch (e) {
      span.end(status: Trial.failure(e), metrics: {'count': items.length});
      rethrow;
    }
    if (ack != null || played.isNotEmpty || before != proofs.length) {
      played.forEach(proofs.remove);
      if (proofs.isEmpty) state.remove('followProofs');
      state.remove('followAck');
      await save();
    }
    final job = result['task'];
    if (job is! Data || flags['importShares'] != true || !active() || lib.kids || !await paired()) return;
    if (job['save'] == true && job['kind'] != 'follow') return;
    if (!targets().any((r) => sameFollowTarget(job, r))) return;
    final revision = lib.catalogRevision;
    final grantVersion = hub.policyVersion;
    final owner = lib.shelfWorks.where((w) => workRef(w) == job['ref']).firstOrNull;
    if (owner == null) return;
    // Follow and hide toggles can change without replacing the catalogue.
    bool valid() =>
        active() &&
        lib.member == index.member &&
        !lib.kids &&
        lib.catalogRevision == revision &&
        lib.networkSearch &&
        hub.policyVersion == grantVersion &&
        !hub.preparingSlot(owner, job['season'] as int, job['episode'] as int) &&
        !lib.hidden(owner) &&
        (job['kind'] != 'follow' || lib.following(owner));
    final receipt = await QuarkIndex.importFollow(index.member, job, active: valid, trace: span.trace);
    final outcome = receipt['status'];
    if (outcome == 'indexed' && receipt['localProof'] is String && flags['follow257'] == true) {
      if (proofs.length >= 120) proofs.remove(proofs.keys.first);
      proofs[job['id'] as String] = {'ref': job['ref'], 'key': receipt['localProof'], 'until': _now + 30 * 86400};
      state['followProofs'] = proofs;
    }
    final legacy =
        flags['follow257'] != true &&
        const {
          'network_error',
          'share_expired',
          'share_denied',
          'no_episode',
          'incomplete_listing',
          'invalid_data',
        }.contains(outcome);
    final answer = {'id': job['id'], 'status': legacy ? 'unavailable' : outcome};
    state['followAck'] = answer;
    await save();
    if (!active() || !await paired()) return;
    await api.call('POST', 'follow', payload(targets(), answer), null, span.trace);
    state.remove('followAck');
    await save();
    LivingAgent.fastUntil = DateTime.now().add(const Duration(minutes: 1));
  }
}
