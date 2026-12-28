part of 'watch_hub.dart';

// A discovery record has an identity and artwork, never a placeholder episode.
String? exploreIntent(String input) {
  final s = input.replaceAll(RegExp(r'[\s，,。！!]'), '');
  if (RegExp(
    r'^(?:(?:帮我|请)(?:把)?)?(?:(?:把)?(?:这部电影|这部影片|这部剧|这部|这个|它))?(?:我想看|想看|加入想看(?:片单)?|加到想看(?:里|里面)?|找到了提醒我)$',
  ).hasMatch(s)) {
    return 'want';
  }
  if (RegExp(r'^(?:帮我)?把(?:这部电影|这部|这部剧|这个|它)准备好(?:晚上(?:我)?(?:要)?看)?$').hasMatch(s)) return 'night';
  if (RegExp(r'^(?:打开|查看|看看)(?:我的|我上次的)?想看(?:片单|列表)?$').hasMatch(s)) return 'mine';
  if (RegExp(r'^(?:我上次让你找的(?:电影|影片)|想看的(?:电影|影片))准备好了吗[?？]?$').hasMatch(s)) return 'mine';
  if (RegExp(r'^(?:打开|进入|看看)(?:全部)?探索(?:页)?$').hasMatch(s)) return '探索';
  final match = RegExp(
    r'^(?:请|帮我)?(?:找|看看|推荐|探索)(?:几部|一些)?(?:最近)?(?:的)?(?:高分|好看的)?(短片|纪录片|动画|综艺|世界电影|华语口碑|剧集)$',
  ).firstMatch(s);
  return match?.group(1);
}

class DiscoverTitle {
  factory DiscoverTitle(Data data) {
    final id = data['id'] as String, title = data['title'] as String;
    final corrected = originalYear(id, title, data['year'].toString());
    final record = {...data, 'year': int.parse(corrected)};
    // A verified regional release can carry the original year but still have
    // a stale local date in an old member snapshot. Discard only that date.
    final stamp = data['premiere'];
    if (stamp is String && stamp.length == 10) {
      final year = stamp.substring(0, 4);
      if (year != corrected &&
          originalYear(id, title, year) == corrected &&
          (DateTime.tryParse(stamp)?.toIso8601String().startsWith(stamp) ?? false)) {
        record.remove('premiere');
      }
    }
    return DiscoverTitle._(record);
  }
  DiscoverTitle._(this.record)
    : id = record['id'] as String,
      title = record['title'] as String,
      year = record['year'] as int,
      series = record['kind'] == 'series';
  final Data record;
  final String id, title;
  final int year;
  final bool series;
  bool get open => id == 'commons.moon1902';
  String get genre => text('genre', series ? '剧集' : '电影');
  String text(String key, [String fallback = '']) {
    final v = record[key];
    return v is String && v.trim().isNotEmpty ? v.trim() : fallback;
  }

  static String art(String v) {
    if (RegExp(r'^assets/living/[\w.-]+\.(?:jpg|webp|png)$').hasMatch(v)) return v;
    final u = Uri.tryParse(v);
    if (u == null ||
        u.scheme != 'https' ||
        u.hasPort ||
        u.userInfo.isNotEmpty ||
        u.hasQuery ||
        u.hasFragment ||
        !RegExp(
          r'^(?:static\.tvmaze\.com|image\.tmdb\.org|(?:p\d*|p\.ssl|hao\d+)\.qhimg\.com|pic\d+\.iqiyipic\.com|puui\.qpic\.cn|[a-z\d]+\.mgtv\.com)$',
        ).hasMatch(u.host)) {
      return '';
    }
    return v;
  }

  List<String> get names =>
      record['cast'] is List
          ? (record['cast'] as List)
              .whereType<String>()
              .where((n) => n.trim().isNotEmpty && n.length <= 54)
              .toSet()
              .take(160)
              .toList()
          : [];
  String _credit(String field, String n) {
    final obj = record[field];
    final value = obj is Data ? obj[n] : null;
    return value is String ? value : '';
  }

  String role(String n) => _credit('roles', n);
  String face(String n) => art(_credit('faces', n));
  late final DateTime? firstDay = DateTime.tryParse(text('premiere'));
  late final String hero = art(text('hero'));
  late final String landscape = art(text('landscape'));
  late final String poster = art(text('poster'));
  late final String preview = art(text('preview'));
  String get label => [if (text('label').isNotEmpty) text('label'), text('score')].join(' ').trim();
  static final _han = RegExp(r'[\u3400-\u9fff]');
  bool get localized => _han.hasMatch(title) && _han.hasMatch(text('text'));
  late final String nameKey = catalogWorkTitle(title).toLowerCase();
  late final String identity = '$nameKey|$year|$series';
  late final double? rating = DiscoverRanking.rating(this);
  bool aliases(DiscoverTitle other) {
    if (year != other.year || series != other.series) return false;
    if (identity == other.identity) return true;
    final original = text('original').toLowerCase();
    final first = other.text('original').toLowerCase();
    return original.isNotEmpty && (original == other.title.toLowerCase() || original == first) ||
        first.isNotEmpty && first == title.toLowerCase();
  }

