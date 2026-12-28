part of 'video_source.dart';

/// Public, recent narrative videos only. No account or viewing history leaves
/// the short-drama profile. The starter catalog expires exactly like live rows.
class AiShorts {
  static final _art = <String, String>{};
  static String? asset(String cover) => _art[cover];
  static Future<List<VideoMap>>? _starter;
  static List<VideoMap>? _rowsCached;
  static Future<List<VideoMap>> _read() async {
    final data = await rootBundle.loadString('assets/living/ai-series.json');
    final rows = _rows(jsonDecode(data)).toList();
    for (final r in rows) {
      final p = BiliVideo._parse(r);
      if (p != null && p.cover.isNotEmpty) _art[p.cover] = 'assets/living/ai-${p.id}.webp';
    }
    return _rowsCached = rows;
  }

  static final _exclude = RegExp(
    r'教学|教程|教你|手把手|避坑|工具|训练营|工作流|分镜|变现|解说|拆解|模型|必看|推广|全流程|保姆|实操|入门|实战|制作课|指南|推荐|案例|广告|骗局|小白|课程|方法|技巧|混剪|花絮|预告片|发布会|怎么做|如何制作|招募|一键生成|提示词|实测|带货|排行榜|盘点|短剧出海|制作流程|获奖名单|公开课',
  );
  static final _genre = RegExp(
    r'(?:AI|AIGC|人工智能).{0,10}(?:漫剧|短剧|剧集|微剧|剧情大片|连续剧|动态漫|动画剧|影视片场|真人剧|微短剧|剧场)|(?:漫剧|短剧|剧集).{0,8}(?:AI|人工智能)|AI全民制作人|AI月月抢位赛',
    caseSensitive: false,
  );
  static final _series = RegExp(r'[《「【]([^《》「」【】]{2,28})[》」】]');
  static String _name(VideoPost p) {
    final title = p.title;
    final key =
        _series
            .allMatches(title)
            .where((m) => !RegExp(r'AI|合集|全集|短剧|一口气|漫剧|更新|完结|^\d', caseSensitive: false).hasMatch(m[1]!))
            .firstOrNull?[1] ??
        title;
    final normalized = key.toLowerCase().replaceAll(RegExp(r'[\s，。!！:：]|第?\d+[-~至]?\d*[集话期]|全集|合集|完结'), '');
    return '${p.author.id}:$normalized';
  }

  static List<VideoPost> rank(
    Iterable<VideoMap> rows, {
    required int now,
    bool newest = false,
    String query = '',
    bool curated = false,
  }) {
    final result = <VideoPost>[];
    for (final row in rows) {
      final p = BiliVideo._parse(row);
      if (p == null || p.cover.isEmpty || p.author.id <= 0 || p.seconds < 60 || p.seconds > 10800) continue;
      final age = now - p.published;
      if (age < 0 || age > 90 * 86400 || p.views < (age < 3 * 86400 ? 500 : 1000)) continue;
      if (!curated && (!_genre.hasMatch('${p.title},${_text(row['tag'])}') || _exclude.hasMatch(p.title))) continue;
      if (query.isNotEmpty && !matches(p, query)) continue;
      result.add(p);
    }
    double score(VideoPost p) => p.views / (4 + (now - p.published) / 86400);
    result.sort((a, b) {
      final d = newest ? b.published.compareTo(a.published) : score(b).compareTo(score(a));
      return d == 0 ? a.id.compareTo(b.id) : d;
    });
    return unique(result);
  }

  static bool matches(VideoPost p, String q) {
    final s = q.replaceAll(RegExp(r'\s'), '').toLowerCase();
    return p.title.replaceAll(RegExp(r'\s'), '').toLowerCase().contains(s) || p.description.toLowerCase().contains(s);
  }

  static List<VideoPost> unique(Iterable<VideoPost> candidates) {
    final ids = <String>{}, names = <String>{};
    return [
      for (final p in candidates)
        if (ids.add(p.id) && names.add(_name(p))) p,
    ];
  }

  static Future<List<VideoPost>> starter({bool newest = false, String query = '', int? at}) async {
    try {
      return rank(
        _rowsCached ?? await (_starter ??= _read()),
        now: at ?? DateTime.now().millisecondsSinceEpoch ~/ 1000,
        newest: newest,
        query: query,
        curated: true,
      );
    } catch (_) {
      _starter = null;
      return const [];
    }
  }

  static Future<VideoBatch> discover(
    BiliVideo api, {
    required bool newest,
    String cursor = '',
    String query = '',
    List<VideoPost> prior = const [],
    int? at,
  }) => _observed(query.isEmpty ? 'catalog' : 'search', () async {
    final now = at ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final page = (int.tryParse(cursor) ?? 1).clamp(1, 6);
    final seeds = page == 1 ? await starter(newest: newest, query: query, at: now) : <VideoPost>[];
    final terms =
        query.isNotEmpty
            ? ['$query AI短剧']
            : newest
            ? ['AI漫剧 连载', 'AI真人短剧']
            : ['AI短剧 合集', 'AI漫剧 全集'];
    final live = <VideoMap>[];
    VideoError? failure;
    var success = false;
    for (final term in terms) {
      try {
        final d = await api._data('/x/web-interface/wbi/search/type', null, {
          'search_type': 'video',
          'keyword': term,
          'page': page,
          'order': newest ? 'totalrank' : 'click',
          'pubtime_begin_s': now - (newest ? 21 : 90) * 86400,
          'pubtime_end_s': now,
        });
        live.addAll(_rows(d['result']));
        success = true;
      } catch (e) {
        failure = VideoError.of(e);
        if (failure == VideoError.blocked || failure == VideoError.cancelled) break;
      }
    }
    if (!success && seeds.isEmpty) throw failure ?? VideoError.offline;
    final fresh = rank(live, now: now, newest: newest, query: query);
    final merged = <String, VideoPost>{for (final p in seeds) p.id: p};
    for (final p in fresh) {
      merged.putIfAbsent(p.id, () => p);
    }
    final posts = merged.values.toList();
    double score(VideoPost p) => p.views / (4 + (now - p.published) / 86400);
    posts.sort((a, b) => newest ? b.published.compareTo(a.published) : score(b).compareTo(score(a)));
    final added = unique([...prior, ...posts]).where((v) => !prior.contains(v)).toList();
    return VideoBatch(added, next: page < 6 && success && live.isNotEmpty ? '${page + 1}' : '');
  });
}
