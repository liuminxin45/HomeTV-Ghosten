part of 'video_source.dart';

typedef VideoReply = ({VideoMap body, Map<String, String> cookies});
typedef VideoHttp =
    Future<VideoReply> Function(String path, Map<String, String> fields, Map<String, String> cookies, bool post);

/// Transport is origin pinned. Only the passport poll may issue a new session.
/// Neither the CDN nor the artwork loader receives a cookie or CSRF token.
class BiliVideo implements VideoSource {
  BiliVideo({VideoHttp? http}) : _http = http;
  final VideoHttp? _http;
  final _client =
      HttpClient()
        ..connectionTimeout = const Duration(seconds: 5)
        ..maxConnectionsPerHost = 2;
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  static const headers = {'User-Agent': _ua, 'Referer': 'https://www.bilibili.com/'};
  static const _allowed = {'SESSDATA', 'bili_jct', 'DedeUserID', 'DedeUserID__ckMd5', 'sid'};
  static const _qr = '/x/passport-login/web/qrcode/';
  @override
  String get service => 'bili';
  bool _closed = false;
  final _pending = <Completer<VideoReply>>{};
  Future<VideoReply> _request(String path, Map<String, String> params, VideoSession? user, bool post) async {
    final done = Completer<VideoReply>();
    _pending.add(done);
    try {
      unawaited(
        (_http ?? _send)(path, params, user?._cookies ?? const {}, post).then(
          (response) {
            if (!done.isCompleted) done.complete(response);
          },
          onError: (Object error) {
            if (!done.isCompleted) done.completeError(error);
          },
        ),
      );
      return await done.future.timeout(const Duration(seconds: 9));
    } finally {
      _pending.remove(done);
    }
  }

  @override
  void close() {
    _closed = true;
    for (final request in _pending) {
      if (!request.isCompleted) request.completeError(VideoError.cancelled);
    }
    _client.close(force: true);
  }