  late final Work tile = Work.discovery(id, title, text('original'), year, genre, text('text'), poster, hero);
  static DiscoverTitle? parse(dynamic data) {
    if (data is! Data ||
        data['year'] is! int ||
        data['title'] is! String ||
        data['id'] is! String ||
        !const ['film', 'series'].contains(data['kind'])) {
      return null;
    }
    if ((data['year'] as int) < 1880 || (data['year'] as int) > 2100) return null;
    final m = DiscoverTitle(data);
    return m.title.length <= 80 &&
            m.title.isNotEmpty &&
            m.year >= 1880 &&
            m.year <= 2100 &&
            RegExp(r'^[A-Za-z0-9._-]{2,95}$').hasMatch(m.id) &&
            m.poster.isNotEmpty
        ? m
        : null;
  }

  static final moon = DiscoverTitle({
    'id': 'commons.moon1902',
    'title': '月球旅行记',
    'original': 'Le Voyage dans la Lune',
    'year': 1902,
    'poster': 'assets/living/moon-face.jpg',
    'hero': 'assets/living/moon-scene.jpg',
    'text': '一群天文学家乘炮弹飞向月球。他们在月面看见地球升起，躲进长满巨型蘑菇的洞穴，又遇见了意想不到的居民。梅里爱把舞台魔术带进了电影。',
    'kind': 'film',
    'genre': '科幻 / 短片',
    'length': '14 分钟',
    'area': '法国',
    'director': '乔治·梅里爱',
    'cast': ['乔治·梅里爱', '布鲁埃特·贝尔农', '弗朗索瓦·拉勒芒'],
    'roles': {'乔治·梅里爱': '巴本富伊教授', '布鲁埃特·贝尔农': '月亮女神'},
  });
}

typedef ExploreRpc = Future<Data> Function(String path, Data? body);

final class Discovery extends ChangeNotifier {
  Discovery(this.hub, {this.rpc});
  final WatchHub hub;
  void Function({bool mine, String initial})? browse;
  LivingLibrary get lib => hub.lib;
  final ExploreRpc? rpc;
  final _records = <String, DiscoverTitle>{};
  final _wishes = <String, Data>{};
  final _skipped = <String>{};
  final _removing = <String, Data>{};
  final _binding = <String, Work>{};
  final _inFlight = <String>{};
  Future<void> _writing = Future.value();
  Timer? _timer;
  int _version = 0, _sync = 0, _last = 0;
  String _snapshotDay = '';
  DateTime? _shownDay;
  bool _lockedVault = false;
  Timer? _warmTimer;
  void _warmPublic(Data docs, int v) {
    if (const bool.fromEnvironment('FLUTTER_TEST') || !lib.networkSearch || !_valid(v)) return;
    final urls =
        (docs['items'] as List).whereType<Data>().map((r) => r['poster']).whereType<String>().take(100).toList();
    _warmTimer?.cancel();
    _warmTimer = Timer(const Duration(seconds: 2), () {
      bool valid() => _valid(v) && lib.networkSearch && hub._active(hub._epoch);
      if (valid()) unawaited(WeeklyArt.warm(urls, valid));
    });
  }

  final _feeds = TaskLanes();
  bool _running = false, _visible = false, _live = false;
  String _owner = '';
  int get now => DateTime.now().millisecondsSinceEpoch ~/ 1000;
  String get storeKey => 'discover34.${tag(_owner)}';
  bool _valid(int v) => _live && _version == v && !lib.kids && lib.member == _owner;
  bool get visible => _visible && _valid(_version);
  Iterable<DiscoverTitle> get catalog => visible ? _records.values.where((r) => !_skipped.contains(r.id)) : const [];
  Iterable<DiscoverTitle> get wishes =>
      visible ? _wishes.keys.map((k) => _records[k]).whereType<DiscoverTitle>() : const [];
  DiscoverTitle? find(Work? w) =>
      w != null && w.isDiscovery && visible ? _records[w.id.substring('discover:'.length)] : null;
  DiscoverTitle current(DiscoverTitle r) {
    final latest = _records[r.id];
    return visible && latest != null && latest.aliases(r) ? latest : r;
  }

