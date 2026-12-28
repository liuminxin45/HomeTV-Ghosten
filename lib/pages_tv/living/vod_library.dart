import 'dart:async';
import 'dart:convert';

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'episode_order.dart';
import 'media_text.dart';
import 'open_feed.dart';
import 'trial.dart';
import 'work_identity.dart';

export 'episode_order.dart' show EpisodeNumber, episodeNumber;

part 'vod_feed.dart';
part 'vod_box.dart';
part 'vod_box_search.dart';
part 'vod_sync.dart';
part 'vod_storage.dart';

class VodRoute {
  const VodRoute(this.name, this.url, {this.sourceId = '', this.sourceName = ''});
  final String name;
  final String url;
  final String sourceId;
  final String sourceName;
  String get label =>
      sourceName.isEmpty || sourceName == name
          ? name
          : name == '默认'
          ? sourceName
          : '$sourceName · $name';

  List<String> toJson() => [
    name,
    url,
    if (sourceId.isNotEmpty) ...[sourceId, sourceName],
  ];
}

class VodEpisode {
  VodEpisode(
    this.name,
    String url, {
    this.position = 0,
    this.duration = 0,
    this.subtitle,
    this.route = 0,
    this.pinned = false,
    String primary = '默认',
    String sourceId = '',
    String sourceName = '',
    List<VodRoute> alternatives = const [],
  }) : routes = [VodRoute(primary, url, sourceId: sourceId, sourceName: sourceName), ...alternatives];

  factory VodEpisode.fromJson(List<dynamic> e) => VodEpisode(
    e[0] as String,
    e[1] as String,
    position: e[2] as int,
    duration: e[3] as int,
    subtitle: e.length > 4 ? e[4] as String? : null,
    pinned: e.length > 8 && e[8] == true,
    route: e.length > 5 ? e[5] as int : 0,
    primary: e.length > 6 ? e[6] as String : '默认',
    sourceId: e.length > 9 ? e[9] as String : '',
    sourceName: e.length > 10 ? e[10] as String : '',
    alternatives:
        e.length > 7
            ? [
              for (final a in (e[7] as List<dynamic>).cast<List<dynamic>>())
                VodRoute(
                  a[0] as String,
                  a[1] as String,
                  sourceId: a.length > 2 ? a[2] as String : '',
                  sourceName: a.length > 3 ? a[3] as String : '',
                ),
            ]
            : const [],
  );

  final String name;
  final String? subtitle;
  final List<VodRoute> routes;
  int route;
  bool pinned;
  String get url => routes[route].url;
  int position;
  int duration;
  // Only the encrypted member ledger persists explicit overrides.
  bool? watchedOverride;
  bool get watched => watchedOverride ?? (duration > 0 && position >= duration);
  Duration get resume => Duration(milliseconds: watched || (duration > 0 && position >= duration) ? 0 : position);
  double get progress => duration > 0 && position < duration ? (position / duration).clamp(0.0, 1.0) : 0;
  String get status {
    if (watched) return '已看完';
    if (position <= 0) return '未观看';
    return '看到 ${resume.inMinutes} 分 ${resume.inSeconds % 60} 秒';
  }

  List<Object?> toJson() => [
    name,
    routes.first.url,
    position,
    duration,
    if (subtitle != null || routes.length > 1 || routes.first.sourceId.isNotEmpty || pinned) ...[
      subtitle,
      route,
      routes.first.name,
      routes.skip(1).toList(),
      if (pinned || routes.first.sourceId.isNotEmpty) pinned,
      if (routes.first.sourceId.isNotEmpty) ...[routes.first.sourceId, routes.first.sourceName],
    ],
  ];
}

Map<String, String> _legacyOrigin(String? id) {
  if (id == null || !id.contains(':')) return const {};
  return {id.split(':').first: id};
}

