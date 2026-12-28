import 'dart:convert';
import 'dart:math' show max;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'cinema_format.dart';
import 'media_text.dart';
import 'quark_index.dart';
import 'shelf_filter.dart';
import 'variety_identity.dart';
import 'vod_library.dart';
import 'work_identity.dart';

final _year = RegExp(r'(?:^|[\[\s.(（【])((?:19|20)\d\d)(?=[$\s.)）\]】]|$)');
final _suffix = RegExp(
  r'[\s._\-\[(【]*(?:[248]k\b|(?:480|720|1080|2160)p?\b|uhd\b|蓝光|blu-?ray|web[ .-]?dl|hdtv|remux|hevc|hdr|[hx]\.?26[45]\b|杜比|[中英双国粤]字).*$',
  caseSensitive: false,
);
final _season = RegExp(
  r'(?:^|[ ._\-])(?:season|s)\s*0*(\d{1,3})(?!\d)|第\s*([\d一二三四五六七八九十两]+)\s*季',
  caseSensitive: false,
);
final _episode = RegExp(
  r'(?:s(?:eason)?\s*0*(\d{1,3})[. _-]*e(?:p)?\s*0*(\d{1,4})|(?:^|[\s_.-])(\d{1,2})x(\d{1,4})|第\s*([\d一二三四五六七八九十百两零]+)\s*[集话話]|(?:^|[ ._\-])(?:ep?|episode)[. _-]*0*(\d{1,4})(?!\d))',
  caseSensitive: false,
);
final _number = RegExp(r'^(?:\[(\d{1,3})\]|0*(\d{1,3}))(?:$|[ ._\-])');
final _technical = RegExp(
  r'^(?:全部文件|下载|来自[：:]?分享|分享|补档|杂项|合集|电影|剧集|电视剧|美剧|国剧|动漫|剧|影片|tv|movies?|season|正片|视频|新建文件夹|剧场)$',
  caseSensitive: false,
);
int? _count(String? text) => mediaOrdinal(text);

String _clean(String s) => s
    .replaceFirst(_suffix, '')
    .replaceAll(workEditionPattern, '')
    .replaceAll(_year, '')
    .replaceAll(RegExp(r'[\[\]【】()（）]'), ' ')
    .replaceAll(RegExp(r'[._\s]+'), ' ')
    .trim()
    .replaceFirst(RegExp(r'[\s\-·:：]+$'), '');
String _normalized(String s) => s
    .toLowerCase()
    .replaceAll(RegExp(r'[\s·.：:•、()（）\[\]【】_\-]+'), '')
    .replaceAll('傳', '传')
    .replaceAll('後宮', '后宫')
    .replaceAll('權力的遊戲', '权力的游戏');
String _canonical(String name) => _normalized(cleanWorkTitle(name));
String _yearOf(String name) => _year.firstMatch(name)?[1] ?? '';

/// A slot is scoped by season, episode and cut. Non-numeric extras keep
/// their own labels instead of being assigned a guessed episode number.
typedef EpisodeSlot = (int, int, String);
EpisodeSlot slotOf(String label, {int defaultSeason = 1, bool series = true}) {
  if (!series) return (0, 0, '');
  label = normalizeMediaText(label);
  final m = _episode.firstMatch(label);
  final season = _season.firstMatch(label);
  final number = _number.firstMatch(label);
  final e = _count(m?[2] ?? m?[4] ?? m?[5] ?? m?[6] ?? number?[1] ?? number?[2]);
  final s = _count(m?[1] ?? m?[3] ?? season?[1] ?? season?[2]) ?? defaultSeason;
  return (s, e ?? 0, e == null ? label : '');
}

String _slotKey(EpisodeSlot id) => jsonEncode([id.$1, id.$2, id.$3]);
String _label(EpisodeSlot key, bool many) =>
    key.$1 == 0
        ? '正片'
        : key.$3.isNotEmpty
        ? key.$3
        : many
        ? '第 ${key.$1} 季 第 ${key.$2} 集'
        : '第 ${key.$2} 集';