  static bool _cookie(String name, String value) =>
      _allowed.contains(name) && value.length <= 4096 && RegExp(r'^[\x21-\x3a\x3c-\x7e]+$').hasMatch(value);
  static String _https(dynamic raw, List<String> hosts) {
    if (raw is! String || raw.isEmpty || raw.contains(r'\')) return '';
    final u = Uri.tryParse(raw.startsWith('//') ? 'https:$raw' : raw);
    if (u == null ||
        !['https', 'http'].contains(u.scheme) ||
        u.userInfo.isNotEmpty ||
        u.hasFragment ||
        u.hasPort && u.port != 443 ||
        !hosts.any((h) => u.host == h || u.host.endsWith('.$h'))) {
      return '';
    }
    return u.replace(scheme: 'https').toString();
  }

  static String image(dynamic url) => _https(url, const ['hdslb.com', 'biliimg.com', 'bilibili.com']);
  static String _media(dynamic url) => _https(url, const ['bilivideo.com', 'bilivideo.cn', 'bilivideo.net']);
  // Keep only an in-memory hostname and a monotonic expiry. Never cache signed addresses.
  final _clock = Stopwatch()..start();
  final _edgeExpiry = <String, Duration>{};
  void reportEdgeFailure(String url) {
    final safe = _media(url);
    if (_closed || safe.isEmpty) return;
    final host = Uri.parse(safe).host;
    _edgeExpiry.remove(host);
    if (_edgeExpiry.length >= 16) _edgeExpiry.remove(_edgeExpiry.keys.first);
    _edgeExpiry[host] = _clock.elapsed + const Duration(minutes: 2);
  }

  List<String> preferHealthy(Iterable<String> urls) {
    final now = _clock.elapsed;
    _edgeExpiry.removeWhere((_, until) => until <= now);
    final good = <String>[], delayed = <String>[];
    for (final url in urls.map(_media).where((u) => u.isNotEmpty).toSet()) {
      (_edgeExpiry.containsKey(Uri.parse(url).host) ? delayed : good).add(url);
    }
    return good..addAll(delayed);
  }

  Future<VideoReply> _send(String path, Map<String, String> fields, Map<String, String> cookies, bool post) async {
    final passport = path.startsWith(_qr);
    final uri = Uri.https(passport ? 'passport.bilibili.com' : 'api.bilibili.com', path, post ? null : fields);
    final req = await _client.openUrl(post ? 'POST' : 'GET', uri);
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    if (!passport && cookies.isNotEmpty) {
      req.headers.set(
        'Cookie',
        cookies.entries.where((e) => _cookie(e.key, e.value)).map((e) => '${e.key}=${e.value}').join('; '),
      );
    }
    if (post) {
      req.headers.set('Origin', 'https://www.bilibili.com');
      req.headers.contentType = ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
      req.write(Uri(queryParameters: fields).query);
    }
    final response = await req.close();
    if (response.statusCode != 200) {
      await response.listen(null).cancel();
      if ([412, 429, 403].contains(response.statusCode)) throw VideoError.blocked;
      throw post ? VideoError.uncertain : VideoError.offline;
    }
    final values = <String, String>{};
    if (path == '${_qr}poll') {
      for (final line in response.headers['set-cookie'] ?? const <String>[]) {
        final pair = line.split(';').first;
        final i = pair.indexOf('=');
        if (i > 0 && _cookie(pair.substring(0, i), pair.substring(i + 1))) {
          values[pair.substring(0, i)] = pair.substring(i + 1);
        }
      }
    }
    int size = 0;
    final data =
        await utf8.decoder
            .bind(
              response.map((bytes) {
                size += bytes.length;
                if (size > 4 * 1024 * 1024) throw const FormatException();
                return bytes;
              }),
            )
            .join();
    return (body: _map(jsonDecode(data)), cookies: values);
  }

  Future<VideoReply> _call(String path, {VideoSession? user, VideoMap fields = const {}, bool post = false}) async {
    if (_closed) throw VideoError.cancelled;
    final params = {
      for (final e in fields.entries)
        if (e.value != null) e.key: e.value.toString(),
    };
    if (post) {
      final csrf = user?._cookies['bili_jct'];
      if (csrf == null || csrf.isEmpty) throw VideoError.signedOut;
      params['csrf'] = csrf;
    }
    try {
      final r = await _request(path, params, user, post);
      if (_closed) throw VideoError.cancelled;
      switch (r.body['code']) {
        case 0:
          return r;
        case -101:
        case -111:
        case -4001:
          throw VideoError.signedOut;
        case -352:
        case -412:
        case -509:
        case -799:
          throw VideoError.blocked;
        case -404:
        case 62002:
        case 62004:
          throw VideoError.removed;
        case -10403:
        case -403:
        case -10404:
        case 6002003:
          throw VideoError.denied;
        default:
          throw post ? VideoError.uncertain : VideoError.invalid;
      }
    } on VideoError {
      rethrow;
    } catch (e) {
      if (_closed) throw VideoError.cancelled;
      if (post) throw VideoError.uncertain;
      rethrow;
    }
  }

  Future<VideoMap> _data(String path, VideoSession? user, [VideoMap q = const {}]) async {
    final value = (await _call(path, user: user, fields: q)).body['data'];
    if (value is! VideoMap) throw VideoError.invalid;
    return value;
  }

  @override
  Future<VideoQr> login() => _observed('login', () async {
    final d = await _data('${_qr}generate', null);
    final url = _https(d['url'], const ['bilibili.com']);
    final id = _text(d['qrcode_key']);
    if (url.isEmpty || id.isEmpty || Uri.parse(url).queryParameters['qrcode_key'] != id) throw VideoError.invalid;
    return VideoQr(url, id);
  });
  @override
  Future<VideoSession?> poll(VideoQr code) async {
    void valid() {
      if (code.cancelled || _closed) throw VideoError.cancelled;
      if (code.age.elapsed.inSeconds >= 180) throw VideoError.expired;
    }

    valid();
    if (code._pending == null) {
      final reply = await _call('${_qr}poll', fields: {'qrcode_key': code._id});
      valid();
      final d = _map(reply.body['data']);
      switch (d['code']) {
        case 86101:
          return null;
        case 86090:
          code.scanned = true;
          return null;
        case 86038:
          throw VideoError.expired;
        case 0:
          break;
        default:
          throw VideoError.blocked;
      }
      code.scanned = true;
      final cookies = {
        for (final e in reply.cookies.entries)
          if (_cookie(e.key, e.value)) e.key: e.value,
      };
      // Query values are already encoded for use as cookies. Never navigate to this URL.
      final url = Uri.tryParse(_text(d['url']));
      if (url != null && url.scheme == 'https' && url.host.endsWith('.bilibili.com')) {
        for (final pair in url.query.split('&')) {
          final n = pair.indexOf('=');
          if (n > 0 && _cookie(pair.substring(0, n), pair.substring(n + 1))) {
            cookies.putIfAbsent(pair.substring(0, n), () => pair.substring(n + 1));
          }
        }
      }
      if (!cookies.containsKey('SESSDATA') || !cookies.containsKey('bili_jct')) throw VideoError.invalid;
      code._pending = VideoSession(_num(cookies['DedeUserID']), '', cookies);
    }
    final result = await verify(code._pending!);
    valid();
    return result;
  }

  @override
  Future<VideoSession> verify(VideoSession session) => _observed('account', () async {
    final d = await _data('/x/web-interface/nav', session);
    final uid = _num(d['mid']);
    if (d['isLogin'] != true || uid <= 0 || session.uid != 0 && uid != session.uid || _text(d['uname']).isEmpty) {
      throw VideoError.signedOut;
    }
    final user = VideoSession(uid, _text(d['uname']), Map.unmodifiable(session._cookies), avatar: image(d['face']));
    if (!user._valid) throw VideoError.signedOut;
    return user;
  });
  static VideoPost? _parse(VideoMap row, {bool collection = false}) {
    final history = _map(row['history']);
    final owner = _map(row['owner'] ?? row['upper']);
    final id = _text(row['bvid'] ?? history['bvid'] ?? row['bv_id']);
    final title = _text(row['title']);
    final aid = _num(row['aid'] ?? history['oid'] ?? row['id']);
    if (!RegExp(r'^BV[0-9A-Za-z]{10}$').hasMatch(id) ||
        title.isEmpty ||
        aid <= 0 ||
        row['goto'] != null && row['goto'] != 'av' ||
        _num(row['is_pay']) == 1 ||
        row['is_upower_exclusive'] == true ||
        _num(row['is_upower_exclusive']) == 1 ||
        _num(row['type']) == 24 ||
        history.isNotEmpty && history['business'] != 'archive') {
      return null;
    }
    final author = VideoAuthor(
      _num(owner['mid'] ?? row['mid'] ?? row['author_mid']),
      _text(owner['name'] ?? row['author'] ?? row['author_name']),
      image(owner['face'] ?? row['upic'] ?? row['author_face']),
    );
    final parts = <VideoPart>[];
    for (final p in _rows(row['pages'])) {
      final cid = _num(p['cid']);
      if (cid <= 0) continue;
      parts.add(VideoPart(cid, _text(p['part']), _num(p['duration'])));
    }
    return VideoPost(
      service: 'bili',
      id: id,
      aid: aid,
      title: title,
      author: author,
      cover: image(row['pic'] ?? row['cover']),
      seconds: _duration(row['duration'] ?? row['duration_text']),
      views: _num(_map(row['stat'])['view'] ?? row['play'] ?? _map(row['cnt_info'])['play']),
      published: _num(row['pubdate'] ?? row['created']),
      description: _text(row['desc'] ?? row['description'] ?? row['intro']),
      parts: parts,
      siblings: collection ? _section(row, author, id) : const [],
    );
  }

  // A Bilibili section contains independent submissions. Never turn their
  // labels into CIDs. Resolve each BV again under the active account on selection.
  static List<VideoPost> _section(VideoMap row, VideoAuthor owner, String current) {
    final season = _map(row['ugc_season']);
    if (owner.id <= 0 || _num(season['mid']) != owner.id) return const [];
    for (final section in _rows(season['sections'])) {
      final eps = _rows(section['episodes']).take(500).toList();
      if (!eps.any((e) => e['bvid'] == current)) continue;
      final result = <String, VideoPost>{};
      for (final e in eps) {
        final arc = _map(e['arc']);
        final other = _num(_map(arc['author'])['mid']);
        if (other > 0 && other != owner.id || _num(e['is_pay']) != 0) continue;
        final part = _parse({
          'bvid': e['bvid'],
          'aid': e['aid'],
          'title': e['title'],
          'mid': owner.id,
          'author': owner.name,
          'duration': arc['duration'],
          'pic': arc['pic'],
        });
        if (part != null) result[part.id] = part;
      }
      if (result.containsKey(current) && result.length > 1) return result.values.toList(growable: false);
    }
    return const [];
  }

  static List<VideoPost> _posts(dynamic data) => _rows(data).map(_parse).nonNulls.toList();
  @override
  Future<VideoPost> detail(VideoPost post, VideoSession? account) => _observed('detail', () async {
    final d = await _data('/x/web-interface/view', account, {'bvid': post.id});
    final full = _parse(d, collection: true);
    if (full == null || full.key != post.key || full.aid != post.aid || full.parts.isEmpty) throw VideoError.invalid;
    if (post.author.id > 0 && full.author.id > 0 && post.author.id != full.author.id) throw VideoError.invalid;
    if (_num(_map(d['rights'])['is_stein_gate']) == 1 || _text(d['redirect_url']).isNotEmpty) {
      throw VideoError.unsupported;
    }
    return full;
  });
  @override
  Future<VideoStream> resolve(VideoPost post, VideoPart part, VideoSession? account, int quality) =>
      _observed('resolve', () async {
        if (!post.parts.any((p) => p.id == part.id)) throw VideoError.invalid;
        final d = await _data('/x/player/wbi/playurl', account, {
          'bvid': post.id,
          'cid': part.id,
          'qn': quality,
          'fnval': 1,
          'fnver': 0,
          'fourk': 0,
        });
        if (_num(d['is_preview']) == 1 || d['is_preview'] == true || _num(d['is_pay']) == 1 || d['durl'] == null) {
          throw VideoError.denied;
        }
        final segments = _rows(d['durl']).toList();
        if (segments.length != 1) throw VideoError.unsupported;
        final segment = segments.single;
        final urls = preferHealthy([
          _text(segment['url']),
          if (segment['backup_url'] is List)
            for (final url in segment['backup_url']) _text(url),
        ]);
        final actual = _num(d['quality']);
        final qualities = <int, String>{};
        final levels = d['accept_quality'];
        final labels = d['accept_description'];
        if (levels is List && labels is List) {
          for (final (i, n) in levels.indexed) {
            final q = _num(n);
            if ([16, 32, 64, 80].contains(q) && i < labels.length && _text(labels[i]).isNotEmpty) {
              qualities[q] = _text(labels[i]);
            }
          }
        }
        if (actual <= 0 || urls.isEmpty) throw VideoError.unsupported;
        qualities.putIfAbsent(
          actual,
          () => switch (actual) {
            16 => '360P',
            32 => '480P',
            64 => '720P',
            80 => '1080P',
            _ => '默认清晰度',
          },
        );
        return VideoStream(
          urls,
          actual,
          qualities,
          headers,
          previousCid: _num(d['last_play_cid']),
          previousSeconds: _num(d['last_play_time']) ~/ 1000,
        );
      });

  Future<int> _folder(VideoSession user) async {
    final d = await _data('/x/v3/fav/folder/created/list-all', user, {'up_mid': user.uid, 'type': 2});
    final folders = _rows(d['list']);
    final defaultFolder = folders.where((e) => e['attr'] is int && _num(e['attr']) & 2 == 0).firstOrNull;
    final id = _num((defaultFolder ?? folders.firstOrNull)?['id']);
    if (id <= 0) throw VideoError.folder;
    return id;
  }

  Future<VideoBatch> _find(String keyword, int page, VideoSession? account, {VideoAuthor? owner}) async {
    final d = await _data('/x/web-interface/wbi/search/type', account, {
      'search_type': 'video',
      'keyword': keyword,
      'page': page,
      'order': owner == null ? 'totalrank' : 'pubdate',
    });
    final posts = _posts(d['result']).where((v) => owner == null || v.author.id == owner.id).toList();
    return VideoBatch(posts, next: page < _num(d['numPages']) ? '${page + 1}' : '');
  }

  @override
  Future<VideoBatch> load(
    VideoLane lane,
    VideoSession? account, {
    String cursor = '',
    String query = '',
    VideoAuthor? author,
    VideoPost? post,
  }) => _observed(lane == VideoLane.search ? 'search' : 'catalog', () async {
    final page = int.tryParse(cursor) ?? 1;
    final next = '${page + 1}';
    switch (lane) {
      case VideoLane.comics:
      case VideoLane.liveDrama:
        throw VideoError.unsupported;
      case VideoLane.featured:
        final d = await _data('/x/web-interface/index/top/feed/rcmd', account, {
          'ps': 20,
          'fresh_type': 3,
          'fresh_idx': page,
          'fresh_idx_1h': page,
        });
        return VideoBatch(_posts(d['item']), next: next);
      case VideoLane.popular:
        final d = await _data('/x/web-interface/popular', account, {'ps': 20, 'pn': page});
        return VideoBatch(_posts(d['list']), next: d['no_more'] == true ? '' : next);
      case VideoLane.search:
        if (query.trim().isEmpty) return const VideoBatch([]);
        return _find(query.trim(), page, account);
      case VideoLane.related:
        if (post == null) throw VideoError.invalid;
        final r = await _call('/x/web-interface/archive/related', user: account, fields: {'bvid': post.id});
        return VideoBatch(_posts(r.body['data']).where((v) => v.key != post.key).toList());
      case VideoLane.creator:
        if (author == null || author.id <= 0) throw VideoError.invalid;
        try {
          final d = await _data('/x/space/wbi/arc/search', account, {
            'mid': author.id,
            'pn': page,
            'ps': 20,
            'order': 'pubdate',
          });
          final videos = _posts(_map(d['list'])['vlist']).where((v) => v.author.id == author.id).toList();
          if (videos.isNotEmpty) {
            return VideoBatch(videos, next: page * 20 < _num(_map(d['page'])['count']) ? next : '');
          }
        } on VideoError catch (e) {
          // A space can decline the anonymous listing. Only show public search
          // results with the exact same owner. Playback entitlements are separate.
          if (e != VideoError.blocked && e != VideoError.invalid && e != VideoError.denied) rethrow;
        }
        if (author.name.isEmpty) throw VideoError.invalid;
        return _find(author.name, page, account, owner: author);
      case VideoLane.following:
        if (account == null) throw VideoError.signedOut;
        final d = await _data('/x/polymer/web-dynamic/v1/feed/all', account, {
          'type': 'video',
          if (cursor.isNotEmpty) 'offset': cursor,
          'timezone_offset': -480,
        });
        final videos = <VideoPost>[];
        for (final item in _rows(d['items'])) {
          final modules = _map(item['modules']);
          final creator = _map(modules['module_author']);
          final arc = _map(_map(_map(modules['module_dynamic'])['major'])['archive']);
          final parsed = _parse({
            ...arc,
            'owner': creator,
            'pubdate': creator['pub_ts'],
            'aid': arc['aid'] ?? arc['avid'],
          });
          if (parsed != null) videos.add(parsed);
        }
        return VideoBatch(videos, next: d['has_more'] == true ? _text(d['offset']) : '');
      case VideoLane.history:
        if (account == null) throw VideoError.signedOut;
        final c = cursor.split('.');
        final d = await _data('/x/web-interface/history/cursor', account, {
          'type': 'archive',
          'ps': 24,
          if (c.length == 2) ...{'max': c.first, 'view_at': c.last, 'business': 'archive'},
        });
        final marks = <VideoMark>[];
        for (final row in _rows(d['list'])) {
          final v = _parse(row);
          final cid = _num(_map(row['history'])['cid']);
          if (v != null && cid > 0) {
            marks.add(VideoMark(v, cid, _num(row['progress']), v.seconds, _num(row['view_at'])));
          }
        }
        final after = _map(d['cursor']);
        return VideoBatch(
          marks.map((m) => m.post).toList(),
          marks: marks,
          next: _num(after['max']) > 0 ? '${after['max']}.${after['view_at']}' : '',
        );
      case VideoLane.later:
        if (account == null) throw VideoError.signedOut;
        final d = await _data('/x/v2/history/toview/web', account);
        return VideoBatch(_posts(d['list']));
      case VideoLane.saved:
        if (account == null) throw VideoError.signedOut;
        final folder = await _folder(account);
        final d = await _data('/x/v3/fav/resource/list', account, {
          'media_id': folder,
          'pn': page,
          'ps': 20,
          'platform': 'web',
          'order': 'mtime',
        });
        return VideoBatch(_posts(d['medias']), next: d['has_more'] == true ? next : '');
    }
  });
  @override
  Future<void> later(VideoSession account, VideoPost post, bool add) => _observed('later', () async {
    await _call('/x/v2/history/toview/${add ? 'add' : 'del'}', user: account, post: true, fields: {'aid': post.aid});
  });
  @override
  Future<void> save(VideoSession account, VideoPost post, bool add) => _observed('favorite', () async {
    final folder = await _folder(account);
    if (_closed) throw VideoError.cancelled;
    await _call(
      '/x/v3/fav/resource/deal',
      user: account,
      post: true,
      fields: {'rid': post.aid, 'type': 2, (add ? 'add_media_ids' : 'del_media_ids'): folder, 'platform': 'web'},
    );
  });
  @override
  Future<void> history(VideoSession account, VideoMark mark) => _observed('history', () async {
    await _call(
      '/x/v2/history/report',
      user: account,
      post: true,
      fields: {
        'aid': mark.post.aid,
        'cid': mark.cid,
        'progress': mark.finished ? -1 : mark.position,
        'platform': 'web',
      },
    );
  });
}
