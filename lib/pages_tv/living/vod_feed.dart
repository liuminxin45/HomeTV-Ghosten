part of 'vod_library.dart';

const _asset = 'assets/living/cinema.json';
const _limit = 2 * 1024 * 1024;

String _encodeSources(List<VodSource> list) {
  final text = jsonEncode(_stationViews(list));
  if (utf8.encode(text).length > 3 * 1024 * 1024) throw const FormatException('点播片单过大，请先移除不需要的内容源。');
  return text;
}

List<VodSource> _decodeSources(String raw) =>
    (jsonDecode(raw) as List<dynamic>).cast<Map<String, dynamic>>().map(VodSource.fromJson).toList();

/// Encrypted separately per member. IDs are local to each subscription.
class VodSource {
  VodSource._(
    this.id,
    this.address,
    this.name,
    this.titles,
    this.pages,
    this.pageCount, {
    this.cms = false,
    this.searchable = true,
    this.searchOnly = false,
  });

  factory VodSource.fromJson(Map<String, dynamic> map) =>
      VodSource._(
          map['id'] as String,
          map['address'] as String,
          map['name'] as String,
          (map['titles'] as List<dynamic>).cast<Map<String, dynamic>>().map(VodTitle.fromJson).toList(),
          map['pages'] as int,
          map['pageCount'] as int,
          cms: map['cms'] as bool? ?? _isCms(Uri.parse(map['address'] as String)),
          searchable: map['searchable'] as bool? ?? true,
          searchOnly: map['searchOnly'] == true,
        )
        ..followed.addAll((map['followed'] as List<dynamic>? ?? const []).cast<String>())
        ..detailCursor = map['detailCursor'] as int? ?? 0
        ..checkedAt = map['checkedAt'] as int? ?? 0
        ..stale = map['stale'] == true
        ..retained.addAll((map['retained'] as List<dynamic>? ?? const []).cast<String>())
        ..labelRoutes();

  void labelRoutes([String? label]) {
    final station = label ?? name;
    for (final title in titles) {
      for (final e in title.episodes) {
        for (final (i, route) in e.routes.indexed) {
          if (route.sourceId.isNotEmpty && (route.sourceId != id || route.sourceName == station)) continue;
          e.routes[i] = VodRoute(route.name, route.url, sourceId: id, sourceName: station);
        }
      }
    }
  }

  final String id;
  final String address;
  final String name;
  final List<VodTitle> titles;
  final int pages;
  final int pageCount;
  final bool cms;
  final bool searchable;
  final bool searchOnly;
  bool get bundled => address == _asset;
  bool get hasNext => pages < pageCount && pages < 10;
  String get origin => bundled ? '内置片单' : Uri.parse(address).host;
  Map<String, Object> toJson() => {
    'id': id,
    'address': address,
    'name': name,
    'titles': titles,
    'pages': pages,
    'pageCount': pageCount,
    'cms': cms,
    'searchable': searchable,
    if (searchOnly) 'searchOnly': true,
    if (followed.isNotEmpty) 'followed': followed.toList(),
    if (detailCursor > 0) 'detailCursor': detailCursor,
    if (checkedAt > 0) 'checkedAt': checkedAt,
    if (stale) 'stale': true,
    if (retained.isNotEmpty) 'retained': retained.toList(),
  };
  static Future<VodSource> cinema() async => parse(await rootBundle.loadString(_asset), address: _asset, id: 'cinema');

  static Future<VodSource> subscribe(String address) async {
    final random = Random.secure();
    return _fetch(parseVodSourceAddress(address), base64Url.encode(List.generate(12, (_) => random.nextInt(256))), 1);
  }

  Future<VodSource> refresh({bool more = false, VodBoxReader? read}) async {
    final updated =
        bundled
            ? await cinema()
            : await _fetch(address, id, pages + (more && hasNext ? 1 : 0), original: this, read: read);
    updated.labelRoutes();
    updated.restore(this);
    updated.checkedAt = updated.stale ? checkedAt : DateTime.now().millisecondsSinceEpoch;
    return updated;
  }