class LocalMovie {
  LocalMovie(this.title, this.year, this.slot, this.edition, this.quality, this.file);
  final String title, year, edition, quality;
  final EpisodeSlot slot;
  final IndexedVideo file;
  static LocalMovie? parse(IndexedVideo file, {CinemaBook? history}) {
    final segment = varietyPart(file);
    if (segment != null) {
      final cut = file.naming?['edition'] as String? ?? '';
      // Existing movie bookmarks use [0,0,""]. Preserve that projection
      // whenever a prior row exists, even before its file list was saved.
      if (history != null && history.rows.isNotEmpty) {
        final titles = {
          _clean(segment.stem),
          segment.label,
          if (!file.bundle && file.hintTitle.isNotEmpty) file.hintTitle,
          if (file.naming?['title'] case final String old) old,
        };
        for (final title in titles) {
          for (final year in ['', segment.year]) {
            if (history.rows.containsKey(_titleKey(title, false, year, cut))) {
              return LocalMovie(
                title,
                year,
                (0, 0, ''),
                cut,
                file.naming?['quality'] as String? ?? resolutionLabel(file.name) ?? '默认',
                file,
              );
            }
          }
        }
      }
      // The normal unnumbered slot displays only its label. No season or
      // episode number is inferred from the date or the file's sort index.
      return LocalMovie(
        segment.title,
        segment.year,
        (segment.season ?? 1, 0, segment.label),
        cut,
        file.naming?['quality'] as String? ?? resolutionLabel(file.name) ?? '默认',
        file,
      );
    }
    final mapped = file.naming;
    if (mapped != null && mapped['title'] is String && file.overrideTitle.isEmpty) {
      final title = mapped['title'] as String, year = mapped['year'] as String? ?? '';
      final season = mapped['season'] as int? ?? 0, number = mapped['episode'] as int? ?? 0;
      final locked = mapped['locked'] == true;
      final compact = !locked && number > 0 ? compactWorkSeason(title, season) : null;
      return LocalMovie(
        locked ? title : compact?.title ?? cleanWorkTitle(title),
        year.isEmpty ? compact?.year ?? '' : year,
        (season, number, ''),
        mapped['edition'] as String? ?? '',
        mapped['quality'] as String? ?? '默认',
        file,
      );
    }
    final share = file.hintTitle.isNotEmpty && !file.bundle;
    var base = normalizeMediaText(file.name).replaceFirst(RegExp(r'\.[a-zA-Z0-9]{2,5}$'), '').trim();
    if (share) base = base.replaceFirst(RegExp(r'(?<=\d)\s*\(\d+\)$'), '');
    final folders = file.folders.map(normalizeMediaText).toList();
    final paths = [base, ...folders.reversed];
    if (file.overrideTitle.isEmpty && specialMediaReason(base, folders) != null) return null;
    final m = _episode.firstMatch(base);
    final number = _number.firstMatch(base);
    final season = paths.map(_season.firstMatch).whereType<RegExpMatch>().firstOrNull;
    final year = paths.map(_yearOf).where((s) => s.isNotEmpty).firstOrNull ?? '';
    final edition = paths.map(workEditionPattern.firstMatch).whereType<RegExpMatch>().firstOrNull?.group(0) ?? '';
    final s = _count(season?[1] ?? season?[2]) ?? 1;
    final part = slotOf(base, defaultSeason: s);
    if (!share &&
        number != null &&
        m == null &&
        season == null &&
        file.overrideTitle.isEmpty &&
        RegExp(r'^\[?\d{1,3}\]?$').hasMatch(base) &&
        !file.folders.any((name) => !_technical.hasMatch(name))) {
      return null;
    }
    final episode =
        m != null || (number != null && (share || season != null || RegExp(r'^\[?\d{1,3}\]?$').hasMatch(_clean(base))));
    String title = episode ? _clean(base.substring(0, m?.start ?? 0)) : _clean(base);
    if (episode) title = _clean(title.replaceFirst(_season, ''));
    if (title.isEmpty || _technical.hasMatch(title)) {
      for (final folder in folders.reversed) {
        final match = _season.firstMatch(folder);
        final token = _clean(match == null ? folder : folder.substring(0, match.start));
        if (token.isNotEmpty && !_technical.hasMatch(token)) {
          title = token;
          break;
        }
      }
    }
    if (share) title = file.hintTitle;
    if (file.overrideTitle.trim().isNotEmpty) title = file.overrideTitle.trim();
    if (title.isEmpty || _technical.hasMatch(title) || episode && part.$2 == 0) return null;
    final compact =
        file.overrideTitle.isEmpty && episode && (season != null || m?[1] != null || m?[3] != null)
            ? compactWorkSeason(title, part.$1)
            : null;
    final readable = file.overrideTitle.isEmpty ? compact?.title ?? cleanWorkTitle(title) : title;
    final info = paths.join(' ');
    final quality = resolutionLabel(info) ?? '默认';
    final codecs = <String>{
      if (RegExp(r'REMUX', caseSensitive: false).hasMatch(info)) 'REMUX',
      if (RegExp(r'\bAV1\b', caseSensitive: false).hasMatch(info)) 'AV1',
      if (RegExp(r'\b(?:hevc|[hx]\.?265)\b', caseSensitive: false).hasMatch(info)) 'HEVC',
      if (RegExp(r'Dolby[ .]Vision|\bDoVi\b', caseSensitive: false).hasMatch(info))
        'Dolby Vision'
      else if (RegExp(r'HDR', caseSensitive: false).hasMatch(info))
        'HDR',
    };
    final audio = RegExp(r'国粤双音轨|国语|粤语|原声|英语|日语|韩语|普通话|双语').firstMatch(info)?.group(0);
    return LocalMovie(
      readable,
      year.isEmpty ? compact?.year ?? '' : year,
      episode ? part : (0, 0, ''),
      edition,
      [quality, if (audio != null) audio, ...codecs].join(' · '),
      file,
    );
  }
}

