part of 'watch_hub.dart';

bool _running(dynamic state) => const {'queued', 'downloading', 'retry', 'waiting_space'}.contains(state);
String _cacheStatus(Data row) => switch (row['state']) {
  'ready' => '已准备好，可以播放',
  'downloading' => '正在提前准备',
  'queued' => row['night'] == true ? '已安排今晚准备' : '已加入准备队列',
  'waiting_space' => '正在等待缓存空间，可先在线播放',
  'retry' => '网络不稳定，将自动重试',
  _ => switch (row['error']) {
    'storage' => '缓存空间不足，可继续在线播放',
    'expired' || 'refresh' => '当前地址已过期，请更新片源',
    'integrity' => '文件不完整，仍使用在线播放',
    _ => '这个版本暂时只能在线播放',
  },
};

extension _Cache on WatchHub {
  String _status(Work w, int i) {
    final task = _tasks.values.where((v) => _index(w, v) == i).lastOrNull;
    if (task != null && task['state'] == 'pending') return _message('pending');
    final job = _media.values.where((v) => _index(w, v) == i).lastOrNull;
    if (job != null) {
      if (job['state'] == 'ready' && !_ready.containsKey(job['id'])) return '暂时连不上家庭缓存，可继续在线播放';
      return _cacheStatus(job);
    }
    if (task != null) return _taskLabel(task);
    final later = _media.values.where((v) => v['work'] == viewingKey(w) && _running(v['state'])).length;
    return later > 0 ? '还有 $later 集正在准备' : '当前没有准备任务';
  }

  Future<void> _drop(Data job, int e) async {
    if (!_active(e) || job['state'] == 'ready') return;
    final id = job['id'] as String;
    job['drop'] = true;
    if (_nas == null) return;
    try {
      await _nas!.remove(id);
      if (_active(e)) {
        _trialJobs[job]?.end(status: 'cancel');
        _trialJobs[job] = null;
        _media.remove(id);
      }
    } on Object {
      /* Retry when the NAS is available. */
    }
  }

  Future<String> _cache(Work w, int i, int e, WatchRequest command) async {
    final key = viewingKey(w);
    if (command.action == WatchAction.stop) {
      _auto[key] = false;
      _queueRevision[key] = (_queueRevision[key] ?? 0) + 1;
      await _save();
      final jobs = _media.values.where((j) => j['work'] == key && _running(j['state'])).toList();
      for (final j in jobs) {
        await _drop(j, e);
      }
      if (_active(e)) await _save();
      return jobs.any((v) => _media.containsKey(v['id'])) ? '已关闭智能缓存，恢复连接后停止未完成任务' : '已停止准备，已缓存内容会保留';
    }
    if (command.action == WatchAction.automatic && w.online!.series) {
      _auto[key] = true;
      await _save();
    }
    if (_nas == null) await _profile(e);
    if (!_active(e) || _nas == null) return '暂时连不上家庭缓存';
    final auto = command.action == WatchAction.automatic && w.online!.series;
    final next = command.action == WatchAction.next;
    final list = upcoming(w, i, auto ? 3 : command.count, next: next);
    if (list.isEmpty) return '暂时没有可连续准备的下一集';
    final rows = <Data>[];
    for (final j in list) {
      final row = await _queue(w, j, e, night: command.night, manual: true);
      if (row != null) rows.add(row);
    }
    if (!_active(e)) return '已切换用户';
    if (rows.isEmpty) return auto ? '已开启智能缓存，目前只有在线版本' : '当前版本暂时无法提前缓存，可以继续在线播放';
    if (rows.length == 1) return _cacheStatus(rows.first);
    final ready = rows.where((v) => v['state'] == 'ready').length;
    return ready == rows.length
        ? '已有 $ready 集准备好'
        : '${command.night ? "今晚" : "正在"}准备 ${rows.length - ready} 集${ready > 0 ? "，另有 $ready 集已就绪" : ""}';
  }

