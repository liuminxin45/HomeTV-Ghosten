part of 'quark_store.dart';

/// The only private-file fields crossing into the unified catalogue.
/// [key] uses a random binding slot + provider file ID, never the display path.
@immutable
final class IndexedVideo {
  const IndexedVideo({
    required this.key,
    required this.name,
    required this.folders,
    this.overrideTitle = '',
    this.position = Duration.zero,
    this.total = Duration.zero,
    this.available = true,
    this.rank = -1,
    this.directoryKey = '',
    this.naming,
    this.hintTitle = '',
    this.bundle = false,
  });
  final String key, name, overrideTitle, directoryKey;
  final List<String> folders;
  final Duration position, total;
  final bool available;
  final int rank;
  final Map<String, dynamic>? naming;
  final String hintTitle;
  final bool bundle;
  IndexedVideo withNaming(Map<String, dynamic> data) {
    final copy = IndexedVideo(
      key: key,
      name: name,
      folders: folders,
      overrideTitle: overrideTitle,
      position: position,
      total: total,
      available: available,
      rank: rank,
      directoryKey: directoryKey,
      naming: data,
      hintTitle: hintTitle,
      bundle: bundle,
    );
    QuarkIndex._hint[copy] = QuarkIndex._hint[this];
    return copy;
  }
}

typedef QuarkIndexClient = QuarkApi Function(String session, ValueChanged<String> onSession);
typedef _Json = Map<String, dynamic>;

/// Each page journal has an unguessable prefix. A refresh writes a separate
/// journal and swaps generations in one vault write at successful completion.
final class _Journal {
  _Journal(this.token, this.pages, this.videos);
  factory _Journal.fresh() => _Journal(QuarkStore._slot(), 0, 0);
  factory _Journal.parse(_Json data) => _Journal(data['id'] as String, data['n'] as int, data['v'] as int);
  final String token;
  int pages, videos;
  String key(int i) => 'qi.page.$token.$i';
  _Json toJson() => {'id': token, 'n': pages, 'v': videos};
}

final class QuarkDirectory {
  QuarkDirectory._(this.key, this._owner, this._slot, this.folderId, this._names);

  factory QuarkDirectory._parse(_Json data) {
    final root = QuarkDirectory._(
      data['id'] as String,
      data['owner'] as String,
      data['slot'] as String,
      data['fid'] as String,
      (data['names'] as List<dynamic>).cast<String>(),
    );
    root._shared.addAll((data['grants'] as List<dynamic>).cast<String>());
    root._titles.addAll((data['titles'] as _Json).cast<String, String>());
    root._last = data['date'] as int;
    root._entry = data['entry'] as String?;
    root._hidden = data['hidden'] == true;
    root.hintTitle = data['hint'] as String? ?? '';
    root.bundle = data['bundle'] == true;
    root._missing = data['missing'] as int?;
    root._version = data['version'] as int? ?? 0;
    root._readyAt = data['ready'] as int? ?? 0;
    if (data['live'] != null) root._live = _Journal.parse(data['live'] as _Json);
    if (data['draft'] != null) root._draft = _Journal.parse(data['draft'] as _Json);
    return root;
  }

  final String key, _owner, _slot, folderId;
  List<String> _names;
  // v1 journals have no verified scope until matched by ID against a
  // complete, trusted listing of the exact per-account entry.
  String? _entry;
  String hintTitle = '';
  bool bundle = false;
  bool _hidden = false;
  int? _missing;
  int _version = 0, _readyAt = 0;
  bool get hidden => _hidden;
  bool get _current => _entry != null && _missing == null && !_hidden;
  final _shared = <String>{};
  final _titles = <String, String>{};
  _Journal? _live, _draft;
  int _last = 0;

