import 'dart:convert';

import 'package:xml/xml.dart';

import 'cloud_dav.dart';
import 'initials.dart';

/// The wall is a projection of the selected directory, never a second account
/// or copy of playback state. All lookups keep the exact relative media path.
final class CloudEpisode {
  const CloudEpisode(this.file, this.season, this.number);
  final CloudEntry file;
  final int season;
  final int? number;

  String get label => number == null ? file.label : '第 $season 季  ·  第 $number 集';
}

final class CloudTitle {
  CloudTitle(this.name, this.anime, this.cover, this.nfo) : initials = InitialsIndex(name);

  final String name;
  final InitialsIndex initials;
  final bool anime;
  final String? cover;
  final String? nfo;
  final parts = <CloudEpisode>[];

  bool get series => parts.first.number != null;
  String get category =>
      anime
          ? '动漫'
          : series
          ? '电视剧'
          : '电影';
  String get summary => series ? '$category  ·  ${parts.length} 集' : category;
}

final _extensions = ['jpg', 'jpeg', 'png', 'webp'];
final _anime = RegExp(r'(?:^|/)(?:动漫|番剧|国漫|日漫|动画(?:片|电影)?|anime|animation)(?:/|$)', caseSensitive: false);
final _seasonFolder = RegExp(r'^(?:season[ ._-]*|s|第)(\d{1,3}|[一二三四五六七八九十两]+)季?$', caseSensitive: false);
final _part = RegExp(
  r'(?:s(?:eason)?[ ._-]*(\d{1,3})[ ._-]*e(?:p)?[ ._-]*(\d{1,4})'
  r'|(?:^|[ ._\-])(\d{1,2})x(\d{1,4})'
  r'|(?:第(\d{1,3}|[一二三四五六七八九十两]+)季[ ._-]*)?第(\d{1,4}|[一二三四五六七八九十两]+)[集话話]'
  r'|(?:^|[ ._\-\[])(?:ep(?:isode)?|e)[ ._-]*(\d{1,4}))(?!\d)',
  caseSensitive: false,
);
final _standalone = RegExp(r'^(?:\[(\d{1,3})\]|(\d{1,3}))(?:$|[ ._-])');
final _quality = RegExp(
  r'[\s._\[\(\-]+(?:[248]k|(?:480|720|1080|2160)p|uhd|blu-?ray|web[- .]?dl|hdtv|remux|hdr|[hx].?26[45])\b.*$',
  caseSensitive: false,
);
String _clean(String value) =>
    value.replaceFirst(_quality, '').replaceAll(RegExp(r'[._]+'), ' ').replaceFirst(RegExp(r'[\s\-\[]+$'), '').trim();

int? _number(String? raw) {
  if (raw == null) return null;
  final value = int.tryParse(raw);
  if (value != null) return value;
  final parts = raw.replaceAll('两', '二').split('十');
  int digit(String text) => '〇一二三四五六七八九'.indexOf(text);
  if (parts.length > 2 || parts.any((e) => e.length > 1)) return null;
  if (parts.length == 1) return digit(parts.first);
  return (parts.first.isEmpty ? 1 : digit(parts.first)) * 10 + digit(parts.last);
}

String _stem(CloudEntry item) => item.label.substring(0, item.label.lastIndexOf('.'));

