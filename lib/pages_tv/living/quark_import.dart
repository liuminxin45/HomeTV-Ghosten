part of 'quark_store.dart';

/// One-shot share imports are separate from ordinary read-only indexing.
/// Never retain the source URL, link ID, passcode, response body or stoken.
final class _QuarkImport {
  _QuarkImport(this.scope, this.digest);
  final _ShareScope scope;
  final String digest;
  final _record = <String, dynamic>{};
  static final _busy = <String>{};
  static String _key(String slot) => 'qi.import.$slot';
  static Future<void> forgetSlot(String slot) => QuarkIndex._delete(_key(slot));

  static Future<_Json> _records(String slot) async {
    final raw = await QuarkIndex._read(_key(slot));
    return raw == null ? <String, dynamic>{} : jsonDecode(raw) as _Json;
  }

  static Future<Map<String, String>> hints(String slot) async {
    final records = await _records(slot);
    return {
      for (final row in records.values.whereType<_Json>())
        if (row['folder'] is String && row['title'] is String) row['folder'] as String: row['title'] as String,
    };
  }

  // Leave a non-identifying replay tombstone after a confirmed removal.
  static Future<void> retire(String slot, Set<String> folders) async {
    if (folders.isEmpty) return;
    final records = await _records(slot);
    var changed = false;
    for (final k in records.keys) {
      final row = records[k] as _Json;
      if (folders.contains(row['folder'])) {
        records[k] = <String, dynamic>{'status': 'retired'};
        changed = true;
      }
    }
    if (changed) await QuarkIndex._write(_key(slot), records);
  }

  static _Json _result(String status, [int count = 0]) => {'status': status, 'count': count};

  Future<void> _mark(String status) => QuarkStore._serial(() async {
    await scope._current();
    final records = await _records(scope._slot);
    _record['status'] = status;
    records[digest] = _record;
    await QuarkIndex._write(_key(scope._slot), records);
  });

  static String _issue(QuarkFailure e) {
    if (e.noSpace) return 'no_space';
    if (e.expired) return 'account_unavailable';
    return e.followIssue ?? (e.unavailable ? 'share_denied' : 'unavailable');
  }

  static Future<_Json> submit(
    String member,
    _Json args,
    bool Function() active, {
    FollowEpisode? follow,
    String? destination,
    String? trace,
  }) async {
    final span = Trial.start('quark', 'import', trace: trace);
    try {
      final result = await _requestImport(member, args, active, follow: follow, destination: destination);
      final outcome = result['status'];
      final status = switch (outcome) {
        'indexed' || 'verified' => 'ok',
        'duplicate' || 'pending' => 'skip',
        'saved' || 'saved_unverified' => 'warn',
        _ => 'error',
      };
      final reason = switch (outcome) {
        'indexed' => 1,
        'verified' => 2,
        'pending' => 3,
        'duplicate' => 4,
        'saved' || 'saved_unverified' => 5,
        'no_space' => 6,
        'account_unavailable' => 7,
        'ambiguous' => 8,
        'network_error' => 9,
        'share_expired' || 'share_denied' => 10,
        'no_episode' => 11,
        'incomplete_listing' => 12,
        _ => 0,
      };
      span.end(status: status, metrics: {'count': result['count'] as int? ?? 0, 'reason': reason});
      return result;
    } on Object catch (e) {
      span.end(status: Trial.failure(e));
      rethrow;
    }
  }

  static Future<_Json> _requestImport(
    String member,
    _Json args,
    bool Function() active, {
    FollowEpisode? follow,
    String? destination,
  }) async {
    if (member == '儿童' || !active()) return _result('unavailable');
    final code = args['code'], title = args['title'] ?? '', pass = args['passcode'] ?? '', index = args['account'] ?? 0;
    if (args.keys.any((s) => !const {'code', 'title', 'passcode', 'bundle', 'account'}.contains(s)) ||
        code is! String ||
        !RegExp(r'^[A-Za-z0-9]{12}$').hasMatch(code) ||
        pass is! String ||
        pass.isNotEmpty && !RegExp(r'^[A-Za-z0-9]{4,8}$').hasMatch(pass) ||
        index is! int ||
        index < 0 ||
        args['bundle'] != false ||
        title is! String ||
        !(follow?.valid ?? true) ||
        !QuarkTransfers.validTitle(title)) {
      return _result('ambiguous');
    }
    final store = QuarkStore(member);
    try {
      await store.load();
      if (index >= store.accounts.length || !active()) return _result('account_unavailable');
      final a = store.accounts[index];
      if (a.expired || destination != null && QuarkIndex._binding(a) != destination) {
        return _result('account_unavailable');
      }
      // Daily retrieval is keyed by the work and episode, including across
      // new links. The owner's whole-share import stays keyed by share.
      final identity = follow == null ? code : 'follow-${follow.work}-${follow.season}-${follow.episode}';
      final digest = sha256.convert(utf8.encode('${a._slot}:$identity')).toString();
      if (!_busy.add(a._slot)) return _result('pending');
      try {
        final scope = _ShareScope(member, a, null, active, _PageBudget(manual: true), DateTime.now);
        return await _QuarkImport(scope, digest)._submit(code, title, pass, follow);
      } finally {
        _busy.remove(a._slot);
      }
    } on QuarkFailure catch (e) {
      return _result(follow == null ? 'unavailable' : _issue(e));
    } on Object {
      return _result('unavailable');
    }
  }

