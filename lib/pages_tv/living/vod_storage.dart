part of 'vod_library.dart';

// A merged title is a view. The vault must be able to refresh and remove
// each contributing site by its own content id, even if the user played
// a different site's stream. Split the view only when writing a snapshot.
List<VodSource> _stationViews(List<VodSource> sources) {
  final changes = <String, Map<String, VodTitle>>{};
  final stations = {for (final s in sources) s.id: s};
  for (final source in sources) {
    for (final title in source.titles) {
      if (title.origins.length < 2) continue;
      for (final origin in title.origins.entries) {
        final site = stations[origin.key];
        if (site == null || !origin.value.startsWith('${site.id}:')) continue;
        final previous = site.titles.where((t) => t.id == origin.value).firstOrNull;
        final entry = _stationTitle(title, site.id, origin.value, previous, site.name);
        if (entry != null) (changes[site.id] ??= {})[entry.id] = entry;
      }
    }
  }
  if (changes.isEmpty) return sources;
  return sources.map((site) {
    final updates = changes[site.id];
    if (updates == null) return site;
    final entries = {for (final t in site.titles) t.id: t};
    final added = updates.keys.where((id) => !entries.containsKey(id)).toList();
    entries.addAll(updates);
    final retained = {...site.retained, ...added};
    while (retained.length > 64) {
      final old =
          retained
              .where(
                (id) =>
                    !site.followed.contains(id) &&
                    !updates.containsKey(id) &&
                    !(entries[id]?.favorite ?? false) &&
                    (entries[id]?.updatedAt ?? 0) == 0,
              )
              .firstOrNull;
      if (old == null) break;
      retained.remove(old);
      entries.remove(old);
    }
    return VodSource._(
        site.id,
        site.address,
        site.name,
        entries.values.toList(),
        site.pages,
        site.pageCount,
        cms: site.cms,
        searchable: site.searchable,
        searchOnly: site.searchOnly,
      )
      ..detailCursor = site.detailCursor
      ..stale = site.stale
      ..checkedAt = site.checkedAt
      ..followed.addAll(site.followed)
      ..retained.addAll(retained);
  }).toList();
}

VodTitle? _stationTitle(VodTitle title, String siteId, String id, VodTitle? previous, [String? siteName]) {
  final episodes = <VodEpisode>[];
  var last = -1;
  final old = {
    if (previous != null)
      for (final e in previous.episodes) _episodeKey(e.name): e,
  };
  for (final (i, e) in title.episodes.indexed) {
    final routes = e.routes.where((r) => r.sourceId == siteId || r.sourceId.isEmpty && title.id == id).toList();
    if (routes.isEmpty) continue;
    final choice = routes.indexWhere((r) => r.url == e.url);
    final prior = old[_episodeKey(e.name)];
    if (i == title.last) last = episodes.length;
    episodes.add(
      VodEpisode(
        e.name,
        routes.first.url,
        primary: routes.first.name,
        sourceId: siteId,
        sourceName: siteName ?? routes.first.sourceName,
        alternatives: routes.skip(1).toList(),
        route: choice < 0 ? 0 : choice,
        pinned: choice >= 0 && e.pinned,
        position: e.position,
        duration: e.duration,
        subtitle: prior?.subtitle ?? (title.id == id ? e.subtitle : null),
      ),
    );
  }
  if (episodes.isEmpty) return null;
  final name = previous?.name ?? title.name;
  return VodTitle(
    name,
    episodes,
    id: id,
    year: title.year,
    category: previous?.category ?? title.category,
    description: previous?.description ?? title.description,
    poster: previous?.poster ?? title.poster,
    rating: previous?.rating ?? title.rating,
    info: previous?.info ?? title.info,
    aliases: ({...title.aliases, title.name, ...?previous?.aliases}..remove(name)).toList(),
    origins: {siteId: id},
    last: max(last, 0),
    updatedAt: last < 0 ? 0 : title.updatedAt,
    favorite: title.favorite,
    seenEpisodes: title.seenEpisodes,
    introSeconds: title.introSeconds,
    endingSeconds: title.endingSeconds,
  );
}