  String status(DiscoverTitle r) => visible ? (_wishes[r.id]?['state'] as String? ?? '') : '';
  bool saved(DiscoverTitle r) => status(r).isNotEmpty;
  String message(DiscoverTitle r) => switch (status(r)) {
    'queued' => '等待家庭电脑',
    'finding' => '正在寻找，找到后提醒你',
    'checking' => '正在确认能否播放',
    'indexing' => '已保存，正在整理',
    'later' => '暂未找到，会继续寻找',
    'release' => '待上映',
    'unclear' => '需核对片名或版本',
    'space' => '网盘空间不足',
    'account' => '请检查夸克登录',
    'disabled' => '请检查联网与家庭助手授权',
    'ready' => '可以观看',
    _ => '',
  };
  bool get pending =>
      _wishes.values.any((j) => const ['queued', 'finding', 'checking', 'indexing'].contains(j['state']));
  void close() {
    _timer?.cancel();
    _warmTimer?.cancel();
    _shownDay = null;
    _lockedVault = false;
    _live = false;
    _visible = false;
    _version++;
    _running = false;
    _wishes.clear();
    _binding.clear();
    _records.clear();
    _skipped.clear();
    _removing.clear();
    _inFlight.clear();
    _sync = 0;
    _feeds.reset();
    _snapshotDay = '';
    _last = 0;
  }

  Future<void> load({bool start = true}) async {
    if (_live && _owner == lib.member) return;
    close();
    if (lib.kids) return;
    _owner = lib.member;
    _live = true;
    final v = _version;
    _records[DiscoverTitle.moon.id] = DiscoverTitle.moon;
    unawaited(prepareSelection());
    await _writing;
    if (!_valid(v)) return;
    try {
      final value = await _vault.invokeMethod<String>('read', storeKey);
      final raw = value == null ? <String, dynamic>{} : jsonDecode(value) as Data;
      if (!_valid(v)) return;
      for (final item in (raw['wishes'] as List? ?? const []).whereType<Data>()) {
        final r = DiscoverTitle.parse(item['card']);
        if (r != null && item['state'] is String) {
          _records[r.id] = r;
          _wishes[r.id] = item;
          if (item['state'] == 'ready') {
            item['recheck'] = true;
            item['state'] = 'checking';
          }
        }
      }
      for (final item in (raw['cancel'] as List? ?? const []).whereType<Data>()) {
        if (item['id'] is String) _removing[item['id'] as String] = item;
      }
      _skipped.addAll((raw['hidden'] as List? ?? const []).whereType<String>());
      _last = raw['last'] as int? ?? 0;
    } on MissingPluginException {
      if (!const bool.fromEnvironment('FLUTTER_TEST') && _valid(v)) _lockedVault = true;
    } on Object {
      if (_valid(v)) _lockedVault = true;
    }
    if (!_valid(v)) return;
    if (_lockedVault) {
      // A damaged private record cannot suppress the public catalogue or be
      // overwritten with a partial wish list.
      _wishes.clear();
      _removing.clear();
      _skipped.clear();
      _records.clear();
      _records[DiscoverTitle.moon.id] = DiscoverTitle.moon;
    }
    await _local(v);
    if (!_valid(v)) return;
    final measure = Trial.start('catalog', 'selection');
    try {
      final batch = _prepared ?? await _bundled();
      if (!_valid(v)) {
        measure.end(status: 'cancel');
        return;
      }
      _join(batch);
      measure.end(metrics: {'count': batch.length});
    } on Object catch (error) {
      measure.end(status: Trial.failure(error));
    }
    if (!_valid(v)) return;
    try {
      final cache = await _vault.invokeMethod<String>('read', 'explore.cache.${tag(_owner)}');
      if (!_valid(v)) return;
      if (cache != null) {
        final docs = jsonDecode(cache) as Data;
        if ((docs['v'] == 1 || !docs.containsKey('v')) && docs['items'] is List && _validDay(docs['day'])) {
          _merge(docs);
          _warmPublic(docs, v);
          _snapshotDay = docs['day'] as String? ?? '';
        }
      }
    } on Object {
      /* packaged data remains available */
    }
    if (!_valid(v)) return;
    _visible = true;
    _shownDay = catalogDay;
    notifyListeners();
    if (start) _schedule(1);
  }

  Future<void> _local(int v) async {
    final bySource = {
      for (final facts in releaseVisuals.values)
        if (facts['id'] != null) (facts['id'], facts['year'], facts['kind']): facts,
    };
    for (final kind in ['series', 'movies']) {
      try {
        final raw = await rootBundle.loadString('assets/living/public_$kind.json');
        if (!_valid(v)) return;
        for (final row in ((jsonDecode(raw) as Data)[kind] as List).whereType<Data>()) {
          final name = row['title'] as String;
          final medium = kind == 'series' ? 'series' : 'film';
          final year = row['year'].toString();
          final exact = bySource[(row['id']?.toString(), year, medium)];
          final named = releaseVisuals[catalogWorkTitle(name)] ?? releaseVisuals[name];
          final facts =
              exact ??
              (named != null &&
                      named['year'] == year &&
                      named['kind'] == medium &&
                      (named['id'] == null || named['id'] == row['id'])
                  ? named
                  : const <String, String>{});
          String image(String? ref) => seriesImages[ref] ?? ref ?? '';
          final poster = image(facts['poster'] ?? row['cover'] as String?);
          final hero = image(facts['hero'] ?? row['cdn_h_cover'] as String?);
          final data = DiscoverTitle.parse({
            'id': 'local.${row['id']}',
            'title': name,
            'kind': medium,
            'year': int.tryParse('${row['year']}'),
            'poster': poster,
            'hero': hero,
            'landscape': image(facts['landscape']),
            'original': row['original'],
            'text': facts['description'] ?? row['description'],
            'director': facts['director'],
            'score': facts['rating'],
            'label': facts['rating'] == null ? null : facts['ratingSource'],
            'genre': row['genre'],
            'length': row['seasonSizes'] is List ? '${(row['seasonSizes'] as List).length} 季' : null,
            'cast': (facts['actors'] ?? '').split(RegExp(r'\s*[/、,，]\s*')),
            'faces': {
              for (final e in facts.entries)
                if (e.key.startsWith('actor.')) e.key.substring(6): e.value,
            },
            'roles': {
              for (final e in facts.entries)
                if (e.key.startsWith('character.')) e.key.substring(10): e.value,
            },
          });
          if (data != null) _records[data.id] = data;
        }
      } on Object {
        /* source can be absent on the lab build */
      }
    }
  }