  String get name => _names.last;
  int get count => _draft?.videos ?? _live?.videos ?? 0;
  bool get unfinished => _draft != null;
  bool sharedWith(String viewer) => _shared.contains(viewer);
  bool _visible(String viewer) => _current && viewer != '儿童' && (_owner == viewer || _shared.contains(viewer));
  String get overrideTitle => titleFor('');
  String titleFor(String id) => _titles[id] ?? '';
  bool _belongs(String member, QuarkBinding a) => member == _owner && a._slot == _slot;
  _Json _encode() => {
    'id': key,
    'owner': _owner,
    'slot': _slot,
    'fid': folderId,
    'names': _names,
    'date': _last,
    if (_entry != null) 'entry': _entry,
    if (_version != 0) 'version': _version,
    if (_missing != null) 'missing': _missing,
    if (_readyAt != 0) 'ready': _readyAt,
    if (_hidden) 'hidden': true,
    if (hintTitle.isNotEmpty) 'hint': hintTitle,
    if (bundle) 'bundle': true,
    'grants': _shared.toList(),
    'titles': _titles,
    'live': _live,
    'draft': _draft,
  };
}

typedef _Task = ({String id, List<String> names, int page});

/// The directory frontier is replayable from the pages already on disk.
/// A crash never requires persisting an unbounded queue on every page.
final class _Traversal {
  _Traversal(QuarkDirectory root) {
    pending.add((id: root.folderId, names: root._names, page: 1));
    directories.add(root.folderId);
  }
  final pending = Queue<_Task>();
  final directories = <String>{};
  final files = <String>{};

  void append(_Json page, {void Function(String id, String name, List<String> folders)? visit}) {
    final task = pending.removeFirst();
    if (page['more'] == true) pending.addFirst((id: task.id, names: task.names, page: task.page + 1));
    for (final item in (page['items'] as List<dynamic>).cast<List<dynamic>>()) {
      final id = item[0] as String, name = item[1] as String;
      if (item.length == 3) {
        if (directories.add(id)) pending.add((id: id, names: [...task.names, name], page: 1));
      } else if (files.add(id)) {
        visit?.call(id, name, task.names);
      }
    }
  }

  Future<void> replay(
    _Journal journal, {
    bool Function()? active,
    void Function(String id, String name, List<String> folders, int page)? visit,
  }) async {
    for (var i = 0; i < journal.pages; i++) {
      if (!(active?.call() ?? true)) throw const QuarkStoreError('已暂停收录');
      final value = await QuarkIndex._read(journal.key(i));
      if (value == null) throw const QuarkStoreError('目录索引不完整，请重新收录');
      append(
        jsonDecode(value) as _Json,
        visit: visit == null ? null : (id, name, folders) => visit(id, name, folders, i),
      );
    }
  }
}

final class _Run {
  bool stopped = false;
  QuarkApi? client;
  void stop() {
    stopped = true;
    client?.close();
  }
}

/// One playback attempt, with no credentials of its own. Stopping a
/// next-episode preflight must never interrupt an unrelated media lease.
final class QuarkTicket {
  QuarkTicket({this.playback = const QuarkPlayback()});
  final QuarkPlayback playback;
  final _run = _Run();
  bool get cancelled => _run.stopped;
  void cancel() => _run.stop();
}

/// Use the binding store's transaction queue only for local snapshots and
/// journal commits. Never keep a vault transaction open during an HTTP call.
abstract final class QuarkIndex {
  // An opaque local binding, invalidated on sign-out, re-link and reorder.
  static String _binding(QuarkBinding a) => tag([a._slot, a._version, a.id]);
  static Future<String?> saveDestination(String member) async {
    if (member == '儿童') return null;
    final store = QuarkStore(member);
    await store.load();
    final first = store.accounts.firstOrNull;
    return first == null || first.expired ? null : _binding(first);
  }

  static final changes = ValueNotifier<int>(0);
  // Weak hints avoid decrypting every page on each playback checkpoint.
  // Resolution still validates the current directory grant and page contents.
  static final _hint = Expando<({String token, int page})>();
  static const _key = 'qi.directories.v1';
  static final _active = <String, _Run>{};
  static final _retrying = <String>{};
  static final _requests = <String, Set<QuarkApi>>{};

