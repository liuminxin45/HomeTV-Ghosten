part of 'video_source.dart';

/// One encrypted document per household member and service. No QR codes,
/// resolved playback URLs, or incomplete remote writes are persisted.
class VideoVault {
  VideoVault(String member, {this.service = 'bili'})
    : key = 'video.$service.${service == 'short' ? 'v314' : 'v39'}.${sha256.convert(utf8.encode(member))}';
  final String key, service;
  bool get youtube => service == 'youtube';
  VideoPost? _post(VideoMap value) =>
      youtube
          ? YouTubeVideo.fromStore(value)
          : service == 'short'
          ? HongGuoVideo.fromStore(value)
          : BiliVideo._parse(value);
  static const maxAccounts = 10;
  static const _channel = MethodChannel('living/vault');
  static final _tails = <String, Future<void>>{};
  List<VideoSession> accounts = const [];
  VideoSession? current;
  VideoMap _profiles = {};
  int generation = 0;
  bool writable = false;
  String get _id => current?.key ?? '0';
  final List<VideoMark> marks = [];
  final later = <VideoPost>[], saved = <VideoPost>[];
  VideoMark? mark(VideoPost post, [int? cid]) =>
      marks.where((v) => v.post.key == post.key && (cid == null || v.cid == cid)).firstOrNull;
  List<VideoPost> get history {
    final seen = <String>{};
    return [
      for (final mark in marks)
        if (seen.add(mark.post.key)) mark.post,
    ];
  }

  static VideoMap _encode(VideoPost post) => {
    if (post.service == 'youtube') ...{
      'channel': post.author.channel,
      'fetched': post.fetched,
      if (post.collection == 'channel') 'collection': 'channel',
    },
    if (post.service == 'short') ...{'seriesId': post.id, 'available': post.available, 'episodes': post.episodeCount},
    'title': post.title,
    'aid': post.aid,
    'bvid': post.id,
    'pic': post.cover,
    'mid': post.author.id,
    'author': post.author.name,
    'upic': post.author.avatar,
    'duration': post.seconds,
    'play': post.views,
    'pubdate': post.published,
  };
  void _unpack() {
    final d = _map(_profiles[_id]);
    marks.clear();
    for (final row in _rows(d['marks'])) {
      final post = _post(row);
      if (post != null && _num(row['cid']) > 0) {
        marks.add(VideoMark(post, _num(row['cid']), _num(row['position']), _num(row['total']), _num(row['at'])));
      }
    }
    later
      ..clear()
      ..addAll(_rows(d['later']).map(_post).nonNulls);
    saved
      ..clear()
      ..addAll(_rows(d['saved']).map(_post).nonNulls);
  }

  Future<void> restore() async {
    writable = false;
    final rev = ++generation;
    await _tails[key];
    try {
      final raw = await _channel.invokeMethod<String>('read', key);
      if (rev != generation) throw VideoError.cancelled;
      final data = raw == null ? <String, dynamic>{} : jsonDecode(raw) as VideoMap;
      if (raw != null && (data['accounts'] is! List || data['profiles'] is! VideoMap)) throw VideoError.storage;
      final list = <VideoSession>[];
      for (final row in _rows(data['accounts'])) {
        final uid = _num(row['uid']);
        final entry =
            youtube
                ? _GoogleSession.restore(row)
                : VideoSession(
                  uid,
                  _text(row['name']),
                  Map<String, String>.unmodifiable(_map(row['cookies']).cast<String, String>()),
                  avatar: BiliVideo.image(row['avatar']),
                );
        if (!entry._valid || list.any((e) => e.key == entry.key)) throw VideoError.storage;
        list.add(entry);
      }
      final active = list.where((a) => a.key == data['active']?.toString()).firstOrNull;
      if (data['active'] != null && active == null ||
          list.length > maxAccounts ||
          raw != null && list.length != (data['accounts'] as List).length) {
        throw VideoError.storage;
      }
      _profiles = Map.of(_map(data['profiles']));
      if (youtube) {
        final allowed = {'0', ...list.map((e) => e.key)};
        final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        var changed = false;
        for (final key in _profiles.keys.toList()) {
          if (!allowed.contains(key)) {
            _profiles.remove(key);
            changed = true;
            continue;
          }
          final rows = _map(_profiles[key]);
          for (final name in ['marks', 'saved', 'later']) {
            if (rows[name] is! List) continue;
            final fresh =
                _rows(rows[name]).where((row) {
                  final age = now - _num(row['fetched']);
                  return age >= -300 && age < 30 * 86400;
                }).toList();
            if (fresh.length != (rows[name] as List).length) {
              rows[name] = fresh;
              changed = true;
            }
          }
        }
        if (changed) await _write(list, active, _profiles);
      }
      accounts = List.unmodifiable(list);
      current = active;
      _unpack();
      writable = true;
    } on VideoError {
      rethrow;
    } catch (_) {
      throw VideoError.storage;
    }
  }