  Future<Data?> _queue(Work w, int i, int e, {required bool night, required bool manual}) async {
    final nas = _nas;
    final slot = mediaSlot(w, i);
    if (nas == null || !_active(e) || !lib.networkSearch || slot == null || !manual && !automatic(w)) return null;
    final ep = w.online!.episodes[i];
    if (!manual && ep.routes.any((r) => r.url.startsWith('private:q.')) && !fragile(w)) return null;
    final choices = preparationRoutes(ep);
    final key = viewingKey(w);
    final revision = _queueRevision[key];
    bool current() =>
        _active(e) && _nas == nas && lib.networkSearch && revision == _queueRevision[key] && (manual || automatic(w));
    final ids = {for (final r in choices) cacheKey(_scope, w, i, r): r};
    for (final id in ids.keys) {
      final known = _media[id];
      if (known != null &&
          known['drop'] != true &&
          (known['state'] == 'ready' || _running(known['state']) && (known['night'] == false || night))) {
        if (manual && known['manual'] != true) {
          known['manual'] = true;
          await _save();
        }
        return known;
      }
    }
    for (final entry in ids.entries.take(4)) {
      final id = entry.key, r = entry.value;
      final known = _media[id];
      final cloud = ep.routes[r].url.startsWith('private:q.');
      if (cloud && !manual && (_cacheMissUntil[id] ?? 0) > _now) continue;
      if (known?['state'] == 'failed' &&
          _now - (known!['since'] as int) <
              (manual
                  ? 30
                  : cloud
                  ? 300
                  : 21600)) {
        continue;
      }
      if (!_pending.add(id)) return known;
      final span = Trial.start('cache', 'request');
      final flags = {'night': night ? 1 : 0, 'automatic': manual ? 0 : 1, 'code': cloud ? 2 : 5};
      try {
        if (!current()) return null;
        var url = ep.routes[r].url;
        if (cloud) {
          final ticket = QuarkTicket(playback: QuarkPlayback(cacheOnly: true, trace: span.trace));
          try {
            final stream = await lib.openRoute(ep.routes[r], ticket: ticket).timeout(const Duration(seconds: 8));
            final uri = Uri.tryParse(stream.url);
            if (stream.headers.isNotEmpty ||
                stream.rendition != 'original' ||
                uri == null ||
                !cacheableQuarkUri(uri) ||
                !LanCache.publicMedia(stream.url)) {
              throw const FormatException();
            }
            url = stream.url;
          } on Object catch (error) {
            span.end(status: error is TimeoutException ? 'timeout' : 'skip', metrics: flags);
            if (!current()) return null;
            _cacheMissUntil.removeWhere((_, until) => until <= _now);
            if (_cacheMissUntil.length >= 128) _cacheMissUntil.remove(_cacheMissUntil.keys.first);
            _cacheMissUntil[id] = _now + 1800;
            continue;
          } finally {
            ticket.cancel();
          }
          if (!current() || !await _paired(e) || !current()) return null;
        }
        final result = await nas.request(
          id,
          url,
          night,
          work: cacheWork(_scope, w),
          priority: manual || !night,
          trace: span.trace,
        );
        if (result['id'] != id) return null;
        if (!current()) {
          if (_running(result['state'])) await nas.remove(id);
          return null;
        }
        final item = <String, dynamic>{
          'id': id,
          'work': viewingKey(w),
          'season': slot.season,
          'episode': slot.episode,
          'manual': manual || known?['manual'] == true,
          if (cloud) 'cloud': true,
          if (cloud && known?['renewed'] == true) 'renewed': true,
          'since': _now,
          for (final k in ['state', 'night', 'error', 'kind']) k: result[k],
        };
        _media[id] = item;
        if (_running(item['state'])) _trialJobs[item] = Trial.start('cache', 'complete', trace: span.trace);
        span.end(
          status: item['state'] == 'failed' ? 'error' : 'ok',
          metrics: {...flags, 'queued': _running(item['state']) ? 1 : 0, 'ready': item['state'] == 'ready' ? 1 : 0},
        );
        if (item['state'] == 'ready') _ready[id] = item['kind'] as String;
        if (!manual && !automatic(w)) await _drop(item, e);
        await _save();
        return item;
      } on CacheRejected catch (err) {
        span.end(status: 'error', metrics: {...flags, 'http': err.status});
        if (err.status == 409 && !manual) return null;
        if (err.status != 400 && err.status != 422) rethrow;
      } on Object catch (error) {
        span.end(status: Trial.failure(error), metrics: flags);
        rethrow;
      } finally {
        span.end(status: 'cancel', metrics: flags);
        _pending.remove(id);
      }
    }
    return null;
  }

