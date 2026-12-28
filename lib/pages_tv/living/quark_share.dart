part of 'quark_store.dart';

/// One foreground idle slice across all accounts. A user-requested, single
/// directory import may run longer and is cancelled on navigation.
final class _PageBudget {
  _PageBudget({this.manual = false, this.limit = maxPages, Stopwatch? elapsed})
    : _elapsed = elapsed ?? (Stopwatch()..start());
  static const maxPages = 8;
  static const duration = Duration(seconds: 15);
  final bool manual;
  final int limit;
  final Stopwatch _elapsed;
  int pages = 0;
  bool get full => !manual && (pages >= limit || _elapsed.elapsed >= duration);
}

/// Only the direct folder listing below this exact entry is monitored.
/// The drive root is consulted once per authorization. Never follow an old
/// pinned directory or infer membership from a display-name prefix.
final class _ShareScope {
  _ShareScope(this.owner, this.account, this.createClient, this.active, this.budget, this.clock);
  static const entryName = '来自：分享';
  static const _interval = 10 * 60 * 1000;
  static const _bad = QuarkStoreError('目录清单不完整，已保留现有影片');
  static const _paused = QuarkStoreError('已暂停收录');
  static String key(String slot) => 'qi.share.$slot';
  static String _garbage(String slot) => 'qi.retired.$slot';

  final String owner;
  final QuarkBinding account;
  final QuarkIndexClient? createClient;
  final bool Function()? active;
  final _PageBudget budget;
  final DateTime Function() clock;
  final _run = _Run();
  String get _slot => account._slot;
  int get _now => clock().millisecondsSinceEpoch;
  int imported = 0;
  late _Json _state;

  // Queue old pages before replacing the manifest. After a power failure
  // never erase a journal which is still referenced by the live manifest.
  static Future<List<_Journal>> _retired(String slot) async {
    final raw = await QuarkIndex._read(_garbage(slot));
    if (raw == null) return [];
    return (jsonDecode(raw) as List<dynamic>).cast<_Json>().map(_Journal.parse).toList();
  }

  static Future<void> retire(String slot, Iterable<_Journal> journals) async {
    if (journals.isEmpty) return;
    final old = await _retired(slot);
    await QuarkIndex._write(_garbage(slot), [...old, ...journals]);
  }

  static Future<void> clean(String slot) async {
    final queue = await _retired(slot);
    if (queue.isEmpty) return;
    final used = <String>{
      for (final r in await QuarkIndex._all())
        for (final j in [r._live, r._draft].nonNulls) j.token,
    };
    for (final j in queue) {
      if (!used.contains(j.token)) await QuarkIndex._erase(j);
    }
    await QuarkIndex._delete(_garbage(slot));
  }

  void _guard() {
    if (_run.stopped || !(active?.call() ?? true)) throw _paused;
  }

  Future<QuarkBinding> _current() async {
    final binding = await QuarkIndex._check(owner, account);
    _guard();
    if (binding.expired) throw const QuarkStoreError('请先重新授权');
    return binding;
  }

  Future<QuarkPage> _page(String id, int number) async {
    final a = await QuarkStore._serial(_current);
    if (budget.full) throw _paused;
    budget.pages++;
    final result = await QuarkIndex._withApi(
      owner,
      a,
      (api) => api.list(id, page: number),
      run: _run,
      createClient: createClient,
    );
    _guard();
    return result;
  }

  // Validate raw rows BEFORE ignoring loose files. A page containing only
  // documents still counts as a page, never as end of listing.
  static int _validate(QuarkPage page, String parent, int number, int? expected) {
    const size = QuarkPage.pageSize;
    final total = page.total ?? (page.verifiedEmpty ? 0 : null);
    if (total == null ||
        total < 0 ||
        (expected != null && total != expected) ||
        (page.page != null && page.page != number) ||
        (page.parentId != null && page.parentId != parent) ||
        (total == 0 && !(page.verifiedEmpty && number == 1)) ||
        (total > 0 && (number - 1) * size >= total) ||
        page.items.length != min(size, total - (number - 1) * size) ||
        page.more != (total > number * size) ||
        page.items.any((e) => e.id.isEmpty || e.id == '0' || e.id == parent || e.name.trim().isEmpty)) {
      throw _bad;
    }
    return total;
  }