  void restore(VodSource old) {
    if (id != old.id || address != old.address) return;
    final previous = {for (final title in old.titles) title.id: title};
    for (final title in titles) {
      final original = previous[title.id];
      if (original == null) continue;
      _restoreTitle(title, original);
    }
    // CMS home pages rotate. A saved result may have come from page 200
    // or from a keyword lookup and never appear in the first ten pages.
    final current = titles.map((t) => t.id).toSet();
    for (final t in old.titles) {
      if ((t.favorite || t.updatedAt > 0 || old.retained.contains(t.id) || old.followed.contains(t.id)) &&
          !current.contains(t.id)) {
        titles.add(t);
      }
    }
    retained.addAll(old.retained);
    followed.addAll(old.followed);
  }

  final retained = <String>{};
  final followed = <String>{};
  int detailCursor = 0;
  int checkedAt = 0;
  bool stale = false;

  static Future<VodSource> _fetch(
    String address,
    String id,
    int requested, {
    VodSource? original,
    VodBoxReader? read,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 7);
    try {
      final endpoint = Uri.parse(parseVodSourceAddress(address));
      final cms = original?.cms ?? _isCms(endpoint);
      Future<String> fetch(Uri uri) =>
          (read == null ? _readPage(client, uri) : read(uri)).timeout(const Duration(seconds: 12));
      final items = <String, VodTitle>{};
      var pages = 0;
      var count = 1;
      var label = '';
      while (!(original?.searchOnly ?? false) && pages < min(count, requested)) {
        final page = pages + 1;
        final uri = cms || page > 1 ? _cmsUri(endpoint, {'ac': 'detail', 'pg': '$page'}) : endpoint;
        final text = await fetch(uri);
        final result = await _feedPage(text, address, id, page, cms: cms, read: fetch);
        for (final title in result.titles) {
          items[title.id] = title;
        }
        if (items.length > 1000) throw const FormatException('单个内容源最多可载入 1000 部作品。');
        label = result.name;
        count = result.pageCount;
        pages = page;
      }
      var cursor = original?.detailCursor ?? 0;
      var partial = false;
      if (cms && original != null) {
        final missing =
            original.titles
                .where(
                  (t) =>
                      (t.favorite || original.followed.contains(t.id)) &&
                      t.id.startsWith('$id:') &&
                      !items.containsKey(t.id),
                )
                .map((t) => t.id.substring(id.length + 1))
                .toSet()
                .toList()
              ..sort();
        if (missing.isNotEmpty) {
          final ids = [for (var i = 0; i < min(24, missing.length); i++) missing[(cursor + i) % missing.length]];
          cursor = (cursor + ids.length) % missing.length;
          try {
            final more = await _details(endpoint, id, ids, fetch);
            partial = more.length < ids.length;
            for (final t in more) {
              items[t.id] = t;
            }
          } on Exception {
            partial = true;
            // Keep the last known episodes if only the details endpoint failed.
          }
        }
      }
      return VodSource._(
          id,
          address,
          original?.name ?? label,
          items.values.toList(),
          pages,
          (original?.searchOnly ?? false) ? 0 : count,
          cms: cms,
          searchable: original?.searchable ?? true,
          searchOnly: original?.searchOnly ?? false,
        )
        ..detailCursor = cursor
        ..stale = partial
        ..labelRoutes();
    } on FormatException {
      rethrow;
    } on Exception {
      throw const FormatException('无法读取内容源，请检查网络和订阅地址。');
    } finally {
      client.close(force: true);
    }
  }

  static Future<String> _readPage(HttpClient client, Uri uri) async {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final response = await request.close();
    if (response.statusCode != 200) throw const FormatException('内容源未返回片单，请使用可直接访问的 HTTPS 地址。');
    final bytes = BytesBuilder(copy: false);
    await for (final part in response) {
      if (bytes.length + part.length > _limit) throw const FormatException('每页片单请控制在 2 MB 以内。');
      bytes.add(part);
    }
    try {
      return utf8.decode(bytes.takeBytes());
    } on FormatException {
      throw const FormatException('请提供 UTF-8 编码的 JSON 片单。');
    }
  }