/// Only stable local identities and resume information are written here.
/// Credentials, file paths, posters, signed URLs and station URLs stay out.
class CinemaBook {
  CinemaBook(this.member);
  final String member;
  static const _vault = MethodChannel('living/vault');
  String get _key => 'cinema.v1.${base64Url.encode(utf8.encode(member)).replaceAll('=', '')}';
  final Map<String, dynamic> rows = {};
  // Kept separate from playback rows. The presence of a playback row
  // affects source merging, whereas observing a title must never do so.
  Map<String, int>? firstAdditions;
  bool dirty = false;
  Future<void>? _tail;
  Future<void> load() async {
    final raw = await _vault.invokeMethod<String>('read', _key);
    if (raw == null) return;
    final data = jsonDecode(raw) as Map<String, dynamic>;
    if (data['version'] != 1) throw const FormatException('不支持的片库版本');
    rows.addAll(data['works'] as Map<String, dynamic>);
    firstAdditions = (data['firstAdditions'] as Map?)?.cast<String, int>();
  }

  Future<void> save() {
    if (!dirty) return _tail ?? Future.value();
    dirty = false;
    final next = (_tail ?? Future.value()).then((_) async {
      final value = jsonEncode({
        'version': 1,
        'works': rows,
        if (firstAdditions != null) 'firstAdditions': firstAdditions,
      });
      await _vault.invokeMethod<void>('write', {'key': _key, 'value': value});
    });
    _tail = next.catchError((Object _) {
      dirty = true;
    });
    return next;
  }

  /// Pre-2.4 keys used the cleaned filename, so a Chinese alias and an English
  /// alias could each have history. Migrate only when the new projection
  /// actually contains the same kind, year and edition. Transient search
  /// projections never mutate the saved book.
  void _consolidate(Map<String, _Group> groups) {
    for (final old in rows.keys.toList()) {
      if (groups.containsKey(old) || !old.startsWith('[')) continue;
      final parts = jsonDecode(old);
      if (parts case [final String title, final bool series, final String year, final String edition]) {
        final key = _titleKey(title, series, year, edition);
        if (!groups.containsKey(key)) continue;
        final from = rows.remove(old) as Map<String, dynamic>;
        final to = rows[key] as Map<String, dynamic>?;
        rows[key] = to == null ? from : _join(from, to);
        dirty = true;
      }
    }
  }