  Future<void> _storeCursor() => QuarkStore._serial(() async {
    await _current();
    await QuarkIndex._write(key(_slot), _state);
  });

  /// Store IDs of raw rows for completeness checks. Outside the scope
  /// never retain other names, paths, or videos.
  static List<String> _row(QuarkItem item, String parent) => [
    item.id,
    if (item.folder && (parent != '0' || item.name == entryName)) item.name,
  ];

  Future<({int start, Map<String, String> folders})?> _listing(String id) async {
    final cursor = _state['cursor'] as _Json?;
    final resume = cursor != null && cursor['id'] == id;
    final start = resume ? cursor['start'] as int : _now;
    final rows = resume ? (cursor['rows'] as List<dynamic>).cast<List<dynamic>>().toList() : <List<dynamic>>[];
    var page = resume ? cursor['page'] as int : 1;
    int? total = resume ? cursor['total'] as int : null;
    final ids = rows.map((e) => e.first as String).toSet();
    try {
      // Recheck the exact boundary on a resumed multi-page listing. A
      // changed total, shifted row or duplicate invalidates this observation.
      if (resume) {
        if (budget.full) return null;
        final boundary = await _page(id, page - 1);
        _validate(boundary, id, page - 1, total);
        if (rows.length != (page - 1) * QuarkPage.pageSize || ids.length != rows.length) throw _bad;
        for (final (offset, item) in boundary.items.indexed) {
          if (!listEquals(rows[(page - 2) * QuarkPage.pageSize + offset], _row(item, id))) throw _bad;
        }
      }
      while (!budget.full) {
        final result = await _page(id, page);
        total = _validate(result, id, page, total);
        for (final item in result.items) {
          if (!ids.add(item.id)) throw _bad;
          rows.add(_row(item, id));
        }
        if (!result.more) {
          if (rows.length != total) throw _bad;
          _state.remove('cursor');
          return (
            start: start,
            folders: {
              for (final row in rows)
                if (row.length == 2) row.first as String: row.last as String,
            },
          );
        }
        page++;
      }
      if (rows.isNotEmpty) {
        _state['cursor'] = {'id': id, 'start': start, 'rows': rows, 'page': page, 'total': total};
        await _storeCursor();
      }
      return null;
    } on QuarkStoreError catch (error) {
      if (identical(error, _bad)) {
        _state.remove('cursor');
        await _storeCursor();
      }
      rethrow;
    }
  }