  static VodSource parse(String input, {required String address, required String id, int page = 1}) {
    const invalid = FormatException('片单格式不支持，请使用 JSON 片单或含播放地址的点播详情接口。');
    Object? data;
    try {
      data = jsonDecode(normalizeOpenFeed(input, address));
    } on FormatException {
      throw invalid;
    }
    if (data is! Map<String, dynamic>) throw invalid;
    return _parseData(data, address: address, id: id, page: page, cms: _isCms(Uri.parse(address)));
  }

  static VodSource _parseData(
    Map<String, dynamic> data, {
    required String address,
    required String id,
    required int page,
    required bool cms,
    bool allowEmpty = false,
  }) {
    final native = data['titles'] != null;
    final rows = native ? data['titles'] : data['list'];
    if (rows is! List<dynamic>) throw const FormatException('片单需要包含影片列表。');
    if (rows.length > 1000) throw const FormatException('单个内容源最多可载入 1000 部作品。');
    final name = _field(data['name'], 32);
    final records = <VodTitle>[];
    final ids = <String>{};
    for (final item in rows.whereType<Map<String, dynamic>>()) {
      final rawId = _field(native ? item['id'] : item['vod_id'], 120);
      final title = _field(native ? item['name'] : item['vod_name'], 100);
      if (rawId.isEmpty || title.isEmpty) continue;
      final episodes = native ? _direct(item) : _cms(item);
      if (episodes.isEmpty) continue;
      if (!ids.add(rawId)) throw const FormatException('内容源中存在重复的影片编号。');
      final image = native ? item['poster'] : item['vod_pic'];
      final local =
          address == _asset &&
          image is String &&
          RegExp(r'^assets/living/[a-z0-9_-]+\.(png|jpg|webp)$').hasMatch(image);
      final description =
          _field(native ? item['description'] : item['vod_content'], 4096).replaceAll(RegExp('<[^>]+>'), ' ').trim();
      final rating = _field(native ? item['rating'] : item['vod_score'], 12);
      final score = double.tryParse(rating) ?? 0;
      final info = <String, String>{};
      void fact(String key, Object? value, [int size = 120]) {
        final text =
            _field(
              value is List<dynamic> ? value.take(16).join('、') : value,
              size,
            ).replaceAll(RegExp('<[^>]*>'), '').trim();
        if (text.isNotEmpty && !const ['未知', '暂无', '无', 'null'].contains(text)) info[key] = text;
      }

      void names(String key, Object? raw) {
        final parts =
            raw is List
                ? raw.whereType<String>()
                : raw is String
                ? raw.split(RegExp(r'[,，、/／|;；]'))
                : const <String>[];
        final cleaned =
            parts
                .take(160)
                .where((n) => n.length <= 54)
                .map((n) => n.trim())
                .where((n) => n.isNotEmpty && !const ['无', '未知', '暂无', 'null'].contains(n))
                .toSet();
        if (cleaned.isNotEmpty) fact(key, cleaned.join('、'), 9000);
      }

      names('actors', native ? item['actors'] : item['vod_actor']);
      names('director', native ? item['director'] : item['vod_director']);
      fact('region', native ? item['region'] : item['vod_area'], 24);
      fact('language', native ? item['language'] : item['vod_lang'], 24);
      fact('genres', native ? item['genres'] : item['vod_class'], 64);
      if (_https(native ? item['backdrop'] : item['vod_pic_slide']) case final url?) info['backdrop'] = url;
      if (native && item['completed'] == true || !native && '${item['vod_isend']}' == '1') info['completed'] = '1';
      if (native) {
        // Rankings require an explicit time period and region in the feed.
        final rank = int.tryParse(_field(item['rank'], 5)) ?? 0;
        final period = DateTime.tryParse(_field(item['rankDate'], 32));
        if (rank > 0 && rank <= 100 && period != null) {
          fact('rankSource', item['rankSource'], 32);
          fact('rankRegion', item['rankRegion'], 24);
          if (info.containsKey('rankSource') && info.containsKey('rankRegion')) {
            info['rank'] = '$rank';
            info['rankDate'] = period.toIso8601String();
          }
        }
        final eps = item['episodes'];
        if (eps is List<dynamic>) {
          for (final e in eps.whereType<Map<String, dynamic>>()) {
            final number = episodeNumber(_field(e['name'], 80));
            if (number == null) continue;
            final tag = '${number.season}.${number.number}';
            fact('episode.$tag', e['title'], 48);
            fact('summary.$tag', e['description']);
          }
        }
      }
      if (info.isNotEmpty) info['fetched'] = '${DateTime.now().millisecondsSinceEpoch}';
      records.add(
        VodTitle(
          title,
          episodes,
          id: '$id:$rawId',
          aliases: _readAliases(native ? item['aliases'] : item['vod_sub'], title),
          origins: {id: '$id:$rawId'},
          poster: local ? image : _https(image),
          category: _field(native ? item['category'] : item['type_name'], 20),
          year: _releaseYear(_field(native ? item['year'] : item['vod_year'], 10)),
          rating: score > 0 && score <= 10 ? rating : '',
          description: description,
          info: info,
        ),
      );
    }
    if (records.isEmpty && !allowEmpty) throw const FormatException('未找到可播放的影片，请检查编号、片名和 HTTPS 播放直链。');
    final count = native ? 1 : int.tryParse(_field(data['pagecount'], 8)) ?? 1;
    return VodSource._(
      id,
      address,
      name.isEmpty ? Uri.parse(address).host : name,
      records,
      page,
      max(1, count),
      cms: cms && !native,
    )..labelRoutes();
  }