class VodTitle {
  VodTitle(
    this.name,
    this.episodes, {
    this.id = '',
    this.poster,
    this.category = '',
    this.year = '',
    this.rating = '',
    this.description = '',
    this.info = const {},
    this.aliases = const [],
    this.origins = const {},
    this.favorite = false,
    this.seenEpisodes = 0,
    this.updatedAt = 0,
    this.last = 0,
    this.introSeconds = 0,
    this.endingSeconds = 0,
  });

  factory VodTitle.fromJson(Map<String, dynamic> map) {
    final episodes = (map['episodes'] as List<dynamic>).cast<List<dynamic>>();
    return VodTitle(
      map['name'] as String,
      [for (final e in episodes) VodEpisode.fromJson(e)],
      id: map['id'] as String? ?? '',
      poster: map['poster'] as String?,
      category: map['category'] as String? ?? '',
      year: map['year'] as String? ?? '',
      rating: map['rating'] as String? ?? '',
      description: map['description'] as String? ?? '',
      info: (map['info'] as Map<String, dynamic>? ?? const <String, dynamic>{}).cast<String, String>(),
      aliases: (map['aliases'] as List<dynamic>? ?? const []).cast<String>(),
      origins:
          map['origins'] is Map ? (map['origins'] as Map).cast<String, String>() : _legacyOrigin(map['id'] as String?),
      seenEpisodes: map['seenEpisodes'] as int? ?? 0,
      favorite: map['favorite'] as bool? ?? false,
      updatedAt: map['updatedAt'] as int? ?? 0,
      last: map['last'] as int,
      introSeconds: (map['introSeconds'] as int? ?? 0).clamp(0, 300),
      endingSeconds: (map['endingSeconds'] as int? ?? 0).clamp(0, 300),
    );
  }

  final String name;
  final List<VodEpisode> episodes;
  final String id;
  final String? poster;
  final String category;
  final String year;
  final String rating;
  final String description;
  final Map<String, String> info;
  final List<String> aliases;
  final Map<String, String> origins;
  bool favorite;
  int seenEpisodes;
  int get newCount => favorite && seenEpisodes > 0 ? max(0, episodes.length - seenEpisodes) : 0;
  bool get hasUpdate => newCount > 0;
  void toggleFavorite() {
    favorite = !favorite;
    seenEpisodes = favorite ? episodes.length : 0;
  }

  int updatedAt;
  bool get subscribed => id.isNotEmpty;
  bool canAdvance(int index) {
    if (index < 0 || index + 1 >= episodes.length) return false;
    return consecutiveEpisodes(episodes[index].name, episodes[index + 1].name);
  }

  static final _structuralLabel = RegExp(
    r'\d|第[零〇一二三四五六七八九十百两]+[季集话話期]|正片|预告|花絮|特辑|番外|先导|片段|幕后|上下集|trailer|special|teaser|extras?',
    caseSensitive: false,
  );

  int get resumeIndex {
    if (!episodes[last].watched || last + 1 >= episodes.length) return last;
    if (canAdvance(last)) return last + 1;
    // A named anthology can suggest the next selection. Never auto-play
    // across unknown labels, an episode gap, or a season boundary.
    if (episodes.every((e) => e.name.trim().isNotEmpty && !_structuralLabel.hasMatch(e.name))) return last + 1;
    return last;
  }

  int? get missingNext {
    if (!series || !episodes[last].watched || canAdvance(last)) return null;
    final current = episodeNumber(episodes[last].name);
    if (current == null) return null;
    for (final e in episodes) {
      final n = episodeNumber(e.name);
      if (n != null && n.season == current.season && n.number > current.number + 1) return current.number + 1;
    }
    return null;
  }

  bool get nextSeason {
    if (!series || !episodes[last].watched || canAdvance(last)) return false;
    final current = episodeNumber(episodes[last].name);
    if (current == null) return false;
    return episodes.any((e) => (episodeNumber(e.name)?.season ?? -1) > current.season);
  }

  String get genre => category.isNotEmpty ? category : (series ? '电视剧' : '电影');
  int last;
  int introSeconds;
  int endingSeconds;
  bool get series => episodes.length > 1 || const ['剧集', '电视剧', '连续剧'].contains(category);