  static List<DiscoverTitle>? _prepared;
  static Future<void> prepareSelection() async {
    if (_prepared != null) return;
    try {
      _prepared = await _bundled();
    } on Object {
      // Load will use the independently packaged fallback collection.
    }
  }

  static Future<List<DiscoverTitle>>? _selection;
  static Future<List<DiscoverTitle>> _bundled() =>
      _selection ??= WeeklyArt.load().then((rows) async {
        if (const bool.fromEnvironment('FLUTTER_TEST')) return _parseSelection(rows);
        return compute(_parseSelection, rows);
      });
  static List<DiscoverTitle> _parseSelection(List<Data> rows) {
    final result = <DiscoverTitle>[];
    for (final row in rows) {
      final r = DiscoverTitle.parse(row);
      if (r != null && !r.open && r.identity.isNotEmpty && r.rating != null) {
        // Resolve lazily cached fields once, outside the UI isolate.
        if (r.text('premiere').isNotEmpty && r.firstDay == null) continue;
        result.add(r);
      }
    }
    return result;
  }

  bool _validDay(dynamic raw) {
    if (raw == null || raw == '') return true;
    if (raw is! String || raw.length != 10) return false;
    final parsed = DateTime.tryParse(raw);
    return parsed != null &&
        parsed.toIso8601String().startsWith(raw) &&
        !parsed.isAfter(DateTime.now().add(const Duration(days: 1)));
  }

  void _merge(Data docs) =>
      _join((docs['items'] as List? ?? const []).take(100).map(DiscoverTitle.parse).whereType<DiscoverTitle>());
  void _join(Iterable<DiscoverTitle> incoming) {
    final byWork = {for (final r in _records.values) r.identity: r.id};
    for (final m in incoming) {
      if (m.open) continue;
      final direct = _records[m.id];
      if (direct != null && !direct.aliases(m)) continue;
      final existing = direct ?? _records[byWork[m.identity]];
      if (existing == null) {
        // A reused source ID must never redirect a saved wish to another release.
        if (_records.containsKey(m.id)) continue;
        _records[m.id] = m;
        byWork[m.identity] = m.id;
        continue;
      }
      final updated = Data.of(existing.record);
      final refresh = existing.id == m.id;
      final translated = refresh && m.localized && !existing.localized;
      if (translated) {
        updated['title'] = m.title;
        updated['original'] = m.text('original', existing.title);
        updated['text'] = m.text('text');
      }
      if (refresh) updated.remove('chartRank');
      // Score, source and votes always travel together.
      if (m.rating != null && (existing.rating == null || refresh || m.text('label') == '豆瓣')) {
        for (final key in ['score', 'label', 'votes']) {
          updated[key] = m.record[key];
        }
      }
      for (final e in m.record.entries) {
        if (const ['id', 'title', 'score', 'label', 'votes'].contains(e.key)) continue;
        final old = updated[e.key];
        if ((e.key == 'poster' || e.key == 'hero') &&
            old is String &&
            WeeklyArt.ready(old) &&
            e.value is String &&
            !WeeklyArt.ready(e.value as String)) {
          continue;
        }
        if (e.value == null ||
            e.value == '' ||
            e.value is List && (e.value as List).isEmpty ||
            e.value is Map && (e.value as Map).isEmpty) {
          continue;
        }
        if (e.key == 'text' && old is String && e.value is String) {
          final wasChinese = DiscoverTitle._han.hasMatch(old);
          final nowChinese = DiscoverTitle._han.hasMatch(e.value as String);
          if (wasChinese && !nowChinese) continue;
          if (nowChinese && !wasChinese) {
            updated[e.key] = e.value;
            continue;
          }
        }
        if (old == null ||
            old == '' ||
            old is List && old.isEmpty ||
            old is Map && old.isEmpty ||
            refresh && e.key != 'text' && !(old is String && old.startsWith('assets/living/')) ||
            (e.key == 'text' && e.value is String && old is String && (e.value as String).length > old.length)) {
          updated[e.key] = e.value;
        }
      }
      final merged = DiscoverTitle(updated);
      _records[existing.id] = merged;
      byWork[merged.identity] = merged.id;
      if (_wishes.containsKey(existing.id)) _wishes[existing.id]!['card'] = updated;
    }
  }