  static List<String> _readAliases(Object? value, String name) {
    final parts = value is List<dynamic> ? value : _field(value, 1000).split(RegExp(r'[,，、/／|；;]'));
    return parts
        .map((s) => _field(s, 100).replaceAll(RegExp('<[^>]*>'), '').trim())
        .where((s) => s.isNotEmpty && s != name)
        .toSet()
        .take(24)
        .toList();
  }

  static List<VodEpisode> _direct(Map<String, dynamic> data) {
    final rows = data['episodes'] ?? [data];
    if (rows is! List<dynamic> || rows.length > 500) return [];
    final parts = <VodEpisode>[];
    final labels = <String>{};
    for (final episode in rows.whereType<Map<String, dynamic>>()) {
      final url = _https(episode['url']);
      if (url == null) continue;
      final label = _field(episode['name'], 80);
      final name =
          data['episodes'] == null
              ? '正片'
              : label.isEmpty
              ? '第 ${parts.length + 1} 集'
              : label;
      if (!labels.add(name)) throw const FormatException('同一部剧集的集名不能重复。');
      final options = episode['alternatives'];
      final routes = <VodRoute>[];
      if (options is List<dynamic>) {
        final urls = {url};
        for (final option in options.whereType<Map<String, dynamic>>()) {
          final extra = _https(option['url']);
          if (extra == null || !urls.add(extra)) continue;
          final route = _field(option['name'], 24);
          routes.add(VodRoute(route.isEmpty ? '线路 ${routes.length + 2}' : route, extra));
        }
      }
      parts.add(VodEpisode(name, url, alternatives: routes, subtitle: _https(episode['subtitle'])));
    }
    return parts;
  }