  Map<String, dynamic> _join(Map<String, dynamic> a, Map<String, dynamic> b) {
    final newer = (a['updated'] as int? ?? 0) > (b['updated'] as int? ?? 0);
    final (first, last) = newer ? (b, a) : (a, b);
    final result = {...first, ...last};
    List<dynamic> union(dynamic x, dynamic y) => {...?x as List?, ...?y as List?}.toList();
    if (first.containsKey('files')) result['files'] = union(first['files'], last['files']);
    if (first['favorite'] == true || last['favorite'] == true) {
      result['favorite'] = true;
      result['seen'] = max(first['seen'] as int? ?? 0, last['seen'] as int? ?? 0);
    }
    if (first['watch'] is Map && last['watch'] is Map) {
      final x = first['watch'] as Map<String, dynamic>, y = last['watch'] as Map<String, dynamic>;
      final state = <String, dynamic>{...x, ...y};
      for (final flag in ['follow', 'hidden']) {
        if (x[flag] == true || y[flag] == true) state[flag] = true;
      }
      if (x['infoId'] == '' || y['infoId'] == '') state['infoId'] = '';
      if (x['watched'] is Map) {
        state['watched'] = <String, dynamic>{
          ...?x['watched'] as Map<String, dynamic>?,
          ...?y['watched'] as Map<String, dynamic>?,
        };
      }
      for (final key in ['known', 'news']) {
        if (x[key] is List) state[key] = union(x[key], y[key]);
      }
      result['watch'] = state;
    }
    // The latest slot keeps the resume point and route. Retain genuinely
    // different encodes as alternatives for the existing resume chooser.
    final positions = <String, dynamic>{
      ...?first['progress'] as Map<String, dynamic>?,
      ...?last['progress'] as Map<String, dynamic>?,
    };
    final choices = <String, dynamic>{};
    void keep(String slot, List<dynamic> point) {
      final main = positions[slot] as List?;
      if (main == null || main[0] == point[0] || main[2] == point[2]) return;
      final options = (choices[slot] ??= <dynamic>[]) as List;
      if (!options.any((v) => (v as List)[2] == point[2])) options.add(point);
    }

    for (final source in [last, first]) {
      (source['progress'] as Map<String, dynamic>?)?.forEach((k, v) => keep(k, v as List));
      (source['choices'] as Map<String, dynamic>?)?.forEach((k, points) {
        for (final p in points as List) {
          keep(k, p as List);
        }
      });
    }
    if (positions.isNotEmpty) result['progress'] = positions;
    if (choices.isNotEmpty) {
      result['choices'] = choices;
    } else {
      result.remove('choices');
    }
    return result;
  }

  void clearHistory() {
    for (final entry in rows.values.cast<Map<String, dynamic>>()) {
      entry.remove('progress');
      entry.remove('last');
      entry.remove('updated');
      entry.remove('choices');
    }
    dirty = true;
  }

  Map<String, dynamic> _row(String id) => rows.putIfAbsent(id, () => <String, dynamic>{}) as Map<String, dynamic>;
  void setSkip(String id, int intro, int ending) {
    _row(id)['skip'] = [intro.clamp(0, 300), ending.clamp(0, 300)];
    dirty = true;
  }

  void favorite(String id, bool value, int seen) {
    _row(id)['favorite'] = value;
    _row(id)['seen'] = value ? seen : 0;
    dirty = true;
  }

