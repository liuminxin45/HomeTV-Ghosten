part of 'agent_client.dart';

extension _Commands on LivingAgent {
  String workRef(Work w) => 'w_${tag([api.grant, index.member, w.id]).substring(0, 32)}';
  String workRev(Work w) =>
      'r_${tag([
        w.id,
        lib.saved(w),
        lib.following(w),
        lib.hidden(w),
        w.online!.last,
        w.online!.updatedAt,
        for (int i = 0; i < w.online!.episodes.length; i++) [w.online!.episodes[i].name, lib.watched(w, i)],
      ]).substring(0, 32)}';

  Data workRow(Work w) {
    final t = w.online!;
    return {
      'ref': workRef(w),
      'rev': workRev(w),
      'episodes': t.episodes.length,
      'variants': t.episodes.fold<int>(0, (n, e) => n + e.routes.length),
      if (flags['titles'] == true) ...{
        if (safeFragment(w.title)) 'title': w.title,
        ...lib.artworkReport(w),
        'favorite': lib.saved(w),
        'follow': lib.following(w),
        'hidden': lib.hidden(w),
        'watched': lib.watched(w, t.last),
      },
    };
  }

  Data page(Iterable<Data> records, int offset) {
    final all = records.toList();
    return {'items': all.skip(offset).take(50).toList(), 'offset': offset, 'total': all.length};
  }

  Future<Data> execute(Data cmd) async {
    final op = cmd['op'] as String;
    final args = cmd['args'] as Data;
    final offset = (args['offset'] as int? ?? 0).clamp(0, 10000000);
    final target = (cmd['targetRefs'] as List).firstOrNull;
    if (cmd['grantRef'] != api.grant ||
        cmd['expiresAt'] is! int ||
        (cmd['expiresAt'] as int) <= _now ||
        !await paired()) {
      throw const FormatException();
    }
    final approved = cmd['approved'] == true;
    if (op == 'share.import') {
      if (flags['importShares'] != true ||
          !approved ||
          args['bundle'] != false ||
          (args['title'] != '' && !safeFragment(args['title'])) ||
          !RegExp(r'^[a-zA-Z0-9]{12}$').hasMatch(args['code'] as String)) {
        throw const FormatException();
      }
      LivingAgent.fastUntil = DateTime.now().add(const Duration(minutes: 1));
      return QuarkIndex.importShare(
        index.member,
        args,
        active: () => lib.member == index.member && !lib.kids && (_now < (cmd['expiresAt'] as int)),
      );
    }
    if (flags['management'] != true) throw const FormatException();
    final works = lib.agentWorks.where((w) => w.online != null).toList();
    final all = index.items.values.where((e) => e.available);
    final canSee = flags['titles'] == true;
    if (op == 'library.summary') {
      // Count excluded groups locally. No folder labels or raw file names
      // leave the device. Count season markers separately to expose a false
      // positive even when it never became a work in the catalogue.
      final excluded = <String, int>{};
      if (canSee) {
        final marker = RegExp(r'(?:s\d{1,3}[ ._-]*ep?\d{1,4}|第\s*\d+\s*集)', caseSensitive: false);
        final range = RegExp(r'(ep?|第)\s*(\d+)集?\s*([-‐–—~至到+、])\s*(ep?|第)?\s*(\d+)(.{0,2})', caseSensitive: false);
        void bump(String key) => excluded[key] = (excluded[key] ?? 0) + 1;
        for (final row in all.where((e) => e.status == 'extra')) {
          final base = normalizeMediaText(row.file.name).replaceFirst(RegExp(r'\.[a-zA-Z0-9]{2,5}$'), '');
          final reason = specialMediaReason(base, row.file.folders) ?? 'other';
          excluded[reason] = (excluded[reason] ?? 0) + 1;
          if (marker.hasMatch(base)) bump('numbered');
          if (reason == 'leaf_multi') {
            final pair = range.firstMatch(base);
            if (pair == null) {
              bump('unclassified');
              continue;
            }
            final left = int.tryParse(pair[2]!);
            final right = int.tryParse(pair[5]!);
            bump(pair[4] == null ? 'bare' : 'explicit');
            bump(pair[3] == '-' ? 'dash' : 'separator');
            bump(pair[5]!.length > 3 ? 'long' : 'short');
            if (left != null && right != null) {
              bump(
                left == right
                    ? 'repeat'
                    : left > right
                    ? 'backward'
                    : 'forward',
              );
            }
            final after = pair[6]!.trim();
            bump(
              after.isEmpty
                  ? 'end'
                  : RegExp(r'^[a-z]', caseSensitive: false).hasMatch(after)
                  ? 'letters'
                  : 'punctuation',
            );
            if (marker.allMatches(base).length > 1) bump('multiple');
          }
        }
      }
      return {
        if (canSee) 'exclusions': excluded,
        'files': all.length,
        'works': works.length,
        'accounts': await QuarkIndex.accountStats(index.member),
        ...lib.metadataStats,
        'unavailable': index.items.length - all.length,
        for (final k in [
          'pending',
          'review',
          'failed',
          'queued',
          'unknown',
          'applied',
          'manual',
          'local',
          'provided',
          'extra',
        ])
          k: all.where((e) => e.status == k).length,
      };
    }
    if (op == 'changes.list') {
      final history = state['history'] as Data? ?? <String, dynamic>{};
      final changed = {
        for (final e in all)
          if (e.status == 'applied' && e.data['batch'] is String) e.data['batch']: e,
      };
      return page([
        for (final batch in history.keys.toList().reversed)
          if (changed[batch] case final item?)
            if (history[batch] case {
              'rev': final String rev,
              'until': final int until,
            } when rev == item.rev && until > _now)
              {
                'ref': item.ref,
                'rev': item.rev,
                'batchId': batch,
                if (canSee && safeFragment(item.title)) 'title': item.title,
              },
      ], offset);
    }
    if (op == 'issues.list') {
      return page(
        all.where((e) => const ['review', 'unknown', 'failed', 'pending', 'queued'].contains(e.status)).map((e) {
          return {
            'ref': e.ref,
            'rev': e.rev,
            if (canSee) ...{
              'status': e.status,
              if (safeFragment(e.hint, 160)) 'nameHint': e.hint,
              if (safeFragment(e.title)) 'title': e.title,
              if (safeFragment(e.data['suggestion'])) 'suggestion': e.data['suggestion'],
            },
            for (final k in ['season', 'episode'])
              if (e.data['suggested$k'] != null || e.data[k] != null) k: e.data['suggested$k'] ?? e.data[k],
          };
        }),
        offset,
      );
    }
    if (op == 'works.list') return page(works.map(workRow), offset);
    if (op == 'work.inspect' || op == 'episodes.gaps' || op == 'variants.list') {
      final w = works.firstWhere((w) => workRef(w) == target);
      final t = w.online!;
      if (op == 'work.inspect') return page([workRow(w)], offset);
      final seasons = <int, Set<int>>{};
      final variants = <Data>[];
      final revision = workRev(w);
      for (final e in t.episodes) {
        final slot = slotOf(e.name, series: t.series);
        (seasons[slot.$1] ??= {}).add(slot.$2);
        variants.add({
          'ref': workRef(w),
          'rev': revision,
          'season': slot.$1,
          'episode': slot.$2,
          'variants': e.routes.length,
        });
      }
      if (op == 'variants.list') return page(variants, offset);
      return page(
        seasons.entries.map((entry) {
          final max = entry.value.fold<int>(0, (v, n) => n > v ? n : v);
          return {
            'ref': workRef(w),
            'rev': revision,
            'season': entry.key,
            'missing': [
              for (int i = 1; i < max && i <= 1000; i++)
                if (!entry.value.contains(i)) i,
            ],
          };
        }),
        offset,
      );
    }
    if (!approved) throw const FormatException();
    if (op == 'share.listChanges') {
      await QuarkIndex.refresh(index.member, active: active, force: true);
      return {'changed': active() ? 0 : 1};
    }
    final history = state['history'] as Data? ?? <String, dynamic>{};
    history.removeWhere((_, v) => ((v as Data)['until'] as int) < _now);
    final undo = op == 'changes.undo';
    final prev = undo ? (history[args['batchId']] as Data?) : null;
    if (undo && prev == null) throw StateError('expired');
    final ref = prev?['ref'] ?? target;
    final rev = prev?['rev'] ?? cmd['expectedRev'];
    final batch = opaque('b');
    final record = <String, dynamic>{'ref': ref, 'until': _now + 604800};
    final action = prev?['op'] as String? ?? op;
    record['op'] = action;
    if (action == 'name.propose' || action == 'job.retry') {
      final item = all.firstWhere((e) => e.ref == ref);
      if (rev != item.rev || item.file.overrideTitle.isNotEmpty || item.status == 'extra') throw StateError('stale');
      if (undo) {
        if (item.data['batch'] != args['batchId']) throw StateError('stale');
        item.data = {...item.data['before'] as Data, 'rev': opaque('r')};
      } else {
        final before =
            Map<String, dynamic>.of(item.data)
              ..remove('before')
              ..remove('batch');
        final next = <String, dynamic>{'batch': batch, 'before': before, 'suggestion': null};
        if (op == 'job.retry') {
          if (!item.sendable || item.status == 'queued') throw StateError('stale');
          next.addAll({'status': 'pending'});
        } else {
          final s = args['season'] ?? item.data['season'] ?? 0;
          final e = args['episode'] ?? item.data['episode'] ?? 0;
          if (!safeFragment(args['title']) ||
              s is! int ||
              s < 0 ||
              s > 999 ||
              e is! int ||
              e < 0 ||
              e > 9999 ||
              (s == 0) != (e == 0)) {
            throw const FormatException();
          }
          next.addAll({'status': 'manual', 'title': args['title'], 'locked': true, 'season': s, 'episode': e});
        }
        item.change(next);
      }
      record['rev'] = item.rev;
      if (!await index.commit(active: active)) throw StateError('stale');
      if (active()) await lib.refreshPublic();
    } else {
      final work = works.firstWhere((w) => workRef(w) == ref);
      if (workRev(work) != rev) throw StateError('stale');
      final value = (prev?['value'] ?? args['value']) as bool;
      final i = work.online!.last;
      switch (action) {
        case 'favorite.set':
          record['value'] = lib.saved(work);
          await lib.setFavorite(work, value);
        case 'follow.set':
          record['value'] = lib.following(work);
          await lib.setFollowing(work, value);
        case 'watched.set':
          record['value'] = lib.watched(work, i);
          await lib.setWatched(work, i, value);
        case 'continue.hide':
          record['value'] = lib.hidden(work);
          await lib.setHidden(work, value);
        default:
          throw const FormatException();
      }
      record['rev'] = workRev(lib.resolve(work) ?? work);
    }
    if (undo) {
      history.remove(args['batchId']);
    } else {
      history[batch] = record;
    }
    while (history.length > 500) {
      history.remove(history.keys.first);
    }
    state['history'] = history;
    return {'changed': 1, if (!undo) 'batchId': batch};
  }

  Future<void> commands() async {
    final data = await api.call('GET', 'commands?wait=0');
    final receipts = state['receipts'] as Data? ?? <String, dynamic>{};
    for (final c in (data['commands'] as List).cast<Data>().take(5)) {
      if (!active()) return;
      final id = c['commandId'] as String;
      if (!RegExp(r'^c_[a-f0-9]{32}$').hasMatch(id)) continue;
      Data receipt;
      if (receipts.containsKey(id)) {
        receipt = receipts[id] as Data;
      } else {
        if (c['approved'] == true) {
          // Persist intent BEFORE a possible remote side effect. A process death
          // between transfer and reply must never authorize another transfer.
          receipts[id] =
              c['op'] == 'share.import'
                  ? <String, dynamic>{
                    'status': 'applied',
                    'result': <String, dynamic>{'status': 'pending', 'count': 0},
                  }
                  : <String, dynamic>{'status': 'stale'};
          while (receipts.length > 128) {
            receipts.remove(receipts.keys.first);
          }
          state['receipts'] = receipts;
          await save();
          if (!await paired() || !active()) return;
        }
        try {
          final result = await execute(c);
          receipt = {'status': 'applied', 'result': result};
        } on StateError {
          receipt = {'status': 'stale'};
        } on Object {
          receipt = {'status': 'rejected'};
        }
        if (c['approved'] == true) {
          receipts[id] = receipt;
          await save();
        }
      }
      if (index.member != lib.member || lib.kids) return;
      await api.call('POST', 'commands/$id/receipt', receipt);
    }
  }
}
