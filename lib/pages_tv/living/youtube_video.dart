part of 'video_source.dart';

int _ytNumber(String id) => int.parse(sha256.convert(utf8.encode(id)).toString().substring(0, 13), radix: 16) + 1;
final _channelId = RegExp(r'^UC[A-Za-z0-9_-]{22}$');
final _playlistId = RegExp(r'^[a-zA-Z0-9_-]{2,100}$');
final _ytId = RegExp(r'^[A-Za-z0-9_-]{11}$');

class _GoogleSession extends VideoSession {
  _GoogleSession(this.subject, this.channel, String name, this.refresh, String avatar)
    : super(_ytNumber('$subject/$channel'), name, const {}, avatar: avatar);
  factory _GoogleSession.restore(VideoMap row) => _GoogleSession(
    _text(row['sub']),
    _text(row['channel']),
    _text(row['name']),
    _text(row['refresh']),
    YouTubeVideo.image(row['avatar']),
  );
  final String subject, channel, refresh;
  @override
  bool get google => true;
  @override
  String get key => '$subject/$channel';
  @override
  bool get _valid =>
      RegExp(r'^[a-zA-Z0-9_-]{1,255}$').hasMatch(subject) &&
      _channelId.hasMatch(channel) &&
      name.isNotEmpty &&
      refresh.isNotEmpty &&
      refresh.length <= 4096;
  VideoMap encode() => {'sub': subject, 'channel': channel, 'refresh': refresh, 'name': name, 'avatar': avatar};
}