  void mark(String id, EpisodeSlot slot, Duration pos, Duration duration, {String? file, int? stamp}) {
    if ((duration <= Duration.zero && (stamp == null || pos <= Duration.zero)) || pos.isNegative) return;
    final row = _row(id);
    final entries = (row['progress'] ??= <String, dynamic>{}) as Map<String, dynamic>;
    final k = _slotKey(slot);
    final value = [
      if (duration > Duration.zero && pos.inMilliseconds >= duration.inMilliseconds - 700)
        duration.inMilliseconds
      else
        pos.inMilliseconds,
      duration.inMilliseconds,
      file,
    ];
    if (stamp != null && entries.containsKey(k)) {
      final old = entries[k] as List;
      if (old[0] != value[0] && old[2] != file && (row['updated'] as int? ?? 0) < 1000000000) {
        final choices = (row['choices'] ??= <String, dynamic>{}) as Map<String, dynamic>;
        final options = (choices[k] ??= <dynamic>[]) as List;
        if (!options.any((dynamic item) => (item as List)[2] == file)) {
          options.add(value);
          dirty = true;
        }
      }
      return;
    }
    if (stamp == null) (row['choices'] as Map?)?.remove(k);
    entries[k] = value;
    final date = stamp ?? DateTime.now().millisecondsSinceEpoch;
    if ((row['updated'] as int? ?? 0) <= date) {
      row['last'] = k;
      row['updated'] = date;
    }
    dirty = true;
  }
}

class _Group {
  _Group(this.key, this.name, this.series, this.year, this.edition);
  final String key, name, year, edition;
  String? manualName;
  final bool series;
  final files = <LocalMovie>[];
  final public = <VodTitle>[];
}

String _seriesName(String s) => _clean(s.replaceFirst(_season, ''));
String _titleKey(String name, bool series, String year, String cut) =>
    jsonEncode([_canonical(name), series, year, _normalized(cut)]);
bool _serial(VodTitle t) =>
    t.series ||
    t.category == '剧集' ||
    (t.episodes.isNotEmpty && _episode.hasMatch(t.episodes.first.name) && !t.category.contains('电影'));
String _cut(VodTitle t) => workEdition(t.name);
String _name(VodTitle t) => _seriesName(t.name);
int _seasonOf(String name) {
  final m = _season.firstMatch(name);
  return _count(m?[1] ?? m?[2]) ?? 1;
}

String _identity(VodTitle t) => _titleKey(_name(t), _serial(t), t.year, _cut(t));

class CinemaProjection {
  CinemaProjection(this.book);
  CinemaBook book;
  // Isolates receive only catalogue snapshots, never vault handles or queued writes.
  static CinemaProjection _project((String, Map<String, dynamic>, List<VodTitle>, List<IndexedVideo>) data) {
    final local = CinemaBook(data.$1)..rows.addAll(data.$2);
    return CinemaProjection(local)..build(VodBox.merge(data.$3), data.$4);
  }

  static Future<CinemaProjection> compose(CinemaBook book, List<VodTitle> online, List<IndexedVideo> files) async {
    if (online.length + files.length <= 60) return CinemaProjection(book)..build(VodBox.merge(online), files);
    final sketch = await compute(_project, (book.member, book.rows, online, files));
    for (final item in files) {
      final key = 'private:${item.key}';
      if (sketch.privateFiles.containsKey(key)) sketch.privateFiles[key] = item;
    }
    for (final t in sketch.titles) {
      if (!sketch.episodeIds.containsKey(t.id)) continue;
      final local = <IndexedVideo>[
        for (final e in t.episodes)
          for (final r in e.routes)
            if (sketch.privateFiles[r.url] case final f?) f,
      ];
      _slots[t] = sketch.episodeIds[t.id];
      _projection[t] = (originals: sketch.sources[t.id]!, files: local, key: sketch.idFor(t));
    }
    return sketch;
  }

  final titles = <VodTitle>[];
  final privateFiles = <String, IndexedVideo>{};
  final groups = <String, String>{};
  final sources = <String, List<VodTitle>>{};
  final episodeIds = <String, List<EpisodeSlot>>{};
  final memberOnly = <String>{};
  final shelfExclusions = <String, String>{};
  String idFor(VodTitle title) => groups[title.id] ?? _identity(title);
  // Indices are local to one rendered snapshot. An older player can outlive
  // an insert, a deletion or a change in the order of the candidate routes.
  static final _slots = Expando<List<EpisodeSlot>>();
  static EpisodeSlot slotFor(VodTitle t, int i) =>
      _slots[t]?[i] ?? slotOf(t.episodes[i].name, series: _serial(t), defaultSeason: _seasonOf(t.name));
  EpisodeSlot episodeFor(VodTitle t, int i) => slotFor(t, i);