  static void _notify() => changes.value++;
  static Future<String?> _read(String key) => QuarkStore._vault.invokeMethod<String>('read', key);
  static Future<void> _delete(String key) => QuarkStore._vault.invokeMethod<void>('delete', key);
  static Future<void> _write(String key, Object data) =>
      QuarkStore._vault.invokeMethod<void>('write', {'key': key, 'value': jsonEncode(data)});
  static Future<List<QuarkDirectory>> _all() async {
    final raw = await _read(_key);
    if (raw == null) return [];
    return (jsonDecode(raw) as List<dynamic>).cast<_Json>().map(QuarkDirectory._parse).toList();
  }

  static Future<void> _save(List<QuarkDirectory> list) async {
    if (list.isEmpty) {
      await _delete(_key);
    } else {
      await _write(_key, [for (final root in list) root._encode()]);
    }
  }

  static void _interrupt(String slot) {
    _active[slot]?.stop();
    for (final request in _requests[slot] ?? const <QuarkApi>{}) {
      request.close();
    }
  }

  static Future<void> _erase(_Journal? journal) async {
    if (journal == null) return;
    for (var i = 0; i < journal.pages; i++) {
      await _delete(journal.key(i));
    }
  }

  static Future<void> _drop(List<QuarkDirectory> list, List<QuarkDirectory> removed) async {
    for (final root in removed) {
      _interrupt(root._slot);
      list.remove(root);
    }
    await _save(list);
    _notify();
    for (final root in removed) {
      await _erase(root._live);
      await _erase(root._draft);
    }
  }

  static Future<void> _detach(String slot) async {
    _interrupt(slot);
    _retrying.remove(slot);
    final list = await _all();
    final removed = list.where((r) => r._slot == slot).toList();
    if (removed.isNotEmpty) await _drop(list, removed);
    await _delete(_ShareScope.key(slot));
    await _ShareScope.clean(slot);
    await _QuarkImport.forgetSlot(slot);
    await NamingIndex.forgetSlot(slot);
  }

  static Future<List<QuarkDirectory>> directories(String owner, QuarkBinding account) => QuarkStore._serial(
    () async =>
        (await _all()).where((r) => r._entry != null && r._missing == null && r._belongs(owner, account)).toList(),
  );

  /// A local, title-free snapshot. Slots are positions in this member's current
  /// binding list, not persistent identifiers. Count only published pages:
  /// no drafts, shared-in collections, removed folders or pending deletions.
  static Future<List<Map<String, dynamic>>> accountStats(String member) => QuarkStore._serial(() async {
    if (member == '儿童') return <_Json>[];
    final accounts = await QuarkStore(member)._read();
    if (accounts.isEmpty) return <_Json>[];
    final all = await _all();
    final result = <_Json>[];
    for (final (slot, account) in accounts.indexed) {
      final roots = all.where((r) => r._current && r._belongs(member, account)).toList();
      var state = 'pending';
      if (account.expired) {
        state = 'expired';
      } else {
        try {
          final raw = await _read(_ShareScope.key(account._slot));
          final info = raw == null ? <String, dynamic>{} : jsonDecode(raw) as _Json;
          final current = info['version'] == account._version;
          if (current && info['entry'] == null && info['retry'] != null && info['cursor'] == null) {
            state = 'missing';
          } else if (_retrying.contains(account._slot)) {
            state = 'retry';
          } else if (current &&
              info['last'] != null &&
              info['cursor'] == null &&
              roots.every((r) => r._live != null && !r.unfinished)) {
            state = 'ready';
          }
        } on Exception {
          state = 'retry';
        }
      }
      result.add({
        'slot': slot,
        'folders': roots.length,
        'files': roots.fold<int>(0, (n, r) => n + (r._live?.videos ?? 0)),
        'expired': account.expired,
        'state': state,
      });
    }
    return result;
  });

  static Future<QuarkBinding> _check(String owner, QuarkBinding account) async {
    final binding = (await QuarkStore(owner)._read()).where(account._matches).firstOrNull;
    if (binding == null) throw const QuarkStoreError('账号已变更，请重新打开');
    return binding;
  }