  DateTime get catalogDay =>
      const bool.fromEnvironment('FLUTTER_TEST') && const String.fromEnvironment('TV_PREVIEW_DIR') != ''
          ? DateTime(2026, 12, 24)
          : DateTime.now();

  List<DiscoverTitle> picks({Set<String> exclude = const {}, DateTime? today, bool weekly = false}) {
    final watched = {
      for (final title in [...exclude, ...lib.recent.map((w) => w.displayTitle)]) catalogWorkTitle(title).toLowerCase(),
    };
    final genres = lib.recent.take(6).map((w) => w.genre.split(' / ').first).where((s) => s.isNotEmpty).toSet();
    return (weekly ? DiscoverRanking.weekly : DiscoverRanking.select)(
      catalog.where(
        (m) =>
            !saved(m) &&
            !watched.contains(m.nameKey) &&
            (m.text('original').isEmpty || !watched.contains(m.text('original').toLowerCase())),
      ),
      today: today ?? catalogDay,
      genres: genres,
    );
  }

  Future<void> _store() async {
    if (_lockedVault) throw const FormatException();
    final v = _version;
    if (!_valid(v)) return;
    final key = storeKey;
    final value = jsonEncode({
      'wishes': _wishes.values.toList(),
      'hidden': _skipped.toList(),
      'cancel': _removing.values.toList(),
      'last': _last,
    });
    final write = _writing.then((_) => _vault.invokeMethod<void>('write', {'key': key, 'value': value}));
    _writing = write.catchError((Object _) {});
    await write;
    if (_valid(v)) notifyListeners();
  }

  void _schedule(int secs) {
    if (!visible || const bool.fromEnvironment('FLUTTER_TEST')) return;
    _timer?.cancel();
    _timer = Timer(Duration(seconds: secs), () => unawaited(tick()));
  }

  Future<Data> _request(String path, [Data? body]) async {
    if (rpc != null) return rpc!(path, body);
    final v = _version;
    await hub._ensure();
    if (!_valid(v) || !hub._active(hub._epoch)) throw const FormatException();
    return hub._pc(hub._epoch, (api, caps) async {
      if (!_valid(v) || !lib.networkSearch) throw const FormatException();
      if (path.startsWith('rescue/') &&
          path != 'rescue/cancel' &&
          (caps['rescue29'] != true || caps['importShares'] != true)) {
        return {'status': 'disabled'};
      }
      if (path.startsWith('explore') && caps['explore34'] != true) throw const FormatException();
      return api.call(body == null ? 'GET' : 'POST', path, body);
    });
  }

  Future<void> want(DiscoverTitle r, {bool night = false}) async {
    if (_lockedVault) {
      hub.feedback('暂时无法读取想看片单，请稍后重试');
      return;
    }
    if (!visible || !_records.containsKey(r.id) || saved(r) || !_inFlight.add(r.id)) return;
    final v = _version;
    final row = <String, dynamic>{
      'card': r.record,
      'state': lib.networkSearch ? 'queued' : 'disabled',
      'created': now,
      'due': now,
      'night': night,
      'attempt': 0,
      'generation': DateTime.now().microsecondsSinceEpoch,
    };
    try {
      if (_wishes.length >= 200) {
        hub.feedback('想看片单已满');
        return;
      }
      _wishes[r.id] = row;
      _skipped.remove(r.id);
      await _store();
      if (_valid(v)) _schedule(0);
    } on Object {
      if (_valid(v)) {
        _wishes.remove(r.id);
        hub.feedback('没有保存成功，请重试');
        notifyListeners();
      }
    } finally {
      if (_valid(v)) _inFlight.remove(r.id);
    }
  }

  Future<void> hide(DiscoverTitle r) async {
    if (!visible || saved(r) || !_records.containsKey(r.id) || !_skipped.add(r.id)) return;
    final v = _version;
    try {
      await _store();
    } on Object {
      if (_valid(v)) {
        _skipped.remove(r.id);
        notifyListeners();
      }
      rethrow;
    }
  }

  Future<void> remove(DiscoverTitle r) async {
    if (!visible || !_inFlight.add(r.id)) return;
    final v = _version;
    final job = _wishes.remove(r.id);
    final bound = _binding.remove(r.id);
    final id = job?['id'];
    try {
      if (job == null) return;
      if (id is String) _removing[id] = {'id': id};
      await _store();
      if (_valid(v)) _schedule(0);
    } on Object {
      if (job != null && _valid(v)) {
        if (id is String) _removing.remove(id);
        _wishes[r.id] = job;
        if (bound != null) _binding[r.id] = bound;
        notifyListeners();
      }
      rethrow;
    } finally {
      if (_valid(v)) _inFlight.remove(r.id);
    }
  }

