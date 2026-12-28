part of 'watch_hub.dart';

int? _index(Work w, Data row) {
  final title = w.online;
  if (title == null || viewingKey(w) != row['work']) return null;
  if (!title.series) return row['season'] == 0 && row['episode'] == 0 ? 0 : null;
  return voiceEpisode(w, row['season'] as int, row['episode'] as int);
}

int? _proofRoute(VodTitle title, int i, Data row) {
  if (row['proof'] == null || row['state'] != 'indexed') return null;
  final item = title.episodes[i];
  for (final (r, route) in item.routes.indexed) {
    if (route.url.startsWith('private:q.') &&
        episodeEdition(item, r) == row['edition'] &&
        sha256.convert(utf8.encode(route.url)).toString() == row['proof']) {
      return r;
    }
  }
  return null;
}

bool sameRescue(Data row, Data task) =>
    task['kind'] == 'rescue' &&
    task['id'] is String &&
    LanCache.validId(task['id'] as String) &&
    const ['ref', 'season', 'episode', 'title', 'year', 'save'].every((k) => row.containsKey(k) && row[k] == task[k]);

String _message(dynamic status) => switch (status) {
  'indexed' => '新版本已准备好，可从上次的位置继续',
  'pending' => '正在寻找更好的片源，你可以继续观看',
  'verified' => '已核验片源，尚未保存',
  'saved' || 'saved_unverified' => '已保存，等待确认能否播放',
  'no_space' => '云端空间不足，未能保存',
  'duplicate' => '这部影片已保存过了',
  'cancelled' || 'cancel' => '已停止寻找新片源',
  'account_unavailable' => '请先检查网盘登录状态',
  'ambiguous' => '无法确认版本，未自动保存',
  'not_aired' => '这一集还未播出',
  'stale' => '任务已过期，请重新发起',
  _ => '暂时没有找到可确认的片源',
};

extension _Rescue on WatchHub {
  bool _confirmed(Data job) {
    if (job['state'] != 'indexed' || job['proof'] == null) return false;
    return lib.agentWorks.any((w) {
      final i = _index(w, job);
      return i != null && _proofRoute(w.online!, i, job) != null;
    });
  }

  String _taskLabel(Data job) =>
      job['voice'] == true
          ? voiceSaves.label(job)
          : job['state'] == 'indexed' && !_confirmed(job)
          ? '已保存，正在核对可播放版本'
          : _message(job['state']);

  // Backfill only a followed title explicitly opted into saving. Process
  // one slot per turn, no writes on speculation during ordinary search.
  Future<void> _prepareNext(int e) async {
    if (_now - _lastUpgrade < 300 ||
        !_auto.keys.any((k) => k.startsWith('pan:') || k.startsWith('better:')) ||
        _tasks.values.any((v) => v['upgrade'] == true && v['state'] == 'pending')) {
      return;
    }
    final works = lib.agentWorks.where((w) => cloudEnabled(w) || _optimize(w)).toList();
    if (_session != null) {
      works.sort((a, b) => (viewingKey(a) == _session!.key ? 0 : 1).compareTo(viewingKey(b) == _session!.key ? 0 : 1));
    }
    for (final w in works) {
      final title = w.online!;
      final playing = _session;
      final target =
          playing != null && playing.key == viewingKey(w) && playing._episode >= 0
              ? mediaSlot(playing.work, playing._episode)
              : null;
      final first =
          target == null ? title.resumeIndex : voiceEpisode(w, target.season, target.episode) ?? title.resumeIndex;
      final history = _tasks.values.where((j) => j['work'] == viewingKey(w) && j['save'] == true);
      if (history.any(
        (j) => const {'ambiguous', 'no_space', 'account_unavailable', 'saved', 'saved_unverified'}.contains(j['state']),
      )) {
        continue;
      }
      for (final i in upcoming(w, first, 3)) {
        final ep = title.episodes[i];
        if (_optimize(w) &&
            !ep.pinned &&
            !ep.watched &&
            !ep.routes.any((r) => RegExp(r'1080[pP]|2160[pP]|4[Kk]').hasMatch(r.name)) &&
            !_tasks.values.any(
              (j) => _index(w, j) == i && (_now - (j['since'] as int) < 86400 || j['state'] == 'pending'),
            ) &&
            (!cloudEnabled(w) || ep.routes.any((r) => r.url.startsWith('private:q.')))) {
          _lastUpgrade = _now;
          // Discover only. An upgrade permission cannot save a duplicate.
          await _start(w, i, e, false, better: true);
          return;
        }
        if (!cloudEnabled(w) ||
            ep.watched ||
            ep.pinned ||
            ep.routes.any((r) => r.url.startsWith('private:q.')) ||
            history.any((j) => _index(w, j) == i)) {
          continue;
        }
        _lastUpgrade = _now;
        await _start(w, i, e, true, upgrade: true);
        return;
      }
    }
  }

