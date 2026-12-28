part of 'agent_client.dart';

/// Verify the complete reply before mutating even one row. A model knows
/// neither the local record key nor the approval status of a command.
bool validReply(List<Data> sent, List<Data> results) {
  const keys = {
    'ref',
    'rev',
    'status',
    'title',
    'year',
    'kind',
    'season',
    'episode',
    'edition',
    'evidence',
    'alternatives',
  };
  const evidence = {
    'name',
    'parent',
    'neighbors',
    'candidate',
    'homophone',
    'glyph',
    'alias',
    'year_mark',
    'season_mark',
    'episode_mark',
    'edition_mark',
    'extra_mark',
    'multi_mark',
    'conflict',
    'insufficient',
  };
  final expected = {for (final row in sent) row['ref']: row};
  if (sent.isEmpty || sent.length > 32 || sent.length != results.length || expected.length != sent.length) return false;
  bool intOrNull(Object? v, int min, int max) => v == null || v is int && v >= min && v <= max;
  for (final r in results) {
    final row = expected.remove(r['ref']);
    if (row == null || row['rev'] != r['rev'] || r.length != keys.length || !keys.containsAll(r.keys)) return false;
    final kind = r['kind'], status = r['status'], title = r['title'], season = r['season'], episode = r['episode'];
    final clues = r['evidence'], alt = r['alternatives'];
    if (!const ['suggest', 'review', 'unknown'].contains(status) ||
        !const [null, 'movie', 'episode', 'extra', 'multi'].contains(kind)) {
      return false;
    }
    if (!intOrNull(r['year'], 1800, 2199) || !intOrNull(season, 1, 999) || !intOrNull(episode, 1, 9999)) return false;
    if (title != null && !safeFragment(title) || r['edition'] != null && !safeFragment(r['edition'], 32)) return false;
    if (clues is! List ||
        clues.isEmpty ||
        clues.length != clues.toSet().length ||
        !clues.every(evidence.contains) ||
        alt is! List ||
        alt.length > 3 ||
        !alt.every(safeFragment) ||
        alt.toSet().length != alt.length ||
        alt.contains(title)) {
      return false;
    }
    if (status == 'unknown' &&
        ([title, season, episode, kind, r['year'], r['edition']].any((v) => v != null) || alt.isNotEmpty)) {
      return false;
    }
    if ((kind == 'movie' || kind == null) && (season != null || episode != null)) return false;
    if ((kind == 'multi' || kind == 'extra') && (episode != null || status != 'review')) return false;
    if (status == 'suggest') {
      if (title == null ||
          !(row['candidates'] as List).contains(title) ||
          alt.isNotEmpty ||
          !['movie', 'episode'].contains(kind) ||
          clues.any(const {'insufficient', 'conflict', 'multi_mark', 'extra_mark'}.contains)) {
        return false;
      }
      if (kind == 'episode') {
        final mark = slotOf(row['nameHint'] as String, defaultSeason: season as int? ?? 1);
        if (season == null || episode == null || mark.$2 > 0 && (mark.$1 != season || mark.$2 != episode)) return false;
      }
    }
  }
  return expected.isEmpty;
}

/// Only definite failures are eligible for another cloud request. A lost
/// POST response keeps the saved job ID so its result is polled first.
abstract final class NameRetry {
  static void fail(NameItem item, int now, {required bool retryable}) {
    if (item.status != 'queued' || item.locked) return;
    final retries = item.data['retries'] as int? ?? 0;
    item.change({'status': 'failed', 'retryAt': retryable && retries < 2 ? now + (retries == 0 ? 60 : 120) : null});
  }

  static List<NameItem> select(Iterable<NameItem> rows, Data flags, int now, {List<NameItem>? siblings}) {
    if ((flags['remaining'] as int? ?? 0) <= 0 || (flags['retryAfterSeconds'] as int? ?? 0) > 0) return [];
    final fresh = rows.where((e) => e.status == 'pending' && e.sendable);
    final retry = rows.where(
      (e) =>
          e.status == 'failed' &&
          e.sendable &&
          e.data['retryAt'] is int &&
          (e.data['retryAt'] as int) <= now &&
          (e.data['retries'] as int? ?? 0) < 2,
    );
    // At most two independent episode samples per equivalent stem. Only
    // their sanitized hints reach the PC. Keep the covered refs on-device
    // and bind every deferred decision to the revision queued below.
    if (siblings == null) return fresh.followedBy(retry).take(16).toList();
    final groups = <(String, String), List<NameItem>>{};
    for (final e in fresh.followedBy(retry)) {
      (groups[(e.coverageKey, e.status)] ??= []).add(e);
    }
    final chosen = <NameItem>[];
    for (final bucket in groups.values) {
      final first = bucket.first;
      final distinct = bucket.where((e) => e.marker != first.marker).firstOrNull;
      if (chosen.length + (distinct == null ? 1 : 2) > 16 || siblings.length >= 240) break;
      chosen.add(first);
      if (distinct != null) chosen.add(distinct);
      // Do not repeatedly pay for indistinguishable inputs with no marker.
      // They remain unresolved unless a local marker independently exists.
      siblings.addAll(bucket.where((e) => e != first && e != distinct).take(240 - siblings.length));
    }
    return chosen;
  }

