part of 'video_source.dart';

typedef _CommunityDrama = ({VideoPost post, String kind, Map<int, int> refs});
typedef _Cut = ({int station, bool combined, List<List<String>> slots});

/// This release uses wmefanit/hongguo-data for identity. No official player,
/// app-only endpoints, QR handoff, inferred chapter marks or stored media URLs.
class HongGuoVideo implements VideoSource {
  HongGuoVideo({
    Future<String> Function()? catalog,
    Future<String> Function(Uri)? read,
    Iterable<String> Function()? enabled,
  }) : _catalog = catalog,
       _read = read,
       _enabled = enabled ?? _none;
  static const asset = 'assets/living/hongguo.json';
  static const stations = [
    'https://360zy.com/api.php/provide/vod',
    'https://www.huyaapi.com/api.php/provide/vod',
    'https://hhzyapi.com/api.php/provide/vod',
  ];
  static const _cdn = ['maowushi.com', 'huyall.com', 'hhuus.com'];
  static const combinedId = 1000000;
  static const headers = <String, String>{};
  static Iterable<String> _none() => const [];
  static final _id = RegExp(r'^[1-9]\d{15,19}$');
  final Future<String> Function()? _catalog;
  final Future<String> Function(Uri)? _read;
  final Iterable<String> Function() _enabled;
  final _grants = Expando<({String id, Map<int, List<String>> streams})>();
  Future<Map<String, _CommunityDrama>>? _loading;
  Map<String, _CommunityDrama>? _known;
  static String image(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.authority != uri.host ||
        uri.hasQuery ||
        uri.hasFragment ||
        !RegExp(r'^p[0-9]+-novel(?:-seo)?\.byteimg\.com$').hasMatch(uri.host) ||
        !RegExp(r'^/novel-pic/[a-zA-Z0-9_.:~-]{3,220}$').hasMatch(uri.path)) {
      return '';
    }
    return value;
  }

  @override
  String get service => 'short';
  bool _closed = false;
  HttpClient? _client;
  @override
  void close() {
    _closed = true;
    _client?.close(force: true);
    _known = null;
  }

  Future<String> _page(Uri uri) async {
    if (_closed) throw VideoError.cancelled;
    if (_read case final fetch?) return fetch(uri);
    final client =
        _client ??=
            (HttpClient()
              ..connectionTimeout = const Duration(seconds: 4)
              ..idleTimeout = const Duration(seconds: 12)
              ..maxConnectionsPerHost = 3);
    HttpClientRequest? request;
    bool expired = false;
    Future<String> get() async {
      final req = request = await client.getUrl(uri);
      if (_closed || expired) {
        req.abort();
        throw VideoError.cancelled;
      }
      req.followRedirects = false;
      req.headers.set('Accept', 'application/json');
      final response = await req.close();
      if (response.statusCode != 200) {
        await response.listen(null).cancel();
        throw response.statusCode == 404 ? VideoError.removed : VideoError.offline;
      }
      final data = BytesBuilder(copy: false);
      await for (final block in response) {
        if (data.length + block.length > 1500000) throw VideoError.invalid;
        data.add(block);
      }
      return utf8.decode(data.takeBytes());
    }

    return get().timeout(
      const Duration(seconds: 8),
      onTimeout: () {
        expired = true;
        request?.abort();
        throw VideoError.offline;
      },
    );
  }

  static String _display(int total, String kind) => '$kind · 全$total集';

  static VideoPost? fromStore(VideoMap row) {
    final id = _text(row['seriesId']);
    final title = _text(row['title']);
    final total = _num(row['episodes']);
    final available = _num(row['available']);
    if (!_id.hasMatch(id) ||
        title.isEmpty ||
        title.length > 100 ||
        total < 1 ||
        available < 0 ||
        available > total ||
        total > 5000) {
      return null;
    }
    return VideoPost(
      service: 'short',
      id: id,
      aid: 0,
      title: title,
      author: VideoAuthor(0, _display(total, '红果短剧')),
      cover: image(_text(row['pic'])),
      published: _num(row['pubdate']),
      episodeCount: total,
      available: available,
    );
  }

  static Map<String, _CommunityDrama> _decode(String raw) {
    if (raw.length > 2097152) throw VideoError.invalid;
    final doc = _map(jsonDecode(raw));
    if (doc['source'] != 'wmefanit/hongguo-data' || doc['version'] != 1 || doc['entries'] is! List) {
      throw VideoError.invalid;
    }
    final found = <String, _CommunityDrama>{};
    for (final x in _rows(doc['entries']).take(3500)) {
      final kind = _text(x['kind']);
      final total = _num(x['eps']);
      final date = DateTime.tryParse(_text(x['new_at']));
      final art = image(_text(x['cover']));
      final title = _text(x['title']);
      final id = _text(x['id']);
      if (!_id.hasMatch(id) ||
          date == null ||
          date.year < 2010 ||
          date.year > 2100 ||
          total < 2 ||
          total > 500 ||
          title.isEmpty ||
          title.length > 88 ||
          title.contains(RegExp(r'[\x00-\x1F<>]')) ||
          art.isEmpty ||
          !const {'ai', 'comic', 'short'}.contains(kind)) {
        continue;
      }
      final refs = <int, int>{};
      for (final v in _map(x['refs']).entries) {
        final source = int.tryParse(v.key);
        final remote = v.value;
        if (source != null &&
            source >= 0 &&
            source < stations.length &&
            (source == 0) == (kind != 'ai') &&
            remote is int &&
            remote > 0 &&
            remote < 1000000000000) {
          refs[source] = remote;
        }
      }
      if (refs.isEmpty || found.containsKey(id)) continue;
      final label = switch (kind) {
        'ai' => 'AI 漫剧',
        'comic' => '漫剧',
        _ => '短剧',
      };
      found[id] = (
        post: VideoPost(
          service: 'short',
          id: id,
          title: title,
          aid: 0,
          cover: art,
          author: VideoAuthor(0, _display(total, label)),
          published: date.millisecondsSinceEpoch ~/ 1000,
          episodeCount: total,
        ),
        kind: kind,
        refs: refs,
      );
    }
    if (found.isEmpty) throw VideoError.invalid;
    return found;
  }

  Future<Map<String, _CommunityDrama>> _open() async {
    if (_closed) throw VideoError.cancelled;
    try {
      final raw = await (_catalog?.call() ?? rootBundle.loadString(asset));
      if (_closed) throw VideoError.cancelled;
      final data = _catalog == null ? await compute(_decode, raw) : _decode(raw);
      if (_closed) throw VideoError.cancelled;
      return _known = data;
    } on FormatException {
      throw VideoError.invalid;
    } finally {
      _loading = null;
    }
  }

  Future<Map<String, _CommunityDrama>> _records() {
    if (_closed) throw VideoError.cancelled;
    final cached = _known;
    if (cached != null) return Future.value(cached);
    return _loading ??= _open();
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
    if (account != null) throw VideoError.mismatch;
    final offset = cursor.isEmpty ? 0 : int.tryParse(cursor);
    if (offset == null || offset < 0 || offset > 3500) throw VideoError.invalid;
    final catalog = await _records();
    if (_closed) throw VideoError.cancelled;
    final q = query.trim();
    final items = <VideoPost>[];
    for (final row in catalog.values) {
      final include = switch (lane) {
        VideoLane.featured => row.kind == 'ai',
        VideoLane.popular => true,
        VideoLane.comics => row.kind == 'comic',
        VideoLane.liveDrama => row.kind == 'short',
        VideoLane.search => q.isNotEmpty && AiShorts.matches(row.post, q),
        _ => throw VideoError.unsupported,
      };
      if (include) items.add(row.post);
    }
    if (lane == VideoLane.search) {
      items.sort(
        (a, b) =>
            a.title == q && b.title != q
                ? -1
                : b.title == q && a.title != q
                ? 1
                : b.published.compareTo(a.published),
      );
    }
    final batch = items.skip(offset).take(36).toList();
    final next = offset + batch.length;
    return VideoBatch(batch, next: next < items.length ? '$next' : '');
  });

  bool _enabledAt(int site) => !_closed && _enabled().contains(stations[site]);
  Future<Set<String>> candidates(VideoPost post) async {
    final item = (await _records())[post.id];
    if (_closed) throw VideoError.cancelled;
    if (item == null || item.post.title != post.title || item.post.episodeCount != post.episodeCount) return {};
    return {for (final site in item.refs.keys) stations[site]};
  }

  Future<bool> canStart(VideoPost post) async {
    final item = (await _records())[post.id];
    if (_closed) throw VideoError.cancelled;
    return item == null || item.refs.keys.any(_enabledAt);
  }

  static String _key(String title) => title
      .replaceAll(RegExp(r'\s+(?:AI漫剧|漫剧|短剧)$'), '')
      .replaceAll(RegExp(r'\s+'), '')
      .replaceAll('！', '!')
      .replaceAll('？', '?')
      .replaceAll('：', ':')
      .replaceAll('，', ',')
      .replaceAll('（', '(')
      .replaceAll('）', ')');

  static bool _playable(String value, int site) {
    final uri = Uri.tryParse(value);
    return uri != null &&
        value.length <= 2048 &&
        uri.scheme == 'https' &&
        !uri.hasPort &&
        !uri.hasFragment &&
        uri.userInfo.isEmpty &&
        uri.authority == uri.host &&
        (uri.host == _cdn[site] || uri.host.endsWith('.${_cdn[site]}')) &&
        RegExp(r'\.(?:m3u8|mp4)$', caseSensitive: false).hasMatch(uri.path);
  }

  Future<_Cut?> _lookup(_CommunityDrama entry, int site) async {
    final id = entry.refs[site]!;
    final post = entry.post;
    final uri = Uri.parse(stations[site]).replace(queryParameters: {'ac': 'detail', 'ids': '$id'});
    final raw = await _page(uri);
    if (!_enabledAt(site)) throw VideoError.cancelled;
    final doc = _map(jsonDecode(raw));
    final rows = _rows(doc['list']).where((r) => _num(r['vod_id']) == id);
    if (_num(doc['code']) != 1 || rows.length != 1) return null;
    final row = rows.single;
    if (_key(_text(row['vod_name'])) != _key(post.title) ||
        _num(row['vod_year']) != DateTime.fromMillisecondsSinceEpoch(post.published * 1000).year ||
        _text(row['type_name']) != (site == 0 ? '爽文短剧' : 'AI漫剧') ||
        _num(row['type_id']) != const [46, 50, 53][site] ||
        _num(row['vod_points']) > 0 ||
        _num(row['vod_points_play']) > 0) {
      return null;
    }
    final remarks = _text(row['vod_remarks']);
    final count = RegExp(r'^全(\d+)集[（(]合全集[）)]$').firstMatch(remarks);
    if (count != null && int.tryParse(count[1]!) != post.episodeCount) return null;
    final whole = count != null || const {'全集', '全集完结', '全剧完结'}.contains(remarks);
    final entries = <String>{};
    List<List<String>>? numbered;
    if (row['vod_play_url'] is! String) return null;
    for (final group in (row['vod_play_url'] as String).split(r'$$$').take(12)) {
      final segments = group.split('#').where((s) => s.isNotEmpty).toList();
      if (segments.length != 1 && segments.length != post.episodeCount) continue;
      final urls = <String>{};
      for (final (i, segment) in segments.indexed) {
        final split = segment.indexOf(r'$');
        if (split < 1) break;
        final title = segment.substring(0, split).trim();
        final address = segment.substring(split + 1).trim();
        if (!_playable(address, site)) break;
        if (segments.length == 1) {
          if (whole && const {'合全集', '全集', '全集完结', '全剧完结'}.contains(title)) entries.add(address);
          break;
        }
        final part = RegExp(r'^(?:第)?0*(\d+)(?:集|话)?(?:完结)?$').firstMatch(title);
        if (part == null || int.tryParse(part[1]!) != i + 1 || !urls.add(address)) break;
      }
      if (urls.length == post.episodeCount) {
        numbered ??= List.generate(urls.length, (_) => <String>[]);
        for (final (i, u) in urls.indexed) {
          if (!numbered[i].contains(u)) numbered[i].add(u);
        }
      }
    }
    if (numbered != null) return (station: site, combined: false, slots: numbered);
    return entries.isEmpty ? null : (station: site, combined: true, slots: [entries.toList()]);
  }

  @override
  Future<VideoPost> detail(VideoPost post, VideoSession? account) => _observed('detail', () async {
    if (account != null || post.service != 'short') throw VideoError.mismatch;
    final item = (await _records())[post.id];
    if (item == null || item.post.title != post.title || item.post.episodeCount != post.episodeCount) {
      throw VideoError.removed;
    }
    final sites = item.refs.keys.where(_enabledAt).toList();
    if (sites.isEmpty) throw VideoError.shortSource;
    bool offline = false;
    final cuts = <_Cut>[];
    final gate = Completer<void>();
    var left = sites.length;
    for (final site in sites) {
      unawaited(() async {
        try {
          final cut = await _lookup(item, site);
          if (cut != null && !gate.isCompleted && _enabledAt(site)) {
            cuts.add(cut);
            if (cuts.length == 1) {
              Future<void>.delayed(const Duration(milliseconds: 450), () {
                if (!gate.isCompleted) gate.complete();
              });
            }
          }
        } on Object {
          offline = true;
        } finally {
          if (--left == 0 && !gate.isCompleted) gate.complete();
        }
      }());
    }
    await gate.future;
    if (_closed) throw VideoError.cancelled;
    cuts.removeWhere((c) => !_enabledAt(c.station));
    if (cuts.isEmpty) throw offline ? VideoError.offline : VideoError.shortMissing;
    final combined = cuts.every((c) => c.combined);
    final count = combined ? 1 : post.episodeCount;
    final parts = <VideoPart>[];
    for (var i = 0; i < count; i++) {
      final part = VideoPart(combined ? combinedId : i + 1, combined ? '全集版' : '第${i + 1}集', 0);
      _grants[part] = (
        id: post.id,
        streams: {
          for (final c in cuts)
            if (c.combined == combined) c.station: c.slots[i],
        },
      );
      parts.add(part);
    }
    return VideoPost(
      service: service,
      id: post.id,
      aid: 0,
      title: post.title,
      author: item.post.author,
      cover: item.post.cover,
      episodeCount: post.episodeCount,
      available: count,
      parts: List.unmodifiable(parts),
      published: item.post.published,
    );
  });

  @override
  Future<VideoStream> resolve(VideoPost post, VideoPart part, VideoSession? account, int quality) =>
      _observed('resolve', () async {
        if (_closed) throw VideoError.cancelled;
        final grant = _grants[part];
        if (account != null ||
            post.service != service ||
            grant == null ||
            grant.id != post.id ||
            !post.parts.contains(part)) {
          throw VideoError.mismatch;
        }
        final urls = {
          for (final e in grant.streams.entries)
            if (_enabledAt(e.key)) ...e.value,
        };
        if (urls.isEmpty) throw VideoError.shortSource;
        return VideoStream(urls.toList(), 80, const {80: '自动'}, headers);
      });
  @override
  Future<VideoQr> login() async => throw VideoError.unsupported;
  @override
  Future<VideoSession?> poll(VideoQr code) async => throw VideoError.unsupported;
  @override
  Future<VideoSession> verify(VideoSession session) async => throw VideoError.unsupported;
  @override
  Future<void> later(VideoSession account, VideoPost post, bool add) async => throw VideoError.unsupported;
  @override
  Future<void> save(VideoSession account, VideoPost post, bool add) async => throw VideoError.unsupported;
  @override
  Future<void> history(VideoSession account, VideoMark mark) async => throw VideoError.unsupported;
}