  static ({int episode, int? route})? remap(VodTitle before, VodTitle after, int episode, int? route) {
    if (episode < 0 || episode >= before.episodes.length) return null;
    final source = before.episodes[episode];
    if (route != null && (route < 0 || route >= source.routes.length)) return null;
    if (identical(before, after)) return (episode: episode, route: route);
    if (keyOf(before) != keyOf(after) || _cut(before).toLowerCase() != _cut(after).toLowerCase()) return null;
    final slot = slotFor(before, episode);
    final pick = route == null ? null : source.routes[route];
    ({int episode, int? route})? match;
    for (final (i, candidate) in after.episodes.indexed) {
      if (slotFor(after, i) != slot) continue;
      int? line;
      if (pick != null) {
        for (final (r, option) in candidate.routes.indexed) {
          if (option.url != pick.url || option.sourceId != pick.sourceId) continue;
          if (workEdition(option.name).toLowerCase() != workEdition(pick.name).toLowerCase()) continue;
          if (line != null) return null;
          line = r;
        }
        if (line == null) continue;
      }
      if (match != null) return null;
      match = (episode: i, route: line);
    }
    return match;
  }
  bool hasPrivate(VodTitle t) => memberOnly.contains(t.id);
  List<Duration> choices(VodTitle t, int i) {
    final row = book.rows[idFor(t)] as Map?;
    final k = _slotKey(episodeFor(t, i));
    final options = (row?['choices'] as Map?)?[k] as List?;
    return options == null
        ? []
        : [t.episodes[i].resume, ...options.map((dynamic v) => Duration(milliseconds: (v as List)[0] as int))];
  }

  // A search hit can carry private candidates in memory. Only its original
  // public records may cross the persistence boundary into the TVBox store.
  static final _projection = Expando<({List<VodTitle> originals, List<IndexedVideo> files, String key})>();
  static List<VodTitle> originals(VodTitle title) => _projection[title]?.originals ?? [title];
  static String keyOf(VodTitle title) => _projection[title]?.key ?? _identity(title);
  static bool same(VodTitle a, VodTitle b) => keyOf(a) == keyOf(b) || VodBox.sameWork(a, b);
  static List<VodTitle> searchUnion(Iterable<VodTitle> list, CinemaBook book) {
    final rows = list.toList();
    final files = <String, IndexedVideo>{};
    for (final t in rows) {
      for (final item in _projection[t]?.files ?? const <IndexedVideo>[]) {
        files[item.key] = item;
      }
    }
    final merged = VodBox.merge(rows.expand(originals));
    if (files.isEmpty) return merged;
    final p = CinemaProjection(book);
    p.build(merged, files.values.toList(), migrate: false);
    return p.titles;
  }