  static void queued(NameItem item) {
    final count = item.status == 'failed' ? (item.data['retries'] as int? ?? 0) + 1 : 0;
    item.change({'status': 'queued', 'retries': count, 'retryAt': null});
  }
}

extension _Jobs on LivingAgent {
  Future<void> identify() async {
    if (flags['v'] != 1 || flags['provider'] != 'cloud') return;
    final pending = state['job'] as Data?;
    final rows = index.items.values;
    if (pending == null) {
      final lost = rows.where((e) => e.status == 'queued');
      if (lost.isNotEmpty) {
        for (final i in lost) {
          NameRetry.fail(i, _now, retryable: true);
        }
        await index.commit(active: active);
      }
      final siblings = <NameItem>[];
      final batch = NameRetry.select(rows, flags, _now, siblings: siblings);
      if (batch.isEmpty || !await paired()) return;
      final id = opaque('j');
      final refs = <Data>[];
      final payload = <Data>[];
      for (final e in batch) {
        final item = index.query(e);
        final ref = opaque('f'), rev = opaque('r');
        NameRetry.queued(e);
        refs.add({'file': e.ref, 'version': e.rev, 'ref': ref, 'rev': rev});
        payload.add({...item, 'ref': ref, 'rev': rev});
      }
      for (final e in siblings) {
        NameRetry.queued(e);
        refs.add({'file': e.ref, 'version': e.rev, 'local': true});
      }
      if (!await index.commit(active: active)) return;
      state['job'] = {'id': id, 'refs': refs, 'start': _now};
      await save();
      if (!await paired()) return;
      await api.call('POST', 'jobs', {
        'type': 'media.identify.v1',
        'grantRef': api.grant,
        'jobId': id,
        'payload': {'items': payload},
      }, id);
      return;
    }
    final id = pending['id'] as String;
    final refs = (pending['refs'] as List).cast<Data>();
    final byFile = {for (final e in rows) e.ref: e};
    final inputs = <Data>[];
    final byRef = <String, NameItem>{};
    final siblings = <NameItem>[];
    for (final link in refs) {
      final item = byFile[link['file']];
      if (item == null || !item.sendable || item.rev != link['version'] || item.status != 'queued') continue;
      if (link['local'] == true) {
        siblings.add(item);
        continue;
      }
      inputs.add({...index.query(item), 'ref': link['ref'], 'rev': link['rev']});
      byRef[link['ref'] as String] = item;
    }
    final cancel = inputs.length + siblings.length != refs.length || _now - (pending['start'] as int) > 600;
    final response = await api.call(cancel ? 'DELETE' : 'GET', 'jobs/$id');
    if (!active() || const ['queued', 'running'].contains(response['status'])) return;
    final result = response['result'] as Data?;
    final returned = (result?['results'] as List?)?.whereType<Data>().toList() ?? <Data>[];
    final ok =
        !cancel &&
        response['jobId'] == id &&
        response['status'] == 'succeeded' &&
        result?.length == 1 &&
        validReply(inputs, returned);
    if (!await paired()) return;
    if (!ok) {
      final retryable =
          response['jobId'] == id &&
          (const {'failed', 'expired'}.contains(response['status']) || cancel && response['status'] == 'cancelled');
      for (final e in byRef.values.followedBy(siblings)) {
        NameRetry.fail(e, _now, retryable: retryable);
      }
    } else {
      final history = state['history'] as Data? ?? <String, dynamic>{};
      index.applyVerified(
        {for (final r in returned) byRef[r['ref']]!: r},
        siblings: siblings,
        autoApply: flags['autoApply'] == true,
        history: history,
        now: _now,
      );
      state['history'] = history;
    }
    if (!await index.commit(active: active) && !active()) return;
    state.remove('job');
    await save();
    if (ok && active() && byRef.values.followedBy(siblings).any((e) => e.status == 'applied')) {
      await lib.refreshPublic();
    }
    await api.call('POST', 'jobs/$id/ack', {});
  }
}