  static Future<void> _edit(String owner, QuarkBinding account, String key, void Function(QuarkDirectory)? apply) =>
      QuarkStore._serial(() async {
        await _check(owner, account);
        final list = await _all();
        final root = list.where((r) => r.key == key && r._current && r._belongs(owner, account)).firstOrNull;
        if (root == null) throw const QuarkStoreError('目录已移除');
        if (apply == null) {
          // Keep an encrypted opt-out marker. Otherwise the next refresh
          // would immediately re-import a folder explicitly removed by its owner.
          _interrupt(account._slot);
          await _ShareScope.retire(account._slot, [root._live, root._draft].nonNulls);
          root._hidden = true;
          root._shared.clear();
          root._titles.clear();
          root._draft = root._live = null;
        } else {
          apply(root);
        }
        await _save(list);
        _notify();
        if (apply == null) await _ShareScope.clean(account._slot);
      });

  static Future<void> remove(String owner, QuarkBinding account, String key) => _edit(owner, account, key, null);
  static Future<void> share(String owner, QuarkBinding account, String key, String viewer, bool enabled) =>
      _edit(owner, account, key, (root) {
        if (viewer == '儿童' || viewer == owner || viewer.trim().isEmpty) throw const QuarkStoreError('无法共享给该成员');
        if (enabled) {
          root._shared.add(viewer);
        } else {
          root._shared.remove(viewer);
          _interrupt(root._slot);
        }
      });
  static Future<void> correct(String owner, QuarkBinding account, String key, String title, {String fileId = ''}) =>
      _edit(owner, account, key, (root) {
        if (title.trim().isEmpty) {
          root._titles.remove(fileId);
        } else {
          root._titles[fileId] = title.trim();
        }
      });

  static Future<List<IndexedVideo>> read(
    String member, {
    bool ownedOnly = false,
    bool includeMissing = false,
    QuarkBinding? account,
    String? directoryKey,
    ValueChanged<NameItem?>? onOwnedName,
  }) async {
    if (member == '儿童') return [];
    final ownSlots = <String>{};
    final result = await QuarkStore._serial(() async {
      final list = await _all();
      final accounts = <String, List<QuarkBinding>>{};
      final found = <String, IndexedVideo>{};
      final priorities = <String, int>{};
      for (final r in list) {
        if (directoryKey != null && r.key != directoryKey) continue;
        if (account != null && !r._belongs(member, account)) continue;
        if (ownedOnly && r._owner != member) continue;
        if (r._owner == member) ownSlots.add(r._slot);
        if (!r._visible(member) && !(includeMissing && r._owner == member && r._entry != null && !r._hidden)) continue;
        final bindings = accounts[r._owner] ??= await QuarkStore(r._owner)._read();
        final a = bindings.where((a) => a._slot == r._slot).firstOrNull;
        if (a == null || account != null && !a._matches(account)) continue;
        final recent = member == r._owner ? a.recent : const <QuarkBookmark>[];
        final ranks = {for (final (i, entry) in recent.indexed) entry.id: i};
        final seen = <String>{};
        for (final journal in [r._live].nonNulls) {
          await _Traversal(r).replay(
            journal,
            visit: (id, name, folders, page) {
              if (!seen.add(id)) return;
              final key = 'q.${r._slot}.$id';
              final rank = ranks[id] ?? -1;
              final mark = rank < 0 ? null : recent[rank];
              final title = r._titles[id] ?? r.overrideTitle;
              final priority =
                  r._titles.containsKey(id)
                      ? 2
                      : title.isNotEmpty
                      ? 1
                      : 0;
              if ((priorities[key] ?? -1) >= priority) return;
              priorities[key] = priority;
              final video = IndexedVideo(
                key: key,
                name: name,
                folders: List.unmodifiable(member == r._owner ? folders : folders.skip(r._names.length - 1)),
                available: !a.expired && r._missing == null,
                rank: rank,
                position: mark?.position ?? Duration.zero,
                total: mark?.total ?? Duration.zero,
                directoryKey: r.key,
                overrideTitle: title,
                hintTitle: r.hintTitle,
                bundle: r.bundle,
              );
              found[key] = video;
              _hint[video] = (token: journal.token, page: page);
            },
          );
        }
      }
      return found.values.toList();
    });
    if (ownedOnly) return result;
    return NamingIndex.decorate(
      member,
      result,
      onItem:
          onOwnedName == null
              ? null
              : (file, item) {
                if (file.available && ownSlots.contains(file.key.split('.')[1])) onOwnedName(item);
              },
    );
  }