  Future<void> run({
    required bool force,
    bool explicit = false,
    bool listOnly = false,
    QuarkDirectory? selected,
    Future<bool> Function(int added, int removed)? confirm,
  }) async {
    if (owner == '儿童') throw const QuarkStoreError('儿童档案无法连接网盘');
    final previous = QuarkIndex._active[_slot];
    if (_QuarkImport._busy.contains(_slot) && !listOnly) {
      if (explicit) throw _paused;
      return;
    }
    if (previous != null && !explicit) return;
    previous?.stop();
    QuarkIndex._active[_slot] = _run;
    final started = Stopwatch()..start();
    final beforePages = budget.pages;
    var cancelled = false;
    var failed = false;
    try {
      _state = await QuarkStore._serial(() async {
        await _current();
        await clean(_slot);
        final raw = await QuarkIndex._read(key(_slot));
        final state = raw == null ? <String, dynamic>{} : jsonDecode(raw) as _Json;
        if (state['version'] != account._version) return <String, dynamic>{'version': account._version};
        return state;
      });
      if (_state['entry'] == null) {
        if (!force && _now < (_state['retry'] as int? ?? 0)) return;
        final located = await _listing('0');
        if (located == null) return;
        if (located.folders.length != 1) {
          _state['retry'] = _now + _interval;
          await _storeCursor();
          throw const QuarkStoreError('未找到唯一的「来自：分享」目录');
        }
        _state['entry'] = located.folders.keys.single;
        await _storeCursor();
      }
      final entry = _state['entry'] as String;
      final last = _state['last'] as int?;
      if (force || last == null || _state['cursor'] != null || _now < last || _now - last >= _interval) {
        final listing = await _listing(entry);
        if (listing == null) return;
        await _publish(entry, listing.folders, listing.start, immediate: explicit || last == null);
      }
      if (listOnly) return;
      final roots = await QuarkIndex.directories(owner, account);
      if (selected != null) {
        final target = roots.where((r) => r._entry == entry && r.key == selected.key).firstOrNull;
        if (target == null) throw const QuarkStoreError('目录已移除');
        await _import(target, manual: true, confirm: confirm);
        return;
      }
      // When a group of inaccessible packages spends this account's entire
      // slice, let the next package make progress before retrying them.
      final pivot = explicit ? -1 : roots.indexWhere((r) => r.key == _state['afterFailure']);
      String? afterFailure;
      for (var i = 0; i < roots.length; i++) {
        if (budget.full) break;
        _guard();
        final root = roots[(pivot + 1 + i) % roots.length];
        if (!root._current || root._entry != entry || root._live != null || (!explicit && root._readyAt > _now)) {
          continue;
        }
        try {
          await _import(root);
        } on QuarkFailure catch (error) {
          if (error.expired || explicit) rethrow;
          afterFailure = root.key;
        } on QuarkStoreError catch (error) {
          if (!identical(error, _bad) || explicit) rethrow;
          afterFailure = root.key;
        }
      }
      failed = afterFailure != null;
      if (!explicit && afterFailure != _state['afterFailure']) {
        if (afterFailure == null) {
          _state.remove('afterFailure');
        } else {
          _state['afterFailure'] = afterFailure;
        }
        await _storeCursor();
      }
    } on Exception catch (error) {
      if (!identical(error, _paused) && !_run.stopped && (active?.call() ?? true)) {
        failed = true;
      } else {
        cancelled = true;
      }
      rethrow;
    } finally {
      final count = budget.pages - beforePages;
      if (explicit || failed || count > 0 || imported > 0) {
        Trial.event(
          'quark',
          'scan',
          ms: started.elapsedMilliseconds,
          status:
              failed
                  ? 'error'
                  : cancelled || _run.stopped
                  ? 'cancel'
                  : count == 0
                  ? 'skip'
                  : 'ok',
          metrics: {'count': count, 'added': imported},
        );
      }
      if (identical(QuarkIndex._active[_slot], _run)) {
        QuarkIndex._active.remove(_slot);
        if (failed) {
          QuarkIndex._retrying.add(_slot);
        } else if (!_run.stopped && budget.pages > 0) {
          QuarkIndex._retrying.remove(_slot);
        }
      }
    }
  }