  Future<T> _call<T>(Future<T> Function(QuarkApi api) fn) async {
    final binding = await QuarkStore._serial(scope._current);
    return QuarkIndex._withApi(scope.owner, binding, fn, run: scope._run);
  }

  Future<_Json> _proof(String folder, List<String> ids, int count) async {
    final roots = await QuarkIndex.directories(scope.owner, scope.account);
    final root = roots.where((r) => r.folderId == folder && r._current && r._entry == _record['entry']).firstOrNull;
    final live = root?._live;
    if (root == null || live == null || live.videos == 0) return _result('saved', count);
    final missing = _result('saved_unverified', count);
    if (ids.isEmpty && live.videos != 1) return missing;
    String? file;
    await _Traversal(root).replay(
      live,
      active: scope.active,
      visit: (id, name, _, _) {
        if (ids.isNotEmpty && ids.single != id) return;
        final selected = _record['selected'];
        // Older in-flight jobs predate the name hash and need the original
        // transfer ID. New saves must also match the reviewed filename.
        if (selected == null ? ids.isNotEmpty : sha256.convert(utf8.encode(name)).toString() == selected) {
          file = id;
        }
      },
    );
    final fid = file;
    if (fid == null) return missing;
    try {
      await _call((api) => api.open(fid));
      await QuarkStore._serial(scope._current);
      final latest = await QuarkIndex.directories(scope.owner, scope.account);
      scope._guard();
      if (!latest.any((r) => r.key == root.key && r._current && r._live?.token == live.token)) return missing;
    } on QuarkFailure {
      return missing;
    }
    return {
      ..._result('indexed', live.videos),
      'localProof': sha256.convert(utf8.encode('private:q.${scope._slot}.$fid')).toString(),
    };
  }