  static List<VodEpisode> _cms(Map<String, dynamic> data) {
    final field = data['vod_play_url'];
    if (field is! String || field.length > 262144) return [];
    final lines = field.split(r'$$$');
    final names = _field(data['vod_play_from'], 512).split(r'$$$');
    final mapped = <String, List<VodRoute>>{};
    final labels = <String, String>{};
    final seen = <String, Set<String>>{};
    // Dual providers commonly put an HTML player ahead of the HLS route.
    // Prefer direct streams without excluding extensionless media endpoints.
    final streams = <String>{};
    for (final (i, line) in lines.indexed) {
      final name = i < names.length && names[i].isNotEmpty ? _field(names[i], 24) : '线路 ${i + 1}';
      for (final (j, raw) in line.split('#').take(500).indexed) {
        final split = raw.indexOf(r'$');
        final url = _https(raw.substring(split + 1).trim());
        if (url == null) continue;
        final key = split <= 0 ? '第 ${j + 1} 集' : _field(raw.substring(0, split), 80);
        final label = labels.putIfAbsent(_episodeKey(key), () => key);
        final routes = mapped.putIfAbsent(label, () => []);
        final path = Uri.parse(url).path.toLowerCase();
        if (path.endsWith('.m3u8') || path.endsWith('.mp4') || name.toLowerCase().contains('m3u8')) {
          streams.add(url);
        }
        if (seen.putIfAbsent(label, () => <String>{}).add(url)) routes.add(VodRoute(name, url));
      }
    }
    for (final routes in mapped.values) {
      if (routes.length < 2) continue;
      // Some TVBox feeds pair a web player with its direct HLS playlist.
      // Do not offer the HTML player as a failover route for the same stream.
      final urls = routes.map((r) => r.url).toSet();
      routes.removeWhere((r) => !streams.contains(r.url) && urls.contains('${r.url}/index.m3u8'));
      if (streams.contains(routes.first.url)) continue;
      final direct = routes.indexWhere((r) => streams.contains(r.url));
      if (direct > 0) routes.insert(0, routes.removeAt(direct));
    }
    return [
      for (final entry in mapped.entries.take(500))
        VodEpisode(
          entry.key,
          entry.value.first.url,
          primary: entry.value.first.name,
          alternatives: entry.value.skip(1).toList(),
        ),
    ];
  }
}

// Some CMS year fields contain the full premiere date or just YYYY-M.
String _releaseYear(String value) {
  final parts = RegExp(r'^(\d{4})-(\d{1,2})(?:-(\d{1,2}))?$').firstMatch(value);
  if (parts == null) return value;
  final month = int.parse(parts[2]!);
  final day = int.parse(parts[3] ?? '1');
  final date = DateTime.utc(int.parse(parts[1]!), month, day);
  return date.month == month && date.day == day ? parts[1]! : value;
}

String _field(Object? value, int length) {
  if (value is! String && value is! num) return '';
  final text = value.toString().replaceAll(RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]'), ' ').trim();
  return text.length <= length ? text : String.fromCharCodes(text.runes.take(length));
}

String? _https(Object? value) {
  if (value is! String || value.length > 8192 || value.contains(RegExp(r'[\s\\\x00-\x1f]'))) return null;
  final uri = Uri.tryParse(value);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty || uri.userInfo.isNotEmpty || uri.hasFragment) {
    return null;
  }
  if (uri.host == 'localhost' ||
      uri.host.endsWith('.local') ||
      !uri.host.contains('.') ||
      InternetAddress.tryParse(uri.host) != null ||
      !RegExp(r'^[a-z0-9.-]+\.[a-z]{2,}$').hasMatch(uri.host)) {
    return null;
  }
  return uri.toString();
}

String parseVodSourceAddress(String value) {
  final url = _https(value.trim());
  if (url == null || url.length > 2048) throw const FormatException('请填写公开的 HTTPS 片单或点播接口地址。');
  final uri = Uri.parse(url);
  for (final key in uri.queryParameters.keys) {
    if (RegExp('token|secret|pass|key|auth|credential|cookie|sign', caseSensitive: false).hasMatch(key)) {
      throw const FormatException('请使用不含账号或私密令牌的公开链接。');
    }
  }
  return url;
}