  Future<void> retry(DiscoverTitle r) async {
    if (!visible || !lib.networkSearch) return;
    final job = _wishes[r.id];
    if (job == null ||
        !const ['account', 'space', 'disabled', 'unclear', 'later', 'release'].contains(job['state']) ||
        !_inFlight.add(r.id)) {
      return;
    }
    final v = _version;
    final before = Data.of(job);
    try {
      job['state'] = 'queued';
      job['due'] = now;
      job.remove('checked');
      await _store();
      if (_valid(v)) _schedule(0);
    } on Object {
      if (_valid(v) && identical(_wishes[r.id], job)) {
        _wishes[r.id] = before;
        notifyListeners();
      }
      rethrow;
    } finally {
      if (_valid(v)) _inFlight.remove(r.id);
    }
  }

  bool matches(DiscoverTitle r, VodTitle item) {
    if (item.series != r.series || item.episodes.isEmpty) return false;
    if (item.year != '${r.year}') return false;
    final title = VodBox.localQueryKey(cleanWorkTitle(item.name));
    return title.isNotEmpty &&
        [r.title, r.text('original')].any((n) => n.isNotEmpty && VodBox.localQueryKey(cleanWorkTitle(n)) == title);
  }

  Work? match(DiscoverTitle r) {
    final rows = lib.agentWorks.where((w) => w.online != null && matches(r, w.online!)).toList();
    if (rows.length == 1) return rows.first;
    return null;
  }

  Work? playable(DiscoverTitle r) {
    if (!visible || !lib.networkSearch) return null;
    final candidate = _binding[r.id];
    if (candidate != null) return lib.resolve(candidate);
    return saved(r) || r.open ? null : match(r);
  }

  String playbackLabel(Work w) {
    final index = target(w);
    if (index < 0) return '';
    if (w.continuing || lib.position(w) > Duration.zero) return '继续观看';
    if (!w.online!.series) return '播放';
    final ep = episodeNumber(w.online!.episodes[index].name);
    if (ep == null) return '播放';
    return ep.season > 1 ? '播放第 ${ep.season} 季第 ${ep.number} 集' : '播放第 ${ep.number} 集';
  }

  int target(Work w) {
    final t = w.online;
    if (t == null || t.episodes.isEmpty) return -1;
    if (!t.series) return 0;
    if (t.episodes.any((e) => e.position > 0 || e.watched)) {
      final slot = t.resumeIndex;
      return slot >= 0 && slot < t.episodes.length ? slot : -1;
    }
    return t.episodes.indexWhere((ep) {
      final n = episodeNumber(ep.name);
      return n != null && n.season <= 1 && n.number == 1;
    });
  }

  Future<bool> _canRead(Work w, int i, bool Function() active) async {
    if (!active() || i < 0 || w.online == null || i >= w.online!.episodes.length) return false;
    final ep = w.online!.episodes[i];
    if (ep.routes.isEmpty || ep.pinned && (ep.route < 0 || ep.route >= ep.routes.length)) return false;
    for (final route in (ep.pinned ? [ep.routes[ep.route]] : ep.routes).take(4)) {
      if (!active()) return false;
      final ticket = QuarkTicket();
      final check = VodHttpProbe();
      try {
        if (route.url.startsWith('private:')) {
          final response = await lib.openRoute(route, ticket: ticket).timeout(const Duration(seconds: 11));
          if (active() && response.url.isNotEmpty) return true;
        } else {
          final data = await check.sample(Uri.parse(route.url)).timeout(const Duration(seconds: 8));
          if (data != null && active()) return true;
        }
      } on Object {
        /* continue with the next cut-compatible route */
      } finally {
        ticket.cancel();
        check.cancel();
      }
    }
    return false;
  }

  Future<Work?> _subscriptions(DiscoverTitle r, bool Function() valid) async {
    if (lib.providers.isEmpty || !valid()) return null;
    for (final title in {r.title, if (r.text('original').isNotEmpty) r.text('original')}) {
      if (!valid()) return null;
      final query = VodBoxSearch(roundBudget: const Duration(seconds: 11));
      try {
        await for (final batch in query.search(lib.providers, title)) {
          if (!valid()) return null;
          for (final t in batch.titles.where((t) => matches(r, t)).take(2)) {
            final w = Work.result(t);
            if (!await _canRead(w, target(w), valid) || !valid()) continue;
            final db = VodLibrary(_owner);
            if (!await db.editSources(() => valid() && db.retainSearch([t])) || !valid()) continue;
            await lib.refreshPublic(active: valid);
            if (valid()) return lib.resolve(w);
          }
        }
      } on Object {
        /* A site outage cannot consume the wish. */
      } finally {
        query.cancel();
      }
    }
    return null;
  }