  static Future<(String, QuarkBinding, String)> _resolve(String member, IndexedVideo item) =>
      QuarkStore._serial(() async {
        const denied = QuarkStoreError('影片已移除或无权播放');
        final root = (await _all()).where((r) => r.key == item.directoryKey && r._visible(member)).firstOrNull;
        if (root == null || !item.key.startsWith('q.${root._slot}.')) throw denied;
        final fid = item.key.substring('q.${root._slot}.'.length);
        final account = (await QuarkStore(root._owner)._read()).where((a) => a._slot == root._slot).firstOrNull;
        if (account == null) throw denied;
        final hint = _hint[item];
        final journals = [root._live].nonNulls;
        final cached = journals.where((j) => j.token == hint?.token).firstOrNull;
        for (final journal in cached == null ? journals : [cached]) {
          final first = cached == null ? 0 : hint!.page;
          final end = cached == null ? journal.pages : first + 1;
          for (var i = first; i < end; i++) {
            final payload = await _read(journal.key(i));
            if (payload == null) continue;
            final page = jsonDecode(payload) as _Json;
            if ((page['items'] as List<dynamic>).cast<List<dynamic>>().any((p) => p.length == 2 && p.first == fid)) {
              _hint[item] = (token: journal.token, page: i);
              return (root._owner, account, fid);
            }
          }
        }
        throw denied;
      });

  static Future<QuarkStream> open(
    String member,
    IndexedVideo item, {
    QuarkIndexClient? createClient,
    QuarkTicket? ticket,
  }) async {
    final (owner, account, id) = await _resolve(member, item);
    if (ticket?.cancelled ?? false) throw const QuarkStoreError('已取消准备播放');
    if (account.expired) throw const QuarkFailure('账号已过期，请在“管理片库”中重新授权', expired: true);
    if (ticket?.playback.cacheOnly != true) _active[account._slot]?.stop();
    final source = await _withApi(
      owner,
      account,
      (api) => api.open(id),
      createClient: createClient,
      run: ticket?._run,
      playback: ticket?.playback,
    );
    final (_, current, _) = await _resolve(member, item);
    if ((ticket?.cancelled ?? false) || !current._matches(account) || current.expired) {
      throw const QuarkStoreError('账号授权已更改');
    }
    return source;
  }

  static Future<void> record(String member, IndexedVideo item, Duration position, Duration total) async {
    final (owner, account, id) = await _resolve(member, item);
    if (owner == member) await QuarkStore(owner).record(account, id, item.name, position, total);
  }

  static Future<T> _withApi<T>(
    String owner,
    QuarkBinding account,
    Future<T> Function(QuarkApi) call, {
    QuarkIndexClient? createClient,
    _Run? run,
    QuarkPlayback? playback,
  }) async {
    final session = account.session;
    var updated = session;
    void update(String value) => updated = value;
    final api = createClient?.call(session, update) ?? QuarkApi(session, onSession: update, playback: playback);
    (_requests[account._slot] ??= {}).add(api);
    run?.client = api;
    try {
      final result = await call(api);
      if (run?.stopped ?? false) throw const QuarkStoreError('已取消请求');
      if (updated != session && !(run?.stopped ?? false)) await QuarkStore(owner).refreshSession(account, updated);
      return result;
    } on QuarkFailure catch (error) {
      if (run?.stopped ?? false) throw const QuarkStoreError('已暂停收录');
      if (error.expired) await QuarkStore(owner).expire(account);
      rethrow;
    } finally {
      api.close();
      run?.client = null;
      if (_requests[account._slot]!.remove(api) && _requests[account._slot]!.isEmpty) _requests.remove(account._slot);
    }
  }