  Future<void> _publish(String entry, Map<String, String> folders, int start, {required bool immediate}) =>
      QuarkStore._serial(() async {
        await _current();
        final all = await QuarkIndex._all();
        final ours = all.where((r) => r._belongs(owner, account)).toList();
        final old = <String, QuarkDirectory>{};
        final legacy = <String, QuarkDirectory>{};
        final retirements = <_Journal>[];
        var changed = false;
        final observed = _now;
        for (final r in ours) {
          if (r._entry == entry) {
            old[r.folderId] = r;
          } else if (r._entry != null) {
            // A different entry after reauthorization cannot inherit old grants.
            r._entry = null;
            changed = true;
          } else if (r._version == 0) {
            legacy[r.folderId] = r;
          }
        }

        final hints = await _QuarkImport.hints(_slot);
        final created = <String, QuarkDirectory>{};
        for (final pair in folders.entries) {
          final id = pair.key;
          final current = old.remove(id);
          final name = pair.value;
          if (current == null) {
            // A legacy direct selection is reusable only after the API proves it
            // is a direct child of the authorized entry in this exact binding.
            var r = legacy[id];
            if (r == null) {
              r = QuarkDirectory._(QuarkStore._slot(), owner, _slot, id, [name]);
              all.add(r);
            } else if (r._draft != null) {
              retirements.add(r._draft!);
              r._draft = null;
            }
            r._names = [name];
            r.hintTitle = hints[id] ?? '';
            r._entry = entry;
            r._version = account._version;
            r._readyAt = immediate ? 0 : observed + 60000;
            if (r._live == null) created[id] = r;
            changed = true;
          } else if (current._missing != null ||
              current.name != name ||
              current._version != account._version ||
              hints[id] != null && current.hintTitle != hints[id]) {
            current._names = [name];
            current.hintTitle = hints[id] ?? current.hintTitle;
            current._missing = null;
            current._version = account._version;
            changed = true;
          }
        }
        final container = legacy[entry];
        if (container != null) {
          if (container._live != null) await _splitLegacy(container, created);
          all.remove(container);
          retirements.addAll([container._draft, container._live].nonNulls);
          changed = true;
        }

        final deleted = <QuarkDirectory>[];
        for (final r in old.values) {
          final first = r._missing;
          if (first == null || r._version != account._version || observed < first) {
            r._missing = observed;
            r._version = account._version;
            changed = true;
          } else if (start - first >= _interval) {
            all.remove(r);
            deleted.add(r);
            retirements.addAll([r._live, r._draft].nonNulls);
            changed = true;
          }
        }
        // Persist cleanup intent, then atomically commit the new scope. Retrying
        // after a crash only sees live IDs and cannot count a replay as a new
        // observation, even if the separate schedule write was interrupted.
        await _current();
        if (changed) {
          await retire(_slot, retirements);
          _guard();
          await QuarkIndex._save(all);
          QuarkIndex._notify();
        }
        _state['last'] = observed;
        await QuarkIndex._write(key(_slot), _state);
        if (deleted.isNotEmpty) {
          await _forgetBookmarks(deleted, all);
          await _QuarkImport.retire(_slot, deleted.map((r) => r.folderId).toSet());
        }
        if (retirements.isNotEmpty) await clean(_slot);
      });

  // Migrating a v1 selection of the complete entry is a one-time, local
  // operation. Split the old BFS journal by ancestry without reading any
  // old remote directory. Never migrate loose files or an unfinished draft.
  Future<void> _splitLegacy(QuarkDirectory container, Map<String, QuarkDirectory> created) async {
    if (created.isEmpty) return;
    final journal = container._live!;
    final walker = _Traversal(container);
    final ancestors = <String, QuarkDirectory>{};
    final files = <String, Set<String>>{};
    final newPages = <String, _Journal>{};
    for (var i = 0; i < journal.pages; i++) {
      _guard();
      final raw = await QuarkIndex._read(journal.key(i));
      if (raw == null || walker.pending.isEmpty) return;
      final page = jsonDecode(raw) as _Json;
      final dir = walker.pending.first.id;
      final target = ancestors[dir];
      for (final row in (page['items'] as List<dynamic>).cast<List<dynamic>>()) {
        final id = row.first as String;
        if (row.length == 3 && !walker.directories.contains(id)) {
          final root = dir == container.folderId ? created[id] : target;
          if (root != null) ancestors[id] = root;
        } else if (row.length == 2 && target != null) {
          (files[target.key] ??= {}).add(id);
        }
      }
      walker.append(page);
      if (target == null) continue;
      final next = newPages[target.key] ??= _Journal.fresh();
      await QuarkIndex._write(next.key(next.pages), page);
      next.pages++;
    }
    if (walker.pending.isNotEmpty) return;
    for (final r in created.values) {
      final next = newPages[r.key];
      if (next == null) continue;
      final ids = files[r.key] ?? const <String>{};
      next.videos = ids.length;
      r._live = next;
      r._last = container._last;
      r._shared.addAll(container._shared);
      for (final item in container._titles.entries) {
        if (item.key.isEmpty || ids.contains(item.key)) r._titles.putIfAbsent(item.key, () => item.value);
      }
    }
  }

  Future<void> _forgetBookmarks(List<QuarkDirectory> deleted, List<QuarkDirectory> all) async {
    final binding = await QuarkIndex._check(owner, account);
    if (binding.recent.isEmpty) return;
    final bookmarks = binding.recent.map((e) => e.id).toSet();
    final removed = <String>{};
    for (final root in deleted) {
      if (root._live == null) continue;
      await _Traversal(root).replay(
        root._live!,
        visit: (id, _, _, _) {
          if (bookmarks.contains(id)) removed.add(id);
        },
      );
    }
    if (removed.isEmpty) return;
    for (final root in all.where((r) => r._slot == _slot && r._entry != null && r._live != null)) {
      await _Traversal(root).replay(root._live!, visit: (id, _, _, _) => removed.remove(id));
      if (removed.isEmpty) return;
    }
    binding._recent = List.unmodifiable(binding.recent.where((e) => !removed.contains(e.id)));
    await QuarkStore(owner)._write(binding);
  }