  Future<String> _start(Work w, int i, int e, bool save, {bool upgrade = false, bool better = false}) async {
    if (!lib.networkSearch) return '请先开启联网搜索';
    final slot = mediaSlot(w, i)!;
    final key = viewingKey(w);
    final name = w.displayTitle.trim();
    if (!safeFragment(name, 90) ||
        RegExp(
          r'\.(?:mp4|mkv|avi|m4v|mov|ts|webm)|\d{7,}|[a-zA-Z0-9_-]{26,}|https?:|[\\/]|cookie|token|账号|验证码',
          caseSensitive: false,
        ).hasMatch(name)) {
      return '请先确认影片名称';
    }
    final lock = tag([key, slot.season, slot.episode, save]);
    if (!_pending.add(lock)) return '正在提交，请稍候';
    final span = Trial.start('rescue', 'request');
    var status = 'skip';
    try {
      if (_tasks.values.any((v) => v['state'] == 'pending' && _index(w, v) == i && (v['save'] == true || !save))) {
        return _message('pending');
      }
      return await _pc(e, (api, caps) async {
        if (!lib.networkSearch) return '联网搜索已关闭';
        if (caps['rescue29'] != true || save && caps['importShares'] != true) return '请先在家庭助手中开启找源与保存权限';
        final body = <String, dynamic>{
          'ref': 'w_${tag([api.grant, _owner, w.id]).substring(0, 32)}',
          'title': name,
          'year': w.year,
          'season': slot.season,
          'episode': slot.episode,
          'save': save,
        };
        if (better && !_optimize(w)) return '已停止自动优选';
        if (upgrade && !cloudEnabled(w)) return '已停止自动转存';
        final result = await api.call('POST', 'rescue/start', body, null, span.trace);
        final id = result['id'];
        if (!_active(e) || id is! String || !RegExp(r'^[0-9a-f]{32}$').hasMatch(id)) throw const FormatException();
        final ep = w.online!.episodes[i];
        _tasks[id] ??= {
          ...body,
          if (upgrade) 'upgrade': true,
          if (better) 'better': true,
          'work': key,
          'source': w.id,
          'id': id,
          'state': 'pending',
          'since': _now,
          'edition': episodeEdition(ep, ep.route),
        };
        status = 'ok';
        final row = _tasks[id]!;
        if (row['state'] == 'pending') {
          _trialJobs[row] ??= Trial.start('rescue', 'complete', trace: span.trace);
        }
        await _save();
        return _taskLabel(_tasks[id]!);
      });
    } on Object catch (error) {
      status = Trial.failure(error);
      rethrow;
    } finally {
      span.end(status: status);
      _pending.remove(lock);
    }
  }

  Future<String> _cancel(Work w, int i, int e) async {
    final matches = _tasks.values.where((v) => _index(w, v) == i && v['state'] == 'pending').toList();
    if (matches.isEmpty) return '没有正在寻找的片源';
    for (final job in matches) {
      job['state'] = 'cancel';
    }
    await _save();
    return '已停止查找，已提交的保存会保留';
  }

