part of 'quark_api.dart';

/// The special-purpose follow path is intentionally separate from an owner's
/// bulk "save this share" request. A model never chooses a drive ID or token.
final class FollowEpisode {
  const FollowEpisode(this.title, this.year, this.season, this.episode, {required this.save, required this.work});
  final String title, work;
  final int year, season, episode;
  final bool save;
  static final _multi = RegExp(r'合集|总目录|短剧包|加群|广告|推广|花絮|预告|解说|片花|番外|抢先看|剪辑|速看|影评|sample|trailer', caseSensitive: false);
  static final _season = RegExp(r'(?:第\s*(\d{1,3})\s*季|(?<![a-z])s(?:eason)?\s*(\d{1,3})(?!\d))', caseSensitive: false);
  static final _number = RegExp(r'(?:第\s*(\d{1,4})\s*[集话]|(?<![a-z])ep?\s*(\d{1,4})(?!\d))', caseSensitive: false);
  static final _bare = RegExp(r'^(\d{1,3})(?:[ ._-]*(?:1080p?|2160p?|4k|720p?|国语|中字|高清|超清))*$', caseSensitive: false);
  static final _year = RegExp(r'(?<!\d)(19\d\d|20\d\d)(?!\d)');
  static String _label(String x) => simplifiedMedia(
    normalizeMediaText(x),
  ).replaceAllMapped(RegExp(r'第\s*([零一二三四五六七八九十百两]+)\s*([集季话])'), (m) => '第${mediaOrdinal(m[1])}${m[2]}');
  static String _norm(String x) => _label(x).toLowerCase().replaceAll(RegExp(r'[\s.·_\-【】\[\]《》()（）:：]+'), '');
  bool folder(String name) => !_multi.hasMatch(name) && !_unsafe.hasMatch(name);
  // Only the explicit rescue protocol represents a feature as 0/0. A missing
  // season or episode on its own must never widen an episodic search.
  static int preference(String label) {
    final name = label.toUpperCase();
    final demanding = RegExp(r'REMUX|8K|AV1|DOLBY[ ._-]?VISION').hasMatch(name);
    if (demanding) return -1;
    if (RegExp(r'1080P?|全高清').hasMatch(name)) return 3;
    if (RegExp(r'2160P?|4K').hasMatch(name)) return 2;
    if (RegExp(r'720P?').hasMatch(name)) return 1;
    return 0;
  }

  bool get movie => season == 0 && episode == 0;
  bool get valid =>
      title.trim().isNotEmpty &&
      year >= 0 &&
      year <= 2100 &&
      (movie || season >= 1 && season <= 999 && episode >= 1 && episode <= 9999);

  static final _filmTag = RegExp(
    r'(?:(19\d\d|20\d\d)年?|正片|电影|完整版|加长版|高清|超清|蓝光|原盘|原声|'
    r'国粤双语|国语|粤语|英语|中字|简中|繁中|中英双字|中文字幕|双语字幕|'
    r'2160p|1080p|720p|4k|8k|uhd|fhd|hdr10\+?|hdr|sdr|dovi|dolbyvision|'
    r'webdl|webrip|bluray|bdrip|remux|h26[45]|x26[45]|hevc|av1|10bit|aac|atmos|dts)',
  );

  bool _matchesFilm(List<String> parents, String stem, String name) {
    // Only consume a complete known technical tag after the exact title.
    // In particular bare numbers are sequels, not episode hints for a movie.
    int? edition = year == 0 ? null : year;
    bool tags(String text) {
      var i = 0;
      while (i < text.length) {
        final match = _filmTag.matchAsPrefix(text, i);
        if (match == null) return false;
        final date = match[1];
        if (date != null) {
          if (edition != null && edition != int.parse(date)) return false;
          edition = int.parse(date);
        }
        i = match.end;
      }
      return true;
    }

    var owner = false;
    for (final part in parents) {
      final normalized = _norm(part);
      if (normalized.startsWith(name)) {
        if (!tags(normalized.substring(name.length))) return false;
        owner = true;
      } else if (normalized != '视频' && !tags(normalized)) {
        return false;
      }
    }
    final file = _norm(stem);
    if (file.startsWith(name)) return tags(file.substring(name.length));
    // A generic main-feature filename needs an unambiguous named parent.
    return owner && file.startsWith('正片') && tags(file.substring(2));
  }