  // The per-package journal is immutable once published. A suspended
  // traversal never contributes to playback, grant scopes or AI input.
  Future<void> _import(
    QuarkDirectory root, {
    bool manual = false,
    Future<bool> Function(int added, int removed)? confirm,
  }) async {
    final journal = root._draft ?? _Journal.fresh();
    final walker = _Traversal(root);
    final expected = <String, int>{};
    final seen = <String>{};
    if (journal.pages > 0) {
      for (var i = 0; i < journal.pages; i++) {
        _guard();
        final raw = await QuarkIndex._read(journal.key(i));
        if (raw == null || walker.pending.isEmpty) throw _bad;
        final page = jsonDecode(raw) as _Json;
        final task = walker.pending.first;
        expected[task.id] = page['total'] as int;
        seen.addAll((page['ids'] as List<dynamic>).cast<String>());
        walker.append(page);
      }
    }
    while (walker.pending.isNotEmpty) {
      if (budget.full) return;
      final task = walker.pending.first;
      if (task.id == '0' || task.id == root._entry) throw _bad;
      final result = await _page(task.id, task.page);
      try {
        expected[task.id] = _validate(result, task.id, task.page, expected[task.id]);
        for (final item in result.items) {
          if (!seen.add(item.id) || item.id == root._entry || item.id == root.folderId) throw _bad;
        }
      } on QuarkStoreError {
        // An offset listing moved. Keep the last published snapshot, and
        // restart this one incomplete package only on a future slice.
        await QuarkStore._serial(() async {
          await _current();
          final all = await QuarkIndex._all();
          final target = all.where((r) => r.key == root.key).firstOrNull;
          if (target != null && target._draft?.token == journal.token) {
            await retire(_slot, [journal]);
            target._draft = null;
            await QuarkIndex._save(all);
            await clean(_slot);
          }
        });
        rethrow;
      }
      final page = <String, dynamic>{
        'more': result.more,
        'total': expected[task.id],
        'ids': [for (final item in result.items) item.id],
        'items': [
          for (final item in result.items)
            if (QuarkTransfers.indexable(item)) [item.id, item.name, if (item.folder) true],
        ],
      };
      walker.append(page);
      final finished = walker.pending.isEmpty;
      if (finished && manual && root._live != null && confirm != null) {
        final before = _Traversal(root);
        await before.replay(root._live!);
        final added = walker.files.difference(before.files).length;
        final removed = before.files.difference(walker.files).length;
        if ((added != 0 || removed != 0) && !await confirm(added, removed)) throw _paused;
      }
      await QuarkStore._serial(() async {
        await _current();
        final all = await QuarkIndex._all();
        final r = all.where((e) => e.key == root.key && e._entry == root._entry && e._missing == null).firstOrNull;
        if (r == null ||
            r._hidden && !manual ||
            r._live?.token != root._live?.token ||
            (journal.pages == 0
                ? r._draft != null
                : r._draft?.token != journal.token || r._draft?.pages != journal.pages)) {
          throw _paused;
        }
        await QuarkIndex._write(journal.key(journal.pages), page);
        journal.pages++;
        journal.videos = walker.files.length;
        final previous = r._live;
        if (finished) {
          if (previous != null) await retire(_slot, [previous]);
          r._hidden = false;
          r._live = journal;
          r._draft = null;
          r._last = _now;
          r._readyAt = 0;
          r._titles.removeWhere((id, _) => id.isNotEmpty && !walker.files.contains(id));
          imported = journal.videos;
        } else {
          r._draft = journal;
        }
        _guard();
        await QuarkIndex._save(all);
        if (finished) {
          QuarkIndex._notify();
          if (previous != null) await clean(_slot);
        }
      });
    }
  }
}