  Future<void> _poll(int e) async {
    final n = _tasks.length;
    _tasks.removeWhere((_, j) => _now - (j['since'] as int) > 86400 * (j['state'] == 'indexed' ? 7 : 1));
    if (n != _tasks.length) await _save();
    if (!lib.networkSearch) {
      for (final job in _tasks.values) {
        if (job['state'] == 'pending') job['state'] = 'cancel';
      }
      if (_tasks.values.any((job) => job['state'] == 'cancel')) await _save();
    }
    var changed = false;
    for (final job in _tasks.values) {
      if (job['state'] == 'pending' && !_allowedJob(job)) {
        job['state'] = 'cancel';
        changed = true;
      }
    }
    if (changed) await _save();
    final targets = _tasks.values.where((v) => v['state'] == 'pending' || v['state'] == 'cancel').toList();
    if (targets.isEmpty || !_active(e)) return;
    try {
      await _pc(e, (api, caps) async {
        if (caps['rescue29'] != true) return;
        for (final job in targets) {
          if (!_active(e)) return;
          final id = job['id'] as String;
          final cancel = job['state'] == 'cancel';
          final trace = _trialJobs[job]?.trace;
          bool valid() =>
              _active(e) &&
              lib.networkSearch &&
              identical(_tasks[id], job) &&
              job['state'] == 'pending' &&
              _allowedJob(job);
          try {
            Data result = await api.call('POST', cancel ? 'rescue/cancel' : 'rescue/poll', {'id': id}, null, trace);
            if (result['id'] != id || !_active(e) || !cancel && !valid()) continue;
            if (!cancel && result['status'] == 'candidate') {
              final task = result['task'] as Data;
              if (!sameRescue(job, task) || !await _paired(e) || !valid()) continue;
              if (task['save'] == true && caps['importShares'] != true) continue;
              if (job['voice'] == true && caps['movies35'] != true) {
                job['state'] = 'cancel';
                await _save();
                continue;
              }
              // A journaled receipt must be retried before a transfer. An ACK
              // can be lost when the TV sleeps just after the server commits.
              if (job['issued'] != task['id'] || job['receipt'] == null || job['receipt'] == 'pending') {
                final receipt = await QuarkIndex.importFollow(
                  _owner,
                  task,
                  active: valid,
                  trace: trace,
                  destination: job['destination'] as String?,
                );
                if (!valid()) continue;
                job['issued'] = task['id'];
                job['receipt'] = receipt['status'];
                if (job['better'] == true && receipt['status'] == 'verified') {
                  job['qualityTier'] = receipt['qualityTier'] ?? 0;
                }
                if (receipt['localProof'] is String) job['proof'] = receipt['localProof'];
                await _save();
              }
              if (!valid()) continue;
              result = await api.call(
                'POST',
                'rescue/ack',
                {'id': id, 'task': task['id'], 'status': job['receipt']},
                null,
                trace,
              );
            }
            if (!_active(e) || result['id'] != id || result['status'] == 'pending' || !cancel && !valid()) continue;
            job['state'] = result['status'];
            final reason = switch (result['status']) {
              'indexed' => 1,
              'verified' => 2,
              'empty' => 3,
              'not_aired' => 4,
              'duplicate' => 5,
              'no_space' => 6,
              'ambiguous' => 7,
              'saved' || 'saved_unverified' => 8,
              'cancelled' => 9,
              'account_unavailable' => 10,
              'stale' => 11,
              _ => 0,
            };
            final status = switch (reason) {
              1 || 2 => 'ok',
              3 || 4 || 5 => 'skip',
              8 => 'warn',
              9 => 'cancel',
              _ => 'error',
            };
            final span = _trialJobs[job];
            if (span != null) {
              span.end(status: status, metrics: {'reason': reason});
              _trialJobs[job] = null;
            } else {
              Trial.event('rescue', 'complete', status: status, metrics: {'reason': reason});
            }
            await _save();
            if (!cancel && _active(e)) {
              if (job['state'] == 'indexed') {
                try {
                  await lib.refreshPublic(active: () => _active(e));
                } on Object {
                  /* Home will retry. */
                }
              }
              if (_active(e) &&
                  (job['upgrade'] != true && job['better'] != true ||
                      const {'no_space', 'account_unavailable', 'ambiguous'}.contains(job['state']))) {
                _say(_taskLabel(job), key: job['voice'] == true ? null : job['work'] as String);
              }
            }
          } on Object {
            /* Unacknowledged tasks are retried with the same ID. */
          }
        }
      });
    } on Object {
      /* The Agent can finish discovery while this TV is offline. */
    }
  }
}