  Future<void> _syncCache(int e, bool force) async {
    final nas = _nas;
    if (nas == null) return;
    try {
      final jobs = await nas.jobs();
      if (!_active(e) || nas != _nas) return;
      final remote = {for (final j in jobs) j['id']: j};
      final before = jsonEncode(_media);
      final retry = <Data>[];
      // Avoid a catalogue-wide hash pass for each status heartbeat.
      final planNow = lib.networkSearch && _session == null && (force || _now - _plannedAt >= 180);
      final check = planNow || _media.values.any((j) => _running(j['state']));
      final works = {
        if (check)
          for (final w in lib.agentWorks) viewingKey(w): w,
      };
      _ready.clear();
      _windows.clear();
      for (final j in jobs) {
        if (j['state'] == 'ready' && const {'file', 'hls'}.contains(j['kind'])) {
          _ready[j['id'] as String] = j['kind'] as String;
        }
      }
      for (final row in _media.values.toList()) {
        if (!_active(e)) return;
        final j = remote[row['id']];
        if (j == null) {
          if (!_pending.contains(row['id']) && _now - (row['since'] as int) > 5) _media.remove(row['id']);
          continue;
        }
        final window = j['window'];
        if (window is String &&
            RegExp(r'^[0-9a-f]{32}$').hasMatch(window) &&
            const {'file', 'hls'}.contains(j['kind']) &&
            const {'queued', 'downloading'}.contains(j['state']) &&
            row['drop'] != true &&
            lib.networkSearch) {
          _windows[j['id'] as String] = (j['kind'] as String, window);
        }
        final old = row['state'];
        for (final k in ['state', 'night', 'error', 'kind']) {
          row[k] = j[k];
        }
        final work = works[row['work']];
        if (_running(j['state']) &&
            (row['drop'] == true || row['manual'] == false && work != null && !automatic(work))) {
          await _drop(row, e);
          continue;
        }
        if (old != j['state'] && (j['state'] == 'ready' || j['state'] == 'failed')) {
          final ready = j['state'] == 'ready';
          final reason =
              ready
                  ? 0
                  : switch (j['error']) {
                    'network' => 1,
                    'expired' => 2,
                    'storage' => 3,
                    'unsupported' => 4,
                    'integrity' => 5,
                    'interrupted' => 6,
                    'refresh' => 7,
                    _ => 8,
                  };
          final metrics = {
            'reason': reason,
            'ready': ready ? 1 : 0,
            'night': j['night'] == true ? 1 : 0,
            if (j['bytes'] case final int size) 'bytes': size,
          };
          final span = _trialJobs[row];
          if (span != null) {
            span.end(status: ready ? 'ok' : 'error', metrics: metrics);
            _trialJobs[row] = null;
          } else {
            Trial.event('cache', 'complete', status: ready ? 'ok' : 'error', metrics: metrics);
          }
        }
        if (old != j['state'] && j['state'] == 'ready') {
          if (row['manual'] == true || row['work'] == _session?.key) {
            final number = row['episode'] as int;
            _say(number > 0 ? '第 $number 集已准备好' : '影片已准备好', key: row['work'] as String);
          }
        } else if (j['state'] == 'failed' && old != 'failed') {
          if (j['error'] != 'storage' && work != null) {
            retry.add(row);
          } else if (row['manual'] == true) {
            _say(_cacheStatus(row), key: row['work'] as String);
          }
        }
      }
      if (!_active(e)) return;
      if (before != jsonEncode(_media)) await _save();
      for (final row in retry) {
        final w = works[row['work']]!;
        final i = _index(w, row);
        if (i == null) continue;
        // A night job may wake with an expired short-lived CDN lease.
        // Refresh once with the same binding, then fall back to a public copy.
        final refresh =
            row['cloud'] == true &&
            row['renewed'] != true &&
            const {'expired', 'refresh', 'interrupted'}.contains(row['error']);
        row['since'] = refresh ? 0 : _now;
        if (refresh) row['renewed'] = true;
        final other = await _queue(w, i, e, night: row['night'] == true, manual: row['manual'] == true);
        if (other == null && row['manual'] == true && _active(e)) _say(_cacheStatus(row), key: row['work'] as String);
      }
      if (!_active(e) || _session != null || !planNow) return;
      _plannedAt = _now;
      final planned =
          works.values.where((w) => w.online!.series && !lib.hidden(w) && automatic(w)).toList()
            ..sort((a, b) => (fragile(b) ? 1 : 0) - (fragile(a) ? 1 : 0));
      var count = 0;
      for (final w in planned) {
        final t = w.online!;
        for (final i in upcoming(w, t.resumeIndex, fragile(w) ? 2 : 3)) {
          if (!_active(e) || _session != null || count >= 24) return;
          if (t.episodes[i].watched) continue;
          final result = await _queue(w, i, e, night: true, manual: false);
          if (result != null && _running(result['state'])) count++;
        }
      }
    } on CacheRejected catch (err) {
      if (_active(e) && nas == _nas) _windows.clear();
      if (_active(e) && nas == _nas && err.status != 507 && err.status != 409) _ready.clear();
    } on Object {
      if (_active(e) && nas == _nas) {
        _ready.clear();
        _windows.clear();
      }
    }
  }
}