class YouTubeVideo implements VideoSource {
  YouTubeVideo(String owner, {YouTubeLink? link, YouTubeRequest? request})
    : link = link ?? YouTubeLink(owner),
      _test = request;
  @override
  String get service => 'youtube';
  final YouTubeLink link;
  final YouTubeRequest? _test;
  late final _net = _YouTubeHttp(link);
  bool _closed = false;
  final _tokens = <String, ({String token, DateTime until})>{};
  final _inFlight = <String, Future<String>>{};
  Future<VideoMap>? _configuration;
  final _images = <String, Future<Uint8List>>{};
  static String image(dynamic url) {
    if (url is! String || url.length > 2048) return '';
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        !YouTubeLink.accepts(uri.host) ||
        !const ['.ytimg.com', '.ggpht.com', '.googleusercontent.com'].any(uri.host.endsWith)) {
      return '';
    }
    return url;
  }

  Future<Uint8List>? cachedArtwork(String url) => _images[url];
  Future<Uint8List> artwork(String url) {
    if (image(url).isEmpty || _closed) return Future.error(VideoError.invalid);
    if (_images.length >= 24 && !_images.containsKey(url)) _images.remove(_images.keys.first);
    return _images.putIfAbsent(url, () async {
      try {
        return await _net.fetch(Uri.parse(url), const {}, null, image: true);
      } catch (_) {
        _images.remove(url);
        rethrow;
      }
    });
  }

  @override
  void close() {
    _closed = true;
    _tokens.clear();
    _loads.clear();
    _inFlight.clear();
    _images.clear();
    _configuration = null;
    _net.close();
  }

  Future<VideoMap> _credentials() async {
    if (_closed) throw VideoError.cancelled;
    try {
      final cfg = await (_configuration ??= link.config());
      if (_closed) throw VideoError.cancelled;
      if (cfg['configured'] != true) _configuration = null;
      return cfg;
    } catch (_) {
      _configuration = null;
      rethrow;
    }
  }

  Future<VideoMap> _send(Uri uri, {String? bearer, Map<String, String>? body}) async {
    if (_closed) throw VideoError.cancelled;
    final data = await (_test ?? _net.request)(uri, {if (bearer != null) 'Authorization': 'Bearer $bearer'}, body);
    if (_closed) throw VideoError.cancelled;
    return data;
  }

  Future<VideoMap> _token(Map<String, String> fields) async {
    final cfg = await _credentials();
    if (cfg['configured'] != true) throw VideoError.oauth;
    return _send(
      Uri.https('oauth2.googleapis.com', '/token'),
      body: {'client_id': cfg['clientId'], 'client_secret': cfg['clientSecret'], ...fields},
    );
  }

  @override
  Future<VideoQr> login() => _observed('login', () async {
    final cfg = await _credentials();
    if (cfg['configured'] != true) throw VideoError.oauth;
    final d = await _send(
      Uri.https('oauth2.googleapis.com', '/device/code'),
      body: {'client_id': cfg['clientId'], 'scope': 'openid https://www.googleapis.com/auth/youtube.readonly'},
    );
    final url = _text(d['verification_url']);
    final destination = Uri.tryParse(url);
    final code = _text(d['user_code']);
    final device = _text(d['device_code']);
    final expiry = _num(d['expires_in']);
    if (destination == null ||
        destination.scheme != 'https' ||
        destination.userInfo.isNotEmpty ||
        destination.port != 443 ||
        !const {
          'www.google.com',
          'google.com',
          'accounts.google.com',
          'youtube.com',
          'www.youtube.com',
        }.contains(destination.host) ||
        !RegExp(r'^[\x21-\x7e]{3,64}$').hasMatch(code) ||
        device.isEmpty ||
        expiry <= 0) {
      throw VideoError.refused;
    }
    return VideoQr(
      url,
      device,
      code: code,
      expiry: expiry,
      interval: (_num(d['interval']) > 0 ? _num(d['interval']) : 5) * 1000,
    );
  });
  void _validQr(VideoQr qr) {
    if (_closed || qr.cancelled) throw VideoError.cancelled;
    if (qr.age.elapsed.inSeconds >= qr.expiry) throw VideoError.expired;
  }

  @override
  Future<VideoSession?> poll(VideoQr qr) async {
    _validQr(qr);
    if (qr._grant == null) {
      final grant = await _token({'device_code': qr._id, 'grant_type': 'urn:ietf:params:oauth:grant-type:device_code'});
      _validQr(qr);
      switch (grant['error']) {
        case 'authorization_pending':
          return null;
        case 'slow_down':
          qr.interval += 5000;
          return null;
        case 'expired_token':
          throw VideoError.expired;
        case null:
          break;
        default:
          throw VideoError.refused;
      }
      if (_text(grant['refresh_token']).isEmpty) throw VideoError.refused;
      qr._grant = grant;
    }
    final session = await _identity(qr._grant!, _text(qr._grant!['refresh_token']));
    _validQr(qr);
    return session;
  }

  Future<_GoogleSession> _identity(VideoMap grant, String refresh) => _observed('account', () async {
    final token = _text(grant['access_token']);
    if (token.isEmpty) throw VideoError.signedOut;
    final info = await _send(Uri.https('www.googleapis.com', '/oauth2/v3/userinfo'), bearer: token);
    final channel = await _api('channels', {'part': 'snippet', 'mine': 'true'}, token);
    final row = _rows(channel['items']).firstOrNull;
    if (row == null) throw VideoError.refused;
    final snippet = _map(row['snippet']);
    final a = _GoogleSession(_text(info['sub']), _text(row['id']), _text(snippet['title']), refresh, _thumb(snippet));
    if (!a._valid) throw VideoError.refused;
    _remember(a, grant);
    return a;
  });
  void _remember(_GoogleSession user, VideoMap grant) {
    _tokens[user.key] = (
      token: _text(grant['access_token']),
      until: DateTime.now().add(Duration(seconds: _num(grant['expires_in']) - 60)),
    );
  }

  Future<VideoMap> _renew(_GoogleSession account) async {
    final r = await _token({'refresh_token': account.refresh, 'grant_type': 'refresh_token'});
    if (r['error'] == 'invalid_grant') throw VideoError.signedOut;
    if (_text(r['access_token']).isEmpty) throw VideoError.refused;
    return r;
  }

  @override
  Future<VideoSession> verify(VideoSession session) async {
    if (session is! _GoogleSession) throw VideoError.mismatch;
    final grant = await _renew(session);
    final account = await _identity(grant, grant['refresh_token'] ?? session.refresh);
    if (account.key != session.key) throw VideoError.mismatch;
    return account;
  }

  Future<String> _bearer(VideoSession session) {
    if (session is! _GoogleSession) throw VideoError.mismatch;
    final cached = _tokens[session.key];
    if (cached != null && cached.until.isAfter(DateTime.now())) return Future.value(cached.token);
    return _inFlight.putIfAbsent(session.key, () async {
      try {
        final r = await _renew(session);
        _remember(session, r);
        return _text(r['access_token']);
      } finally {
        _inFlight.remove(session.key);
      }
    });
  }

  Future<VideoMap> _api(String resource, Map<String, String> fields, String? token) async {
    final args = {...fields};
    if (token == null) {
      final cfg = await _credentials();
      final key = _text(cfg['apiKey']);
      if (key.isEmpty) throw cfg['configured'] == true ? VideoError.authorize : VideoError.oauth;
      args['key'] = key;
    }
    final target = Uri.https('youtube.googleapis.com', '/youtube/v3/$resource', args);
    // One retry for idempotent reads only. No device-code, refresh-token,
    // quota, content restriction or user write is replayed.
    for (var attempt = 0; ; attempt++) {
      try {
        final data = await _send(target, bearer: token);
        final error = _map(data['error']);
        if (error.isEmpty) return data;
        final reason = _rows(error['errors']).firstOrNull?['reason'];
        if (const {'quotaExceeded', 'dailyLimitExceeded', 'dailyLimitExceededUnreg'}.contains(reason)) {
          throw VideoError.quota;
        }
        if (const {'rateLimitExceeded', 'userRateLimitExceeded'}.contains(reason) || error['code'] == 429) {
          throw VideoError.busy;
        }
        if (error['code'] == 401) throw VideoError.signedOut;
        if (error['code'] == 403) throw VideoError.denied;
        if (error['code'] == 404) throw VideoError.removed;
        if (_num(error['code']) >= 500) throw VideoError.offline;
        throw VideoError.invalid;
      } catch (e) {
        if (_closed) throw VideoError.cancelled;
        final reason =
            e is TimeoutException
                ? VideoError.slow
                : e is IOException
                ? VideoError.offline
                : e;
        if (attempt > 0 || !const {VideoError.offline, VideoError.slow, VideoError.proxy}.contains(reason)) {
          if (reason is VideoError) throw reason;
          rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 350));
        if (_closed) throw VideoError.cancelled;
      }
    }
  }

  Future<VideoMap> _readFor(String resource, Map<String, String> fields, VideoSession? account) async {
    final token = account == null ? null : await _bearer(account);
    try {
      return await _api(resource, fields, token);
    } on VideoError catch (e) {
      if (_closed || account == null || e != VideoError.signedOut) rethrow;
      if (_tokens[account.key]?.token == token) _tokens.remove(account.key);
      return _api(resource, fields, await _bearer(account));
    }
  }

  String _thumb(VideoMap snippet) {
    final sizes = _map(snippet['thumbnails']);
    for (final k in ['maxres', 'standard', 'high', 'medium', 'default']) {
      final src = image(_map(sizes[k])['url']);
      if (src.isNotEmpty) return src;
    }
    return '';
  }

  int _seconds(String duration) {
    final m = RegExp(r'^PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?$').firstMatch(duration);
    return m == null ? 0 : _num(m[1]) * 3600 + _num(m[2]) * 60 + _num(m[3]);
  }

  static VideoPost? fromStore(VideoMap data) {
    final id = _text(data['bvid']), channel = _text(data['channel']);
    final pinned = data['collection'] == 'channel';
    if ((pinned ? id != channel : !_ytId.hasMatch(id)) || !_channelId.hasMatch(channel)) return null;
    return VideoPost(
      service: 'youtube',
      collection: pinned ? 'channel' : '',
      id: id,
      aid: _ytNumber(id),
      title: _text(data['title']),
      author: VideoAuthor(_ytNumber(channel), _text(data['author']), '', channel),
      cover: image(data['pic']),
      fetched: _num(data['fetched']),
      seconds: _num(data['duration']),
      views: _num(data['play']),
      published: _num(data['pubdate']),
    );
  }

  VideoPost? _parse(VideoMap row, {bool collection = false}) {
    final s = _map(row['snippet']);
    final res = _map(s['resourceId']);
    final id = _text(_map(row['id'])['videoId'] ?? res['videoId'] ?? res['channelId'] ?? row['id']);
    final title = _text(s['title']);
    final channel = _text(res['channelId'] ?? s['videoOwnerChannelId'] ?? s['channelId']);
    if (!(collection ? _playlistId : _ytId).hasMatch(id) || title.isEmpty || !_channelId.hasMatch(channel)) return null;
    final t = DateTime.tryParse(_text(s['publishedAt']));
    return VideoPost(
      service: service,
      id: id,
      aid: _ytNumber(id),
      title: title,
      fetched: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      collection: collection ? (res['channelId'] != null ? 'channel' : 'playlist') : '',
      author: VideoAuthor(
        _ytNumber(channel),
        _text(res['channelId'] != null ? title : s['videoOwnerChannelTitle'] ?? s['channelTitle']),
        '',
        channel,
      ),
      cover: _thumb(s),
      description: _text(s['description']),
      views: _num(_map(row['statistics'])['viewCount']),
      seconds: _seconds(_text(_map(row['contentDetails'])['duration'])),
      published: t == null ? 0 : t.millisecondsSinceEpoch ~/ 1000,
    );
  }

  // Coalesce concurrent identical lookups. Never share an authenticated result
  // with another Google subject or with the guest session.
  final _loads = <(VideoLane, String?, String, String, String?, String?), Future<VideoBatch>>{};
  @override
  Future<VideoBatch> load(
    VideoLane lane,
    VideoSession? account, {
    String cursor = '',
    String query = '',
    VideoAuthor? author,
    VideoPost? post,
  }) {
    if (_closed) return Future.error(VideoError.cancelled);
    final key = (lane, account?.key, cursor, query.trim(), author?.channel, post?.id);
    return _loads.putIfAbsent(key, () async {
      try {
        return await _fetch(lane, account, cursor: cursor, query: query.trim(), author: author, post: post);
      } finally {
        _loads.remove(key);
      }
    });
  }

  Future<VideoBatch> _fetch(
    VideoLane lane,
    VideoSession? account, {
    required String cursor,
    required String query,
    required VideoAuthor? author,
    required VideoPost? post,
  }) => _observed(lane == VideoLane.search ? 'search' : 'catalog', () async {
    if ((lane == VideoLane.following || lane == VideoLane.saved) && account == null) throw VideoError.authorize;
    final args = {'part': 'snippet', 'maxResults': '25', if (cursor.isNotEmpty) 'pageToken': cursor};
    String resource;
    switch (lane) {
      case VideoLane.featured:
      case VideoLane.popular:
        resource = 'videos';
        args.addAll({
          'part': 'snippet,contentDetails,statistics,status',
          'chart': 'mostPopular',
          'regionCode': lane == VideoLane.featured ? 'TW' : 'US',
        });
      case VideoLane.search:
        if (query.trim().isEmpty) return const VideoBatch([]);
        resource = 'search';
        args.addAll({
          'q': query,
          'type': 'video',
          'videoEmbeddable': 'true',
          'videoSyndicated': 'true',
          'safeSearch': 'moderate',
        });
      case VideoLane.following:
        resource = 'subscriptions';
        args.addAll({'mine': 'true', 'order': 'alphabetical'});
      case VideoLane.saved:
        resource = 'playlists';
        args['mine'] = 'true';
      case VideoLane.creator:
        if (author == null || !_channelId.hasMatch(author.channel)) throw VideoError.invalid;
        final d = await _readFor('channels', {'part': 'contentDetails', 'id': author.channel}, account);
        final pl = _map(_map(_rows(d['items']).firstOrNull?['contentDetails'])['relatedPlaylists'])['uploads'];
        if (pl is! String || !_playlistId.hasMatch(pl)) throw VideoError.removed;
        resource = 'playlistItems';
        args['playlistId'] = pl;
      case VideoLane.related:
        if (post?.collection != 'playlist') throw VideoError.unsupported;
        resource = 'playlistItems';
        args['playlistId'] = post!.id;
      default:
        return const VideoBatch([]);
    }
    final result = await _readFor(resource, args, account);
    final folders = lane == VideoLane.following || lane == VideoLane.saved;
    return VideoBatch(
      _rows(result['items'])
          .where((r) {
            if (resource != 'videos') return true;
            final state = _map(r['status']);
            return state['embeddable'] != false && state['privacyStatus'] != 'private' && state['madeForKids'] != true;
          })
          .map((r) => _parse(r, collection: folders))
          .nonNulls
          .toList(),
      next: _text(result['nextPageToken']),
    );
  });
  @override
  Future<VideoPost> detail(VideoPost post, VideoSession? account) async =>
      (await playQueue(post, [post], account)).single;

  /// One videos.list request checks every playable neighbour. The isolated
  /// WebView never receives keys, tokens, an arbitrary URL or a playlist ID.
  // Keep the raw input boundary even when the last items are unplayable.
  List<String> queueWindow(VideoPost post, Iterable<VideoPost> feed) {
    final ids =
        {
          for (final v in feed)
            if (v.service == service && _ytId.hasMatch(v.id) && v.collection.isEmpty) v.id,
          post.id,
        }.toList();
    final first = (ids.indexOf(post.id) - 24).clamp(0, ids.length > 50 ? ids.length - 50 : 0);
    return ids.skip(first).take(50).toList();
  }

  Future<List<VideoPost>> playQueue(
    VideoPost post,
    Iterable<VideoPost> feed,
    VideoSession? account, {
    bool continuation = false,
  }) => _observed('detail', () async {
    if (post.service != service || !_ytId.hasMatch(post.id) || post.collection.isNotEmpty) throw VideoError.invalid;
    final window = queueWindow(post, feed);
    final r = await _readFor('videos', {
      'part': 'snippet,status,contentDetails,statistics',
      'id': window.join(','),
    }, account);
    final rows = {for (final item in _rows(r['items'])) item['id']: item};
    final allowed = <VideoPost>[];
    for (final id in window) {
      final row = rows[id];
      if (row == null) {
        if (!continuation && id == post.id) throw VideoError.removed;
        continue;
      }
      final status = _map(row['status']);
      if (status['embeddable'] != true || status['privacyStatus'] == 'private' || status['madeForKids'] != false) {
        if (!continuation && id == post.id) throw VideoError.noEmbed;
        continue;
      }
      final full = _parse(row);
      if (full == null || full.id != id) {
        if (!continuation && id == post.id) throw VideoError.invalid;
        continue;
      }
      allowed.add(full);
    }
    return allowed;
  });
  // The embedded player owns playback. Never expose a resolved CDN URL.
  @override
  Future<VideoStream> resolve(VideoPost post, VideoPart part, VideoSession? account, int quality) async =>
      throw VideoError.unsupported;
  @override
  Future<void> later(VideoSession account, VideoPost post, bool add) async => throw VideoError.unsupported;
  @override
  Future<void> save(VideoSession account, VideoPost post, bool add) async => throw VideoError.unsupported;
  @override
  Future<void> history(VideoSession account, VideoMark mark) async => throw VideoError.unsupported;
}