  Duration startFor(int index) {
    final episode = episodes[index];
    if (!series || episode.resume > Duration.zero) return episode.resume;
    final intro = Duration(seconds: introSeconds);
    if (episode.duration > 0 && episode.duration <= intro.inMilliseconds) return Duration.zero;
    return intro;
  }

  Map<String, Object?> toJson() => {
    'name': name,
    'poster': poster,
    if (subscribed) ...{
      'id': id,
      'category': category,
      'year': year,
      'rating': rating,
      'description': description,
      if (info.isNotEmpty) 'info': info,
      if (aliases.isNotEmpty) 'aliases': aliases,
      if (origins.isNotEmpty) 'origins': origins,
      'favorite': favorite,
      if (seenEpisodes > 0) 'seenEpisodes': seenEpisodes,
      'updatedAt': updatedAt,
    },
    'last': last,
    'episodes': episodes,
    'introSeconds': introSeconds,
    'endingSeconds': endingSeconds,
  };
}

/// A title can be given on its own first line or before the first link.
VodTitle parseVod(String value) {
  final lines = const LineSplitter().convert(value).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
  final marker = RegExp(r'https?://', caseSensitive: false);
  final links = <String>{};
  final episodes = <VodEpisode>[];
  String? title;
  String? poster;
  for (final (i, line) in lines.indexed) {
    final split = line.indexOf(marker);
    if (i == 0 && split < 0 && !line.contains('://')) {
      title = line;
      continue;
    }
    final part = split < 0 ? '' : line.substring(split);
    final uri = Uri.tryParse(part);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        part.contains(RegExp(r'\s')) ||
        part.length > 8192 ||
        line.substring(0, split).contains('://')) {
      throw FormatException('第 ${i + 1} 行请填写单个 HTTPS 直链，地址中不能含账号或密码。');
    }
    final label = line.substring(0, split).replaceFirst(RegExp(r'[\s,，|：:]+$'), '');
    if (label == '海报') {
      poster = uri.toString();
      continue;
    }
    if (!links.add(uri.toString())) throw FormatException('第 ${i + 1} 行重复了之前的播放地址。');
    if (title == null && episodes.isEmpty && label.isNotEmpty) title = label;
    episodes.add(VodEpisode(label.isEmpty || label == title ? '第 ${episodes.length + 1} 集' : label, uri.toString()));
  }
  if (episodes.isEmpty) throw const FormatException('请填写片名和至少一个 HTTPS 直链。');
  if (title == null || title.isEmpty || title.length > 100) throw const FormatException('请填写 1 至 100 字的片名。');
  return VodTitle(title, episodes, poster: poster);
}

/// Keep private links, lists and episode positions in the same member record.
class VodLibrary {
  VodLibrary(String member) : key = 'vod.v1.${base64Url.encode(utf8.encode(member)).replaceAll('=', '')}';

  static const _vault = MethodChannel('living/vault');
  final String key;
  // Use a different vault entry so the home page never needs to open manual links.
  String get _publicKey => key.replaceFirst('vod.v1.', 'vod.pub.');
  final sources = <VodSource>[];
  Iterable<VodTitle> get online => sources.expand((s) => s.titles);
  static Future<List<VodTitle>> publicTitles(String member) async {
    final library = VodLibrary(member);
    await library.loadSources();
    return library.online.toList();
  }

  static Future<void> togglePublicFavorite(String member, String id) async {
    final library = VodLibrary(member);
    await library.editSources(() {
      final merged = VodBox.merge(library.online).firstWhere((t) => t.id == id || t.origins.containsValue(id));
      final title = VodBox.retain(library.sources, merged);
      title.toggleFavorite();
      return true;
    });
  }

  static Future<void> clearPublicHistory(String member) async {
    final library = VodLibrary(member);
    await library.editSources(() {
      for (final t in library.online) {
        t.last = 0;
        t.updatedAt = 0;
        for (final e in t.episodes) {
          e.position = 0;
          e.duration = 0;
        }
      }
      return true;
    });
  }