  void build(List<VodTitle> online, List<IndexedVideo> video, {bool migrate = true}) {
    final local = <LocalMovie>[];
    for (final file in video) {
      if (privateFiles.containsKey('private:${file.key}')) continue;
      final row = LocalMovie.parse(file, history: book);
      if (row == null) continue;
      local.add(row);
      privateFiles['private:${file.key}'] = file;
    }
    final years = <String, Set<String>>{};
    void addYear(String name, bool series, String year, String cut) {
      if (year.isNotEmpty) (years[_titleKey(name, series, '', cut)] ??= {}).add(year);
    }

    final aliases = <String, Set<String>>{};
    for (final t in online) {
      final title = _name(t);
      addYear(title, _serial(t), t.year, _cut(t));
      for (final alias in t.aliases) {
        (aliases[_canonical(_seriesName(alias))] ??= {}).add(title);
      }
    }
    String match(String title) {
      final names = aliases[_canonical(title)];
      return names != null && names.length == 1 ? names.single : title;
    }

    for (final f in local) {
      addYear(match(f.title), f.slot.$1 != 0, f.year, f.edition);
    }
    final grouped = <String, _Group>{};
    _Group group(String name, bool series, String year, String cut) {
      final candidates = years[_titleKey(name, series, '', cut)];
      if (year.isEmpty && candidates != null && candidates.length == 1) {
        year = candidates.single;
      }
      final key = _titleKey(name, series, year, cut);
      return grouped.putIfAbsent(key, () => _Group(key, name, series, year, cut));
    }

    for (final t in online) {
      if (t.episodes.isEmpty) continue;
      group(_name(t), _serial(t), t.year, _cut(t)).public.add(t);
    }
    for (final f in local) {
      final manual = f.file.overrideTitle.isNotEmpty || f.file.naming?['locked'] == true;
      final g = group(manual ? f.title : match(f.title), f.slot.$1 != 0, f.year, f.edition);
      if (manual) g.manualName ??= f.title;
      g.files.add(f);
    }
    if (migrate) book._consolidate(grouped);
    final knownFiles = <String, String>{};
    for (final entry in book.rows.entries) {
      for (final key in ((entry.value as Map)['files'] as List? ?? const [])) {
        knownFiles[key as String] = entry.key;
      }
    }
    for (final g in grouped.values) {
      final previous = g.files.map((f) => knownFiles[f.file.key]).whereType<String>().toSet();
      final blank = _titleKey(g.name, g.series, '', g.edition);
      String key = g.key;
      if (!book.rows.containsKey(key)) {
        if (previous.length == 1 && !grouped.containsKey(previous.single) && !groups.containsValue(previous.single)) {
          key = previous.single;
        } else if (book.rows.containsKey(blank) && (years[blank]?.length ?? 0) <= 1) {
          key = blank;
        } else if (g.year.isEmpty) {
          final possibles = book.rows.keys.where((k) {
            final parts = jsonDecode(k) as List;
            return parts[0] == _canonical(g.name) && parts[1] == g.series && parts[3] == _normalized(g.edition);
          });
          if (possibles.length == 1) key = possibles.single;
        }
      }
      final primary = g.public.firstOrNull;
      final id = primary?.id ?? 'cinema.${sha256.convert(utf8.encode(key))}';
      groups[id] = key;
      sources[id] = g.public;
      if (g.files.isNotEmpty) memberOnly.add(id);
      if (g.files.isEmpty && g.public.length == 1 && !book.rows.containsKey(key)) {
        titles.add(primary!);
        continue;
      }
      final entries = <EpisodeSlot, VodEpisode>{};
      EpisodeSlot? current;
      var updated = 0;
      for (final t in g.public) {
        for (final (i, e) in t.episodes.indexed) {
          final slot = slotOf(e.name, series: g.series, defaultSeason: _seasonOf(t.name));
          if (i == t.last && t.updatedAt >= updated) {
            updated = t.updatedAt;
            current = slot;
          }
          if (entries[slot] case final previous?) {
            for (final r in e.routes) {
              if (!previous.routes.any((v) => v.url == r.url)) previous.routes.add(r);
            }
          } else {
            final first = e.routes.first;
            entries[slot] = VodEpisode(
              e.name,
              first.url,
              position: e.position,
              duration: e.duration,
              subtitle: e.subtitle,
              primary: first.name,
              sourceId: first.sourceId,
              sourceName: first.sourceName,
              pinned: e.pinned,
              route: e.route,
              alternatives: e.routes.skip(1).toList(),
            );
          }
          if (migrate && e.duration > 0 && g.files.isNotEmpty) {
            book.mark(
              key,
              slot,
              Duration(milliseconds: e.position),
              Duration(milliseconds: e.duration),
              stamp: t.updatedAt,
            );
          }
        }
      }
      for (final f in g.files) {
        final file = f.file;
        if (migrate && file.total == Duration.zero && file.position > Duration.zero) {
          book.mark(key, f.slot, file.position, Duration.zero, file: file.key, stamp: 100000 - file.rank);
        } else if (migrate && file.total > Duration.zero) {
          book.mark(key, f.slot, file.position, file.total, file: file.key, stamp: 100000 - file.rank);
        }
        final e = entries[f.slot];
        final url = 'private:${file.key}';
        if (e == null) {
          entries[f.slot] = VodEpisode('', url, primary: f.quality);
        } else if (!e.routes.any((r) => r.url == url)) {
          e.routes.add(VodRoute(f.quality, url));
        }
      }
      final row = book.rows[key] as Map?;
      if (migrate && row != null && g.files.isNotEmpty) {
        final ids = (row['files'] ??= <String>[]) as List;
        for (final f in g.files) {
          if (!ids.contains(f.file.key)) {
            ids.add(f.file.key);
            book.dirty = true;
          }
        }
      }
      final keys =
          entries.keys.toList()..sort((a, b) {
            final s = a.$1.compareTo(b.$1);
            if (s != 0) return s;
            if (a.$2 == 0 && b.$2 == 0) {
              final aDate = a.$3.contains('期'), bDate = b.$3.contains('期');
              if (aDate != bDate) return aDate ? -1 : 1;
              if (aDate) return a.$3.compareTo(b.$3);
            }
            if (a.$2 == 0 || b.$2 == 0) return b.$2.compareTo(a.$2);
            return a.$2.compareTo(b.$2);
          });
      episodeIds[id] = keys;
      final many = keys.any((k) => k.$1 > 1);
      final episodes = <VodEpisode>[];
      final stamp = row?['updated'] as int? ?? 0;
      for (final slot in keys) {
        final e = entries[slot]!;
        final label = _slotKey(slot);
        if (row?['last'] == label && stamp >= updated) current = slot;
        final bookmark = (row?['progress'] as Map?)?[label] as List?;
        if (bookmark != null) {
          e.position = bookmark[0] as int;
          e.duration = bookmark[1] as int;
        }
        bool ready(VodRoute route) => privateFiles[route.url]?.available ?? true;
        final index = e.routes.indexWhere(
          (r) => ready(r) && bookmark?[2] != null && r.url == 'private:${bookmark?[2]}',
        );
        final local = e.routes.indexWhere((r) => ready(r) && privateFiles.containsKey(r.url));
        if (index >= 0) {
          e.route = index;
        } else if (local >= 0 && !e.pinned && (bookmark == null || bookmark[2] != null)) {
          e.route = local;
        }
        if (!ready(e.routes[e.route])) {
          final i = e.routes.indexWhere(ready);
          if (i >= 0) e.route = i;
        }
        final first = e.routes.first;
        episodes.add(
          VodEpisode(
            _label(slot, many),
            first.url,
            primary: first.name,
            sourceId: first.sourceId,
            sourceName: first.sourceName,
            alternatives: e.routes.skip(1).toList(),
            route: e.route,
            pinned: e.pinned,
            position: e.position,
            duration: e.duration,
            subtitle: e.subtitle,
          ),
        );
      }
      final title = g.manualName ?? cleanWorkTitle(g.name);
      if (g.public.isEmpty && g.manualName == null && g.files.isNotEmpty) {
        final reason = shelfExclusion(
          title,
          unidentified: g.files.every((f) => f.file.naming?['unidentified'] == true),
        );
        if (reason != null) shelfExclusions[id] = reason;
      }
      final name = g.edition.isEmpty ? title : '$title · ${g.edition}';
      final skip = row?['skip'] as List?;
      final output = VodTitle(
        name,
        episodes,
        id: id,
        category: g.series ? '剧集' : '电影',
        year: g.year,
        rating: primary?.rating ?? '',
        poster: primary?.poster,
        description: primary?.description ?? '',
        origins: {for (final t in g.public) ...t.origins},
        aliases:
            {
              for (final t in g.public) ...[t.name, ...t.aliases],
              for (final f in g.files) f.title,
              ...workAliases(g.name),
            }.toList(),
        favorite: row?['favorite'] as bool? ?? g.public.any((t) => t.favorite),
        seenEpisodes: row?['seen'] as int? ?? primary?.seenEpisodes ?? 0,
        updatedAt: stamp > updated ? stamp : updated,
        last: current == null ? 0 : keys.indexOf(current).clamp(0, keys.length - 1),
        introSeconds: skip?[0] as int? ?? primary?.introSeconds ?? 0,
        endingSeconds: skip?[1] as int? ?? primary?.endingSeconds ?? 0,
      );
      _slots[output] = keys;
      _projection[output] = (originals: g.public, files: g.files.map((f) => f.file).toList(), key: key);
      titles.add(output);
    }
  }
}