  Future<void> _ready(DiscoverTitle r, Data job, Work w, bool Function() active) async {
    if (!active()) return;
    final first = job['notified'] != true;
    job['state'] = 'ready';
    job['notified'] = true;
    job.remove('recheck');
    job['verified'] = now;
    _binding[r.id] = w;
    await _store();
    if (!active()) return;
    if (first && hub._session == null) hub.feedback('想看的影片已准备好');
    if (job['night'] == true &&
        first &&
        target(w) >= 0 &&
        target(w) >= 0 &&
        !w.online!.episodes[target(w)].routes.any((e) => e.url.startsWith('private:q.'))) {
      await hub.run(w, target(w), const WatchRequest(WatchAction.cache, night: true));
    }
  }

  Future<void> _defer(Data job, String state) async {
    final n = job['attempt'] as int? ?? 0;
    job['attempt'] = n + 1;
    job['state'] = state;
    job['due'] = now + const [86400, 259200, 604800][n.clamp(0, 2)];
    job.remove('id');
    job.remove('receipt');
    job.remove('issued');
    job.remove('checked');
    await _store();
  }

  Future<void> _advance(DiscoverTitle r, Data job, int v) async {
    bool valid() => _valid(v) && lib.networkSearch && identical(_wishes[r.id], job);
    if (!valid()) return;
    final pending = job['id'] is String;
    if (!pending && job['checked'] != true || job['recheck'] == true || job['state'] == 'indexing') {
      final indexing = job['state'] == 'indexing';
      if (!indexing) {
        job['state'] = 'checking';
        notifyListeners();
      }
      final w = match(r);
      if (w != null && !r.open && await _canRead(w, target(w), valid) && valid()) {
        await _ready(r, job, w, valid);
        return;
      }
      if (!valid()) return;
      if (indexing) {
        if (now - (job['wrote'] as int? ?? now) > 3600) {
          job['state'] = 'unclear';
          await _store();
        } else {
          job['due'] = now + 25;
          await lib.refreshPublic(active: valid);
        }
        return;
      }
      job.remove('recheck');
      if (w != null && w.online!.episodes.any((e) => e.routes.any((x) => x.url.startsWith('private:q.')))) {
        job['state'] = 'account';
        await _store();
        return;
      }
      if (!r.open) {
        final online = await _subscriptions(r, valid);
        if (!valid()) return;
        if (online != null) {
          await _ready(r, job, online, valid);
          return;
        }
      }
      job['checked'] = true;
    }
    if (!valid()) return;
    job['state'] = 'finding';
    notifyListeners();
    if (r.open) {
      final verdict = await _request('explore/open', {'id': r.id});
      if (!valid() || verdict['id'] != r.id) return;
      if (verdict['status'] == 'pending') {
        await _store();
        return;
      }
      if (verdict['status'] != 'verified' ||
          verdict['url'] != LivingLibrary.moonUrl ||
          verdict['duration'] != 842 ||
          verdict['bytes'] is! int ||
          (verdict['bytes'] as int) < 1000000) {
        await _defer(job, 'later');
        return;
      }
      job['state'] = 'checking';
      notifyListeners();
      // Range-only success is insufficient: the actual media connection can still fail.
      // The paired service must hold the complete catalogued edition, and this
      // receiver must read both ends through the delivery channel before binding.
      if (verdict['relay'] != true ||
          verdict['bytes'] != LanCache.editionSize ||
          !await hub._bindEdition(hub._epoch, valid)) {
        if (valid()) await _defer(job, 'later');
        return;
      }
      if (!valid()) return;
      await lib.attachOpenEdition(valid);
      if (!valid()) return;
      final found = match(r);
      if (found != null) {
        await _ready(r, job, found, valid);
      } else {
        job['state'] = 'queued';
        await _store();
      }
      return;
    }
    if (!pending) {
      if (r.year > DateTime.now().year) {
        await _defer(job, 'release');
        return;
      }
      if (now - _last < 30) {
        job['state'] = 'queued';
        return;
      }
      final body = <String, dynamic>{
        'title': r.title,
        'year': r.year,
        'season': r.series ? 1 : 0,
        'episode': r.series ? 1 : 0,
        'ref': 'w_${tag([_owner, r.id, job['generation']]).substring(0, 32)}',
        'save': true,
      };
      final response = await _request('rescue/start', body);
      final id = response['id'];
      if (!valid()) {
        if (_valid(v) && id is String) {
          _removing[id] = {'id': id};
          await _store();
        }
        return;
      }
      if (response['status'] == 'disabled') {
        job['state'] = 'disabled';
        await _store();
        return;
      }
      if (id is! String || !RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) throw const FormatException();
      job.addAll(body);
      job['id'] = id;
      _last = now;
      await _store();
      return;
    }
    final id = job['id'];
    Data result = await _request('rescue/poll', {'id': id});
    if (!valid()) return;
    if (result['status'] == 'disabled') {
      job['state'] = 'disabled';
      await _store();
      return;
    }
    if (result['id'] != id) throw const FormatException();
    if (result['status'] == 'candidate') {
      final task = result['task'] as Data;
      if (!sameRescue(job, task) || !valid() || !await hub._paired(hub._epoch) || !valid()) return;
      job['state'] = 'checking';
      notifyListeners();
      if (job['issued'] != task['id'] || job['receipt'] == null || job['receipt'] == 'pending') {
        final answer = await QuarkIndex.importFollow(_owner, task, active: valid);
        if (!valid()) return;
        job['issued'] = task['id'];
        job['receipt'] = answer['status'];
        if (answer['localProof'] is String) job['proof'] = answer['localProof'];
        await _store();
      }
      if (!valid()) return;
      result = await _request('rescue/ack', {'id': id, 'task': task['id'], 'status': job['receipt']});
      if (!valid() || result['id'] != id) return;
    }
    final status = result['status'];
    if (status == 'pending') return;
    job.remove('id');
    if (const ['indexed', 'duplicate', 'saved', 'saved_unverified'].contains(status)) {
      job['state'] = 'indexing';
      job['wrote'] = now;
      await _store();
      if (valid()) await lib.refreshPublic(active: valid);
      return;
    }
    if (const ['no_space', 'account_unavailable', 'ambiguous'].contains(status)) {
      job['state'] =
          status == 'no_space'
              ? 'space'
              : status == 'ambiguous'
              ? 'unclear'
              : 'account';
      await _store();
      return;
    }
    await _defer(job, status == 'not_aired' ? 'release' : 'later');
  }