  Future<_Json> _submit(String code, String title, String pass, FollowEpisode? follow) async {
    final slot = scope._slot;
    // Read-only requests verify this exact candidate. They never consume or
    // resume another transfer, regardless of the history for this episode.
    if (follow != null && !follow.save) {
      final candidate = await _call((api) => api.reviewShare(code, pass, active: scope.active!, follow: follow));
      await QuarkStore._serial(scope._current);
      final tier = FollowEpisode.preference(candidate.singleName);
      return {..._result('verified'), if (tier > 0) 'qualityTier': tier};
    }
    // Suppress a second active writer before sending any requests.
    final old = await QuarkStore._serial(() async => (await _records(slot))[digest] as _Json?);
    if (old != null) {
      if (old['status'] == 'retired' || old['status'] == 'saved') return _result('duplicate');
      if (old['status'] != 'no_space' && (old['status'] != 'pending' || old['task'] == null)) {
        return _result(old['status'] as String);
      }
      _record.addAll(old);
    }
    Object? finalStatus;
    try {
      await scope.run(force: true, explicit: true, listOnly: true);
      scope._guard();
      if (QuarkIndex._active[slot] != null) return _result('pending');
      QuarkIndex._active[slot] = scope._run;
      final entry = scope._state['entry'] as String;
      if (old == null || old['status'] == 'no_space') {
        final selection = await _call(
          (api) => api.reviewShare(code, pass, follow: follow, active: () => !scope._run.stopped && scope.active!()),
        );
        scope._guard();
        final dirs = await QuarkIndex.directories(scope.owner, scope.account);
        final retryFolder = old?['folder'] as String?;
        final direct = selection.singleFolder && retryFolder == null;
        final name = selection.singleName;
        final prior = dirs.where((r) => r.name == name).map((r) => r.folderId).toList();
        if (old != null &&
            old['direct'] == true &&
            (old['entry'] != entry ||
                !direct ||
                name != old['name'] ||
                prior.any((id) => !(old['prior'] as List<dynamic>).contains(id)))) {
          return _result('ambiguous');
        }
        _record.addAll({
          'count': selection.count,
          'title': title,
          'direct': direct,
          'entry': entry,
          if (direct) 'name': name,
          if (direct) 'prior': prior,
          // Some successful saves omit file IDs. Only accept a unique exact
          // filename in our own new folder in that case, never the first video.
          if (follow != null) 'selected': sha256.convert(utf8.encode(name)).toString(),
        });
        String destination = entry;
        if (!direct) {
          final base =
              follow != null && !follow.movie
                  ? '${String.fromCharCodes(title.runes.take(45))} S${follow.season.toString().padLeft(2, '0')}E${follow.episode.toString().padLeft(2, '0')}'
                  : title.isEmpty
                  ? '转存 ${DateTime.now().toIso8601String().substring(0, 19).replaceAll(':', '-')}'
                  : String.fromCharCodes(title.runes.take(60));
          var label = base;
          if (retryFolder != null) {
            // An explicitly retried no_space result can reuse its own empty
            // container. Never add a second copy over a partial transfer.
            final retry = dirs.where((r) => r.folderId == retryFolder && r._current).firstOrNull;
            if (retry == null || old?['label'] != null && retry.name != old!['label']) return _result('ambiguous');
            final probe = await scope._page(retryFolder, 1);
            if (!probe.verifiedEmpty || probe.total != 0 || probe.items.isNotEmpty || probe.more) {
              return _result('ambiguous');
            }
            destination = retryFolder;
          } else {
            final used = dirs.map((e) => e.name).toSet();
            for (var i = 2; used.contains(label); i++) {
              label = '$base ($i)';
            }
            _record['label'] = label;
            await _mark('ambiguous');
            destination = await _call((api) => api.createTransferFolder(entry, label));
            _record['folder'] = destination;
            await _mark('ambiguous');
            final verified = await scope._listing(entry);
            if (verified == null ||
                verified.folders[destination] != label ||
                dirs.any((d) => d.folderId == destination)) {
              return _result('ambiguous');
            }
          }
        }
        // After this durable marker, retries only query an existing task.
        await _mark('ambiguous');
        scope._guard();
        _record['task'] = await _call((api) => api.saveShare(destination, selection));
        await _mark('pending');
      }
      final count = _record['count'] as int;
      // Some large shares finish well after the first few seconds. Only poll
      // the existing task, never issue a second save while it is pending.
      for (var attempt = 0; attempt < 12; attempt++) {
        if (attempt > 0) await Future<void>.delayed(Duration(milliseconds: attempt < 5 ? 500 : 1500));
        scope._guard();
        final task = await _call((api) => api.transferResult(_record['task'] as String, attempt, count));
        if (task.status == 'pending') continue;
        _record.remove('task');
        if (task.status != 'saved') {
          await _mark(task.status);
          return _result(task.status);
        }
        final direct = _record['direct'] == true;
        if (direct && task.ids.isNotEmpty) _record['folder'] = task.ids.single;
        finalStatus = 'saved';
        await _mark('saved');
        final listing = await scope._listing(entry);
        if (listing == null) return _result('saved');
        if (direct && task.ids.isEmpty) {
          final prior = (_record['prior'] as List<dynamic>).cast<String>().toSet();
          final exact = listing.folders.entries.where((e) => e.value == _record['name'] && !prior.contains(e.key));
          if (exact.length != 1) return _result('saved');
          _record['folder'] = exact.single.key;
        }
        final folder = _record['folder'] as String;
        _record.remove('name');
        _record.remove('prior');
        _record.remove('label');
        await _mark('saved');
        if (!listing.folders.containsKey(folder)) return _result('saved');
        await scope._publish(entry, listing.folders, listing.start, immediate: false);
        final roots = await QuarkIndex.directories(scope.owner, scope.account);
        final r = roots.where((e) => e.folderId == folder && e._current).firstOrNull;
        if (r == null) return _result('saved');
        if (r._live == null || r.count == 0) await scope._import(r);
        final videos = scope.imported > 0 ? scope.imported : r._live?.videos ?? 0;
        if (follow != null) return await _proof(folder, task.ids, videos);
        return _result(videos > 0 ? 'indexed' : 'saved', videos);
      }
      return _result('pending');
    } on QuarkAmbiguous {
      return _result('ambiguous');
    } on QuarkFailure catch (error) {
      if (finalStatus == 'saved') return _result('saved');
      if (error.noSpace) {
        if (_record.isNotEmpty) {
          _record.remove('task');
          try {
            await _mark('no_space');
          } on QuarkStoreError {
            return _result('no_space');
          }
        }
        return _result('no_space');
      }
      if (follow != null) {
        // A network problem after a possible write must never dispatch a sibling link.
        if (_record['status'] == 'ambiguous') return _result('ambiguous');
        if (_record['status'] == 'pending') return _result('pending');
        return _result(_issue(error));
      }
      if (error.expired) return _result('account_unavailable');
      if (error.unavailable) return _result('unavailable');
    } on Object {
      // No raw service errors, share tokens, paths or account information
      // escape into a remote command receipt.
    } finally {
      if (identical(QuarkIndex._active[slot], scope._run)) QuarkIndex._active.remove(slot);
    }
    if (finalStatus == 'saved') return _result('saved');
    return _result(_record['status'] as String? ?? 'failed');
  }
}