  Future<void> _queue(Future<void> Function() action) {
    final owner = generation;
    final run = (_tails[key] ?? Future<void>.value()).then((_) {
      if (!writable) throw VideoError.storage;
      if (owner != generation) throw VideoError.cancelled;
      return action();
    });
    final tail = run.catchError((Object _) {});
    _tails[key] = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_tails[key], tail)) _tails.remove(key);
      }),
    );
    return run;
  }

  Future<void> _write(List<VideoSession> all, VideoSession? active, VideoMap profiles) async {
    if (all.length > maxAccounts) throw VideoError.limit;
    try {
      await _channel.invokeMethod<void>('write', {
        'key': key,
        'value': jsonEncode({
          'accounts': [
            for (final a in all)
              if (a is _GoogleSession)
                a.encode()
              else
                {'uid': a.uid, 'name': a.name, if (a.avatar.isNotEmpty) 'avatar': a.avatar, 'cookies': a._cookies},
          ],
          'active': youtube ? active?.key : active?.uid,
          'profiles': profiles,
        }),
      });
    } catch (_) {
      throw VideoError.storage;
    }
  }

  Future<void> select(VideoSession? next, bool Function() valid, {VideoSession? remove}) => _observed(
    'switch',
    () => _queue(() async {
      if (!valid()) throw VideoError.cancelled;
      if (next != null && (!next._valid || next.google != youtube || next.key == remove?.key)) {
        throw VideoError.mismatch;
      }
      // Keep the visible order stable, including when the same UID renews its session.
      final updated = accounts.where((a) => a.key != remove?.key).toList();
      if (next != null) {
        final i = updated.indexWhere((a) => a.key == next.key);
        if (i < 0) {
          updated.add(next);
        } else {
          updated[i] = next;
        }
      }
      final profiles = Map<String, dynamic>.of(_profiles);
      if (remove != null) profiles.remove(remove.key);
      await _write(updated, next, profiles);
      if (!valid()) {
        await _write(accounts, current, _profiles);
        throw VideoError.cancelled;
      }
      accounts = List.unmodifiable(updated);
      _profiles = profiles;
      // Forgetting a different login must not discard the current in-memory history.
      if (!identical(current, next)) {
        current = next;
        generation++;
        _unpack();
      }
    }),
  );

  void merge(List<VideoMark> rows) {
    final map = <String, VideoMark>{};
    for (final m in [...marks, ...rows]) {
      final k = '${m.post.key}:${m.cid}';
      if (!map.containsKey(k) || m.at > map[k]!.at) map[k] = m;
    }
    final result = map.values.toList()..sort((a, b) => b.at.compareTo(a.at));
    marks
      ..clear()
      ..addAll(result.take(120));
  }

  Future<void> record(VideoMark next) {
    marks.removeWhere((v) => v.post.key == next.post.key && v.cid == next.cid);
    marks.insert(0, next);
    if (marks.length > 120) marks.removeLast();
    return _queue(() => _persist());
  }

  Future<void> toggleGuest(VideoPost post, bool isLater, bool add) => _queue(() async {
    if (current != null && !youtube) throw VideoError.cancelled;
    if (post.service != service || youtube && (isLater ? post.collection.isNotEmpty : post.collection != 'channel')) {
      throw VideoError.invalid;
    }
    final list = isLater ? later : saved;
    final updated = [if (add) post, ...list.where((v) => v.key != post.key)];
    if (youtube && !isLater && updated.length > 5) throw VideoError.pins;
    if (updated.length > 120) throw VideoError.storage;
    // Publish only after the write succeeds. A stale guest rollback must never
    // replace a newly selected account's list.
    await _persist(queue: isLater ? updated : null, favorites: isLater ? null : updated);
    list
      ..clear()
      ..addAll(updated);
  });

  Future<void> _persist({List<VideoPost>? queue, List<VideoPost>? favorites}) async {
    final next = {
      ..._profiles,
      _id: {
        'marks': [
          for (final m in marks)
            {..._encode(m.post), 'cid': m.cid, 'position': m.position, 'total': m.total, 'at': m.at},
        ],
        if (current == null || youtube) 'later': (queue ?? later).map(_encode).toList(),
        if (current == null || youtube) 'saved': (favorites ?? saved).map(_encode).toList(),
      },
    };
    await _write(accounts, current, next);
    _profiles = next;
  }
}