  Future<void> _refreshCatalogue(int v) async {
    final began = now;
    _sync = began - 7080;
    Data docs;
    var mirrored = false;
    try {
      docs = await _request('explore').timeout(const Duration(seconds: 5));
    } on Object catch (error) {
      // Never bypass a certificate failure or explicit denial.
      if (error is! SocketException && error is! TimeoutException) return;
      if (!_valid(v) || !lib.networkSearch || rpc != null) return;
      final epoch = hub._epoch;
      final nas = hub._nas;
      if (nas == null || !nas.hasCatalogue || !await hub._paired(epoch) || !identical(nas, hub._nas)) return;
      docs = await nas.catalogue();
      if (!await hub._paired(epoch) || !identical(nas, hub._nas)) return;
      mirrored = true;
    }
    if (!_valid(v) ||
        !lib.networkSearch ||
        docs['v'] != 1 ||
        docs['items'] is! List ||
        (docs['items'] as List).isEmpty) {
      return;
    }
    if (!_validDay(docs['day'])) return;
    final day = docs['day'] as String? ?? '';
    if (_snapshotDay.isNotEmpty && day.compareTo(_snapshotDay) < 0) return;
    if (mirrored && (day.isEmpty || day == _snapshotDay)) return;
    _sync = mirrored ? began - 6300 : began;
    _merge(docs);
    _warmPublic(docs, v);
    _snapshotDay = day;
    notifyListeners();
    if (_valid(v)) {
      await _vault.invokeMethod<void>('write', {'key': 'explore.cache.${tag(_owner)}', 'value': jsonEncode(docs)});
    }
  }

  Future<void> tick() async {
    if (!visible || _running) return;
    final today = catalogDay;
    if (!DateUtils.isSameDay(_shownDay, today)) {
      _shownDay = today;
      notifyListeners();
      if (!visible) return;
    }
    final v = _version;
    _running = true;
    try {
      if (!lib.networkSearch) return;
      if (now - _sync >= 7200) _feeds.begin('explore', () => _refreshCatalogue(v));
      for (final j in _removing.values.toList().take(3)) {
        await _request('rescue/cancel', j);
        if (!_valid(v)) return;
        _removing.remove(j['id']);
        await _store();
      }
      final due =
          _wishes.entries.where((e) {
              final j = e.value;
              if (_inFlight.contains(e.key)) return false;
              return j['recheck'] == true ||
                  !const ['disabled', 'account', 'space', 'unclear', 'ready'].contains(j['state']) &&
                      (j['due'] as int? ?? 0) <= now;
            }).toList()
            ..sort((a, b) => (a.value['ran'] as int? ?? 0).compareTo(b.value['ran'] as int? ?? 0));
      for (final item in due.take(2)) {
        if (!_valid(v)) return;
        final row = item.value;
        row['ran'] = now;
        final span = Trial.start('rescue', 'request');
        try {
          await _advance(_records[item.key]!, row, v);
          span.end(status: _valid(v) ? 'ok' : 'cancel');
        } on Object catch (error) {
          span.end(status: Trial.failure(error));
          if (_valid(v) && identical(_wishes[item.key], row)) {
            if (row['state'] != 'indexing') row['state'] = 'queued';
            row['due'] = now + 45;
            await _store();
          }
        }
      }
    } on Object {
      /* A stale catalogue stays usable during a PC outage. */
    } finally {
      if (_valid(v)) {
        _running = false;
        _schedule(pending || _removing.isNotEmpty ? 4 : 90);
      }
    }
  }
}
