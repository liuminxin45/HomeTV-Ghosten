part of 'library.dart';

// This projection never changes a work ID, route, file name, lookup key or resume slot.
final _versionSuffix = RegExp(r'(?:\s*-\s*Edition|\d{2,3}分钟版)(?:\s*·\s*Extended)?$', caseSensitive: false);
final _sourceRating = RegExp(r'资源|采集|播放|影视站|线路|接口|360|(?:^|[.])(?:zy|cms)\b', caseSensitive: false);
final _actorSplit = RegExp(r'\s*(?:,|，|、|/|／|\||;|；)\s*');
final _assetPath = RegExp(r'^assets/living/[a-zA-Z0-9_-]+\.(?:webp|jpg|png)$');

String _safeVisual(String? value) {
  if (value == null || value.length > 1024) return '';
  if (_assetPath.hasMatch(value) || isCachedVisual(value)) return value;
  if (!value.startsWith('https://')) return '';
  final u = Uri.tryParse(value);
  return u != null && u.host.isNotEmpty && u.userInfo.isEmpty ? value : '';
}

String _display(String name) {
  final match = _versionSuffix.firstMatch(name);
  if (match == null) return name;
  final bare = catalogWorkTitle(name);
  if (bare == name || bare.isEmpty) return name;
  return bare;
}

String _episodeText(VodTitle title, Map<String, String> info) {
  final inv = EpisodeInventory.fromTitle(title, info);
  final current = title.episodes.elementAtOrNull(title.last);
  final slot = current == null ? null : EpisodeInventory.numberOf(current.name);
  if (current != null && slot != null && (current.resume > Duration.zero || current.watched) && inv.newEpisodes == 0) {
    final prefix = slot.season > 1 || inv.multipleSeasons ? '第 ${slot.season} 季 · ' : '看到';
    return '$prefix第 ${slot.number} 集';
  }
  if (inv.newEpisodes == 0 &&
      !inv.complete &&
      inv.contiguous &&
      inv.updated == inv.recorded &&
      inv.updated != null &&
      inv.total != null &&
      inv.updated! < inv.total!) {
    return '更新至 ${inv.recorded} 集';
  }
  return inv.cardLabel(title);
}

String _synopsis(String value) {
  final text = value.trim();
  if (text.startsWith('按确定查看') || text.contains('://') || text.contains('提取码')) return '';
  return text;
}

// Only trusted public release entries may contribute local assets. A manual hide,
// manual source, or ambiguous year never falls through to a different candidate.
void _attachRelease(VodTitle title, Map<String, String> info) {
  final name = catalogWorkTitle(title.name);
  final y = title.year.isEmpty ? info['year'] ?? '' : title.year;
  final row = releaseVisuals[name];
  final single = singleFileArtwork(title);
  if (single != null &&
      row != null &&
      single == 'catalog.360.2.${row['id']}' &&
      row['year'] == '2026' &&
      (y.isEmpty || y == row['year']) &&
      info['source.catalog'] == null &&
      info['poster'] == null &&
      (title.poster ?? '').isEmpty) {
    final poster = _safeVisual(row['poster']);
    if (poster.isNotEmpty) {
      info['poster'] = poster;
      info['source.poster'] = single;
      info['source.catalog'] = single;
    }
    return;
  }
  if (row == null ||
      (y.isNotEmpty && y != row['year']) ||
      !title.series && row['kind'] != 'film' ||
      title.series && row['kind'] == 'film') {
    return;
  }
  final sameSource = info.values.any((value) => value.startsWith('catalog.') && value.endsWith('.${row['id']!}'));
  if (!sameSource && (y.isEmpty || info['catalog'] == null)) return;
  for (final e in row.entries) {
    if (const {'id', 'kind', 'year'}.contains(e.key)) continue;
    // This publicity image includes platform credits and a large title.
    // It is a horizontal card only. Suppress the matching legacy backdrop.
    if (e.key == 'hero' && e.value.endsWith('/653/1633298.jpg')) {
      info['hero'] = '';
      info['source.hero'] = row['id']!;
      continue;
    }
    if (e.key == 'poster' && info['poster'] != null && !sameSource) continue;
    if (const {'description', 'director', 'actors'}.contains(e.key) && (info[e.key] ?? '').isNotEmpty) {
      final previous = info[e.key]!;
      if (!sameSource || previous.length >= e.value.length) continue;
      if (e.key == 'description'
          ? !e.value.startsWith(previous)
          : !e.value.split(_actorSplit).toSet().containsAll(previous.split(_actorSplit))) {
        continue;
      }
    }
    if (e.key == 'rating' && info['ratingSource'] != null && !_sourceRating.hasMatch(info['ratingSource']!)) continue;
    if (e.key == 'ratingSource' && info['source.rating'] != row['id']) continue;
    info[e.key] = e.value;
    if (!e.key.contains('.')) info['source.${e.key}'] = row['id']!;
  }
}