  static Future<Map<String, dynamic>> importFollow(
    String member,
    Map<String, dynamic> args, {
    required bool Function() active,
    String? trace,
    String? destination,
  }) async {
    if (args['save'] is! bool ||
        args['ref'] is! String ||
        !RegExp(r'^w_[a-f0-9]{32}$').hasMatch(args['ref'] as String) ||
        args['season'] is! int ||
        args['episode'] is! int ||
        args['title'] is! String ||
        args['year'] is! int) {
      throw const FormatException();
    }
    final follow = FollowEpisode(
      args['title'] as String,
      args['year'] as int,
      args['season'] as int,
      args['episode'] as int,
      save: args['save'] as bool,
      work: args['ref'] as String,
    );
    return _QuarkImport.submit(
      member,
      {'code': args['code'], 'title': args['title'], 'passcode': args['passcode'], 'account': 0, 'bundle': false},
      active,
      follow: follow,
      destination: destination,
      trace: trace,
    );
  }

  static Future<Map<String, dynamic>> importShare(
    String member,
    Map<String, dynamic> args, {
    required bool Function() active,
  }) => _QuarkImport.submit(member, args, active);

  /// Called in short foreground idle slices. Only the bound share's direct
  /// child IDs and names participate in automatic change detection.
  static Future<void> refresh(
    String member, {
    bool Function()? active,
    QuarkIndexClient? createClient,
    bool force = false,
    DateTime Function()? now,
  }) async {
    if (member == '儿童' || !(active?.call() ?? true)) return;
    final store = QuarkStore(member);
    try {
      await store.load();
    } on QuarkStoreError {
      return;
    }
    final eligible =
        store.accounts
            .where((a) => !a.expired && !_active.containsKey(a._slot) && !_QuarkImport._busy.contains(a._slot))
            .toList();
    final count = eligible.length;
    if (count == 0) return;
    var first = 0;
    if (count > 1) {
      try {
        final next = await QuarkStore._serial(() async => jsonDecode(await _read(store._turnKey) ?? 'null'));
        first = max(0, eligible.indexWhere((a) => a._slot == next));
      } on QuarkStoreError {
        // A missing or unreadable scheduling hint must not invalidate a binding.
      }
    }
    final elapsed = Stopwatch()..start();
    var left = _PageBudget.maxPages;
    try {
      for (var i = 0; i < count; i++) {
        if (!(active?.call() ?? true) || left == 0 || elapsed.elapsed >= _PageBudget.duration) break;
        final a = eligible[(first + i) % count];
        // A resumed multipage listing needs a boundary check AND a new page.
        // Reuse leftover pages, but keep the total per idle slice bounded.
        final limit = min(left, max(2, left ~/ (count - i)));
        final budget = _PageBudget(limit: limit, elapsed: elapsed);
        try {
          await _ShareScope(member, a, createClient, active, budget, now ?? DateTime.now).run(force: force);
        } on Exception {
          // A failed source, cancelled visit or paused vault cannot invalidate
          // another account's index. Each scope keeps its own verified cursor.
        } finally {
          left -= budget.pages;
        }
      }
    } finally {
      if (count > 1 && left < _PageBudget.maxPages) {
        try {
          await QuarkStore._serial(() async {
            // Persist only when work occurred. Rotation survives app restarts,
            // and a slow first binding cannot consume every 15-second window.
            final next = eligible[(first + 1) % count];
            final slots = await store._slots();
            if (slots.length > 1 && slots.contains(next._slot)) {
              await _write(store._turnKey, next._slot);
            }
          });
        } on QuarkStoreError {
          // Per-account cursors remain authoritative.
        }
      }
    }
  }

  static void stop(QuarkBinding account) => _active[account._slot]?.stop();

  /// A visit to the existing account manager can check the same top level.
  /// Never accept a path or a folder ID supplied by a client as a scope.
  static Future<void> check(
    String owner,
    QuarkBinding account, {
    QuarkIndexClient? createClient,
    bool Function()? active,
  }) => _ShareScope(owner, account, createClient, active, _PageBudget(), DateTime.now).run(force: true, explicit: true);

  static Future<int> update(
    String owner,
    QuarkBinding account,
    QuarkDirectory root, {
    QuarkIndexClient? createClient,
    bool Function()? active,
    Future<bool> Function(int added, int removed)? confirm,
  }) async {
    final scope = _ShareScope(owner, account, createClient, active, _PageBudget(manual: true), DateTime.now);
    await scope.run(force: true, explicit: true, selected: root, confirm: confirm);
    return scope.imported;
  }
}