  /// Serialize the read/modify/write boundary as well as vault writes.
  /// A save queued during decode invalidates the read. No await separates
  /// the checked revision, the edit and reserving the new revision.
  Future<bool> editSources(bool Function() edit) async {
    while (true) {
      final revision = _edits[_publicKey];
      await loadSources();
      if (revision != _edits[_publicKey]) continue;
      if (!edit()) return false;
      await saveSources();
      return true;
    }
  }

  /// Split merged search views by subscription. Only responding, still
  /// configured sites contribute. Never copy a stale search bookmark over
  /// the user's more recent selection, history or favourite.
  bool retainSearch(Iterable<VodTitle> records) {
    final sites = {for (final s in sources) s.id: s};
    var changed = false;
    for (final record in records) {
      if (record.episodes.any((e) => e.routes.any((r) => r.url.startsWith('private:')))) continue;
      final origins = record.origins.isEmpty ? _legacyOrigin(record.id) : record.origins;
      for (final origin in origins.entries) {
        final site = sites[origin.key];
        if (site == null || !origin.value.startsWith('${site.id}:')) continue;
        final old = site.titles.where((t) => t.id == origin.value).firstOrNull;
        final next = _stationTitle(record, site.id, origin.value, old, site.name);
        if (next == null) continue;
        if (old != null) {
          next.updatedAt = 0;
          _restoreTitle(next, old);
        }
        VodBox.retain([site], next);
        changed = true;
      }
    }
    return changed;
  }

  Future<void> loadSources() async {
    await _pending[_publicKey];
    final raw = await _vault.invokeMethod<String>('read', _publicKey);
    final snapshot =
        raw == null
            ? <VodSource>[]
            : raw.length > 32768
            ? await compute(_decodeSources, raw)
            : _decodeSources(raw);
    sources
      ..clear()
      ..addAll(snapshot);
  }

  // Serialize saves even when the user changes episodes while a large
  // encrypted snapshot is being written. A failed save never poisons later ones.
  static final _pending = <String, Future<void>>{};

  static final _edits = <String, int>{};
  Future<void> saveSources() {
    _edits[_publicKey] = (_edits[_publicKey] ?? 0) + 1;
    final next = (_pending[_publicKey] ?? Future<void>.value()).then((_) async {
      if (sources.isEmpty) {
        await _vault.invokeMethod<void>('delete', _publicKey);
        return;
      }
      final value =
          online.length > 50 || online.any((t) => t.episodes.length > 50 || t.origins.length > 1)
              ? await compute(_encodeSources, sources)
              : _encodeSources(sources);
      await _vault.invokeMethod<void>('write', {'key': _publicKey, 'value': value});
    });
    final done = next.catchError((Object _) {});
    _pending[_publicKey] = done;
    unawaited(
      done.then((_) {
        if (_pending[_publicKey] == done) _pending.remove(_publicKey);
      }),
    );
    return next;
  }

  final titles = <VodTitle>[];
  bool autoplay = true;

  Future<void> load() async {
    final raw = await _vault.invokeMethod<String>('read', key);
    if (raw == null) {
      titles.clear();
      autoplay = true;
      return;
    }
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final items = (data['titles'] as List<dynamic>).cast<Map<String, dynamic>>().map(VodTitle.fromJson).toList();
    if (items.any((item) => item.last < 0 || item.last >= item.episodes.length)) {
      throw const FormatException('片单记录不完整。');
    }
    autoplay = data['autoplay'] as bool;
    titles
      ..clear()
      ..addAll(items);
  }

  Future<void> save() async {
    if (titles.isEmpty && autoplay) {
      await _vault.invokeMethod<void>('delete', key);
      return;
    }
    final value = jsonEncode({'autoplay': autoplay, 'titles': titles});
    if (utf8.encode(value).length > 3 * 1024 * 1024) throw const FormatException('本地列表已满。');
    await _vault.invokeMethod<void>('write', {'key': key, 'value': value});
  }
}