  bool matches(List<String> parents, QuarkItem file) {
    if (!valid || !file.video || file.size < 1024 * 1024 || !QuarkTransfers.indexable(file)) return false;
    final raw = file.name.substring(0, file.name.lastIndexOf('.'));
    final stem = _label(raw);
    if (specialMediaReason(stem, parents) != null || !folder(movie ? raw : stem) || !parents.every(folder)) {
      return false;
    }
    final chain = [...parents.map(_label), stem];
    final name = _norm(title);
    if (name.isEmpty) return false;
    if (movie) return _matchesFilm(parents, stem, name);
    final labels = RegExp(
      r'^(?:第\d+[季集话]|s(?:eason)?\d+|ep?\d+|(?:19|20)\d\d|全\d+[集季话]?|更新至?\d+[集话]?|4k|1080p|2160p|国语|中字|高清|超清|[0-9]{1,3}$)*$',
      caseSensitive: false,
    );
    bool sameWork(String part) {
      final norm = _norm(part);
      return norm.startsWith(name) && labels.hasMatch(norm.substring(name.length));
    }

    // Apply the same boundary at every level so the parent cannot validate a spin-off.
    final owner = chain.indexWhere(sameWork);
    if (owner < 0) return false;
    for (var i = owner + 1; i < chain.length - 1; i++) {
      final inner = chain[i];
      if (!sameWork(inner) &&
          !RegExp(
            r'^(?:第?\d+季|s(?:eason)?\s*\d+|正片|剧集|视频|4k|1080p?|2160p?|国语|中字|高清|超清)$',
            caseSensitive: false,
          ).hasMatch(inner)) {
        return false;
      }
    }
    final path = chain.join(' ');
    if (year != 0 && _year.allMatches(path.replaceAll(title, '')).any((m) => int.parse(m[1]!) != year)) return false;
    final numbers = _season.allMatches(path).map((m) => int.parse(m[1] ?? m[2]!)).toSet();
    if (numbers.any((s) => s != season) || (numbers.isEmpty && season != 1)) return false;
    final matches = _number.allMatches(stem).toList();
    if (matches.length > 1 ||
        (matches.isNotEmpty &&
            RegExp(r'^\s*[-~～至、+&]\s*\d{1,4}(?!\d|[pPkK])').hasMatch(stem.substring(matches.first.end)))) {
      return false;
    }
    if (matches.isNotEmpty) {
      final m = matches.single;
      final prefix = stem.substring(0, m.start);
      final clean = _norm(prefix.replaceAll(_season, '').replaceAll(_year, ''));
      if (clean.isNotEmpty && clean != name) return false;
      return int.parse(m[1] ?? m[2]!) == episode;
    }
    final bare = _bare.firstMatch(stem.trim()) ?? _bare.firstMatch(_norm(stem).replaceFirst(name, ''));
    return bare != null && int.parse(bare[1]!) == episode;
  }
}

extension _FindEpisode on QuarkApi {
  Future<QuarkSelection> _reviewEpisode(String code, String token, FollowEpisode target, bool Function() active) async {
    final folders = <(String, List<String>)>[('0', [])];
    final seen = <String>{};
    var budget = 18;
    var truncated = false;
    const incomplete = QuarkFailure('未完成目录核对', followIssue: 'incomplete_listing');
    for (var i = 0; i < folders.length && i < 12; i++) {
      final (parent, parents) = folders[i];
      var visited = 0;
      int? total;
      for (var page = 1; ; page++) {
        if (!active()) throw _unavailable;
        if (--budget < 0) throw incomplete;
        final response = await _request(
          _drive('share/sharepage/detail', {
            'pwd_id': code,
            'stoken': token,
            'pdir_fid': parent,
            'force': '0',
            '_page': '$page',
            '_size': '50',
            '_fetch_banner': '0',
            '_fetch_share': '0',
            '_fetch_total': '1',
            '_sort': 'file_type:asc,file_name:asc',
            'ver': '2',
          }),
        );
        final data = response['data'], meta = response['metadata'];
        final rows = data is _Object ? data['list'] : null;
        final count = meta is _Object ? _number(meta['_total']) : null;
        if (count == null ||
            count < 0 ||
            (total != null && total != count) ||
            rows is! List ||
            rows.length != (count - visited).clamp(0, 50)) {
          throw _invalid;
        }
        total = count;
        QuarkSelection? best;
        for (final row in rows) {
          if (row is! _Object) throw _invalid;
          final fid = _text(row['fid']), name = _text(row['file_name']);
          if (!_fileId.hasMatch(fid) || fid == '0' || !seen.add(fid) || name.isEmpty || name.length > 300) {
            throw _invalid;
          }
          if (parent != '0' && row['pdir_fid'] != null && _text(row['pdir_fid']) != parent) throw _invalid;
          visited++;
          if (row['dir'] == true || _number(row['file_type']) == 0) {
            if (!target.folder(name)) continue;
            if (parents.length < 4 && folders.length < 12) {
              folders.add((fid, [...parents, name]));
            } else {
              truncated = true;
            }
          } else if (target.matches(parents, QuarkItem(fid, name, folder: false, size: _number(row['size']) ?? 0))) {
            final receipt = _text(row['share_fid_token']);
            if (receipt.isEmpty || receipt.length > 4096) throw _invalid;
            if (best == null || FollowEpisode.preference(name) > FollowEpisode.preference(best.singleName)) {
              best = QuarkSelection._(code, token, [fid], [receipt], false, name, parent);
            }
          }
        }
        if (best != null) return best;
        if (visited >= count) break;
      }
    }
    if (truncated) throw incomplete;
    throw const QuarkFailure('未核实到目标正片', unavailable: true, followIssue: 'no_episode');
  }
}