final class CloudCatalog {
  CloudCatalog(Iterable<CloudEntry> entries, {String rootName = ''}) {
    final byName = {
      for (final file in entries)
        if (file.sidecar) file.path.toLowerCase(): file.path,
    };
    String? art(String base) {
      for (final suffix in _extensions) {
        final path = byName['$base.$suffix'.toLowerCase()];
        if (path != null) return path;
      }
      return null;
    }

    final folders = <String, int>{};
    final videos = entries.where((e) => e.media && !e.audio).toList();
    for (final item in videos) {
      folders.update(item.parent, (n) => n + 1, ifAbsent: () => 1);
    }
    final groups = <(String, String), CloudTitle>{};
    for (final file in videos) {
      final stem = _stem(file);
      final folder = file.parent;
      final current = folder.isEmpty ? rootName : CloudEntry(folder).label;
      final matchFolder = _seasonFolder.firstMatch(current);
      final base = matchFolder == null || folder.isEmpty ? folder : CloudEntry(folder).parent;
      final owner = base.isEmpty ? rootName : CloudEntry(base).label;
      final match = _part.firstMatch(stem);
      final numbered = match == null && owner.isNotEmpty ? _standalone.firstMatch(stem) : null;
      final episode =
          match != null ? _number(match[2] ?? match[4] ?? match[6] ?? match[7]) : _number(numbered?[1] ?? numbered?[2]);
      final season = _number(match?[1] ?? match?[3] ?? match?[5] ?? matchFolder?[1]) ?? 1;
      final prefix = _clean(stem.substring(0, match?.start ?? numbered?.start ?? stem.length));
      final name =
          prefix.isNotEmpty
              ? prefix
              : episode != null && owner.isNotEmpty
              ? owner
              : stem;
      final key = episode == null ? (file.path, '') : (base, name.toLowerCase());
      final title = groups.putIfAbsent(key, () {
        final path = '$folder$stem';
        final shared = folders[folder] == 1;
        final show = episode != null;
        final cover =
            (show ? art('${base}poster') ?? art('$base$name') : null) ??
            art('$path-poster') ??
            art(path) ??
            (shared || show ? art('${folder}poster') : null);
        final nfo =
            (show ? byName['${base}tvshow.nfo'.toLowerCase()] : null) ??
            byName['$path.nfo'.toLowerCase()] ??
            (shared ? byName['${folder}movie.nfo'.toLowerCase()] : null);
        return CloudTitle(name, _anime.hasMatch('$rootName/$folder'), cover, nfo);
      });
      title.parts.add(CloudEpisode(file, season, episode));
      byPath[file.path] = title;
    }
    for (final title in groups.values) {
      if (title.parts.length < 2) continue;
      title.parts.sort((a, b) {
        final season = a.season.compareTo(b.season);
        if (season != 0) return season;
        final number = a.number!.compareTo(b.number!);
        return number != 0 ? number : a.file.path.compareTo(b.file.path);
      });
    }
    newest.addAll(byPath.values.toList().reversed.toSet());
    all.addAll(groups.values);
    all.sort((a, b) => a.name.compareTo(b.name));
  }

  final all = <CloudTitle>[];
  final newest = <CloudTitle>[];
  final byPath = <String, CloudTitle>{};
}

/// Trust only plain text fields in a same-directory NFO. Never fetch a URL
/// embedded in metadata or send a private title to a public lookup service.
final class CloudInfo {
  const CloudInfo({this.title = '', this.plot = '', this.year = '', this.rating = ''});
  final String title;
  final String plot;
  final String year;
  final String rating;

  static CloudInfo parse(List<int> bytes) {
    if (bytes.length > 128 * 1024) return const CloudInfo();
    try {
      final raw = utf8.decode(bytes);
      if (raw.contains('<!DOCTYPE') || raw.contains('<!ENTITY')) return const CloudInfo();
      final root = XmlDocument.parse(raw).rootElement;
      if (!const {'movie', 'tvshow', 'episodedetails'}.contains(root.name.local)) return const CloudInfo();
      String field(String name, int max) {
        final text = root.getElement(name)?.innerText.trim().replaceAll(RegExp(r'\s+'), ' ') ?? '';
        return text.length > max ? String.fromCharCodes(text.runes.take(max)) : text;
      }

      final year = field('year', 32);
      final rated = root.getElement('ratings')?.getElement('rating');
      final rating = double.tryParse(rated?.getElement('value')?.innerText ?? field('rating', 32));
      final upper = double.tryParse(rated?.getAttribute('max') ?? '10');
      return CloudInfo(
        title: root.name.local == 'episodedetails' ? '' : field('title', 100),
        plot: field('plot', 450),
        year: RegExp(r'^\d{4}$').hasMatch(year) ? year : '',
        rating:
            rating != null && upper != null && rating > 0 && rating <= upper && upper.isFinite
                ? (rating / upper * 10).toStringAsFixed(1)
                : '',
      );
    } on Exception {
      return const CloudInfo();
    }
  }
}
