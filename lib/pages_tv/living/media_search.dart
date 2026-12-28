import 'dart:async';

import 'agent_search.dart';
import 'cinema_catalog.dart';
import 'cloud_library.dart';
import 'cloud_search.dart';
import 'library.dart';
import 'search_provider.dart';
import 'vod_discovery.dart';
import 'vod_library.dart';

/// The UI passes a search term, consumes the initial hits, then listens for
/// replacements. Each query creates independent, cancellable providers.
final class MediaSearch {
  const MediaSearch({this.providers = const [], this.paired = hasTitlePair, this.movies = findPairedMovies});

  final FilmLookup movies;
  final Future<bool> Function(String owner) paired;

  /// Factories must return a fresh public adapter per query. Account-bound
  /// providers use the private scope, never this list.
  final List<SearchProvider<VodTitle> Function()> providers;
  List<SearchProvider<VodTitle>> _extra() => [for (final make in providers) make()];
  bool hasSites(LivingLibrary library) =>
      !library.kids && (providers.isNotEmpty || library.providers.any((s) => s.cms && s.searchable));

  Future<bool> privateAvailable() async => await CloudLibrary.bound() ?? false;

  Future<PrivateSearchProvider> openPrivate() async {
    final index = await CloudLibrary.read();
    if (index == null) throw StateError('disconnected');
    await index.prepare();
    return CloudSearchProvider(index);
  }

  /// Give the route the exact hit the user saw. No provider, AI call or
  /// vault round trip is on the path to the first detail frame.
  Future<Work?> select(LivingLibrary library, Work item, bool Function() active, {SearchSession<Work>? session}) async {
    if (!active() || (session?.closed ?? false)) return null;
    final selected = item.online;
    if (selected == null) return item;
    if (library.kids) return null;
    final local = library.resolve(item);
    if (session == null || !session.enabled) {
      if (identical(local?.online, selected)) return item;
      final profile = library.member;
      bool current() => active() && profile == library.member && !library.kids && session?.closed != true;
      final store = VodLibrary(profile);
      if (await store.editSources(() => current() && store.retainSearch(CinemaProjection.originals(selected))) &&
          current()) {
        await library.refreshPublic(active: current);
      }
      return current() ? library.resolve(item) : null;
    }
    if (!library.networkSearch) return null;
    _SelectedWork(library, item, session, active).start(local?.online);
    return item;
  }

  SearchSession<Work> search(
    LivingLibrary library,
    String text, {
    PrivateSearchProvider? privateIndex,
    bool localOnly = false,
    TitleHint? hint,
  }) {
    final query = text.trim();
    if (privateIndex != null) {
      final files = library.kids ? const <CloudHit>[] : privateIndex.titles(query);
      return SearchSession(
        query,
        [for (final (index, file) in files.indexed) Work.private(file.title, file.path, file.caption, index)],
        const [],
        (items) => items.toList(),
        same,
      );
    }
    final approved = !library.kids && hint?.title == query ? hint : null;
    final aliases = approved?.aliases ?? const <String>[];
    if (!localOnly && library.networkSearch && !library.kids && query.length >= 2) {
      final owner = library.member;
      unawaited(warmQuark(query, owner, () => library.member == owner && library.networkSearch && !library.kids));
    }
    final confirmed = approved == null ? null : ConfirmedWork(approved.title, aliases, approved.year, approved.series);
    final catalog =
        confirmed == null
            ? library.search(query)
            : library.search('').where((work) {
              if (work.isMusic) return false;
              final online = work.online;
              return online == null
                  ? confirmed.acceptsFilm(work.title, work.original, work.year)
                  : confirmed.accepts(online, release: work.year);
            }).toList();
    List<Work> rank(List<Work> list) {
      if (approved == null) return list;
      final exact = <Work>[], others = <Work>[];
      for (final w in list) {
        final match = w.year == approved.year && !w.isMusic && (w.online?.series ?? false) == approved.series;
        (match ? exact : others).add(w);
      }
      return [...exact, ...others];
    }

    final local = query.isEmpty ? {...library.recent.where(catalog.contains), ...catalog}.toList() : catalog;
    return SearchSession(
      query,
      local,
      [
        if (!localOnly && library.networkSearch && query.isNotEmpty)
          for (final provider in VodDiscovery.providers(library.providers, const [], aliases, confirmed))
            _WorkProvider(provider),
        if (!localOnly && library.networkSearch && query.isNotEmpty)
          for (final spelling in [query, ...aliases])
            for (final provider in _extra()) _WorkProvider(provider, spelling, confirmed),
      ],
      (rows) => rank(identical(rows, local) ? local : merge(rows, library.book)),
      same,
      keys: (item) => [item.id, if (item.online case final t?) ...t.origins.values.map((id) => 'subscription:$id')],
    );
  }

  VodDiscovery onDemand(VodLibrary library, String text, {VodSource? site}) {
    final items = site == null ? library.titles.followedBy(library.online) : site.titles;
    return VodDiscovery(
      site == null ? library.sources : [site],
      text,
      MovieIndex(items).search(text),
      additional: site == null ? _extra() : const [],
    );
  }

  static bool same(Work a, Work b) =>
      a.id == b.id || a.online != null && b.online != null && CinemaProjection.same(a.online!, b.online!);

  static List<Work> merge(Iterable<Work> items, [CinemaBook? book]) {
    final rows = items.toList();
    final films = CinemaProjection.searchUnion(rows.map((w) => w.online).whereType<VodTitle>(), book ?? CinemaBook(''));
    final byId = {for (final t in films) t.id: t};
    final owners = {
      for (final t in films)
        for (final id in t.origins.values) id: t.id,
    };
    final names = {
      for (final t in films)
        if (!t.series) (t.name, t.year),
    };
    final result = <Work>[];
    for (final w in rows) {
      final t = w.online;
      if (t == null) {
        if (w.isMusic || !names.contains((w.title, '${w.year}'))) result.add(w);
      } else {
        final merged =
            byId.remove(owners[t.id] ?? t.id) ??
            (t.id.startsWith('cinema.')
                ? byId.remove(byId.values.where((v) => CinemaProjection.same(v, t)).firstOrNull?.id)
                : null);
        if (merged != null) result.add(identical(merged, t) ? w : w.mergedResult(merged));
      }
    }
    return result;
  }
}

/// A single writer coalesces slow sites while the prior projection is in
/// flight. A scan never keeps an obsolete title's position or route index.
final class _SelectedWork {
  _SelectedWork(this.library, this.item, this.session, this.active)
    : profile = library.member,
      revision = library.catalogRevision;

  final LivingLibrary library;
  final Work item;
  final SearchSession<Work> session;
  final bool Function() active;
  final String profile;
  final int revision;
  bool _writing = false;
  VodTitle? _queued;
  final _seen = <(String, String, String)>{};

  bool get _current =>
      !session.closed &&
      active() &&
      profile == library.member &&
      library.networkSearch &&
      (revision == library.catalogRevision || library.isSearchUpdate(session));

  bool _remember(VodTitle hit) {
    var added = false;
    for (final title in CinemaProjection.originals(hit)) {
      for (final episode in title.episodes) {
        for (final route in episode.routes) {
          if (_seen.add((route.sourceId, episode.name, route.url))) added = true;
        }
      }
    }
    return added;
  }

  void start(VodTitle? local) {
    final initial = item.online!;
    if (local != null) _remember(local);
    if (_remember(initial)) {
      final first = _write(initial, preview: item);
      library.previewSearch(item, first);
      unawaited(first.then((_) => _drain()));
    }
    session.followPage(_receive);
    _receive(); // A reply may have arrived between paint and the action.
  }

  void _receive() {
    if (!_current) return;
    final key = CinemaProjection.keyOf(item.online!);
    final hit = session.items.where((w) => w.online != null && CinemaProjection.keyOf(w.online!) == key).singleOrNull;
    if (hit == null || !_remember(hit.online!)) return;
    _queued = hit.online;
    if (!_writing) unawaited(_drain());
  }

  Future<void> _drain() async {
    if (_writing || _queued == null) return;
    _writing = true;
    while (_current && _queued != null) {
      // Fold a burst of provider replies into a single catalogue publication.
      await Future<void>.delayed(const Duration(milliseconds: 180));
      final next = _queued!;
      _queued = null;
      if (!_current) break;
      await _write(next);
    }
    _writing = false;
  }

  Future<void> _write(VodTitle title, {Work? preview}) async {
    _writing = true;
    final store = VodLibrary(profile);
    try {
      final changed = await store.editSources(() => _current && store.retainSearch(CinemaProjection.originals(title)));
      if (changed && _current) {
        await library.refreshPublic(search: session, preview: preview, active: () => _current);
      }
    } on Object {
      // A rejected or failed late write must leave the playable snapshot intact.
      // The detail checks for an unavailable first commit before taking action.
    } finally {
      _writing = false;
    }
  }
}

final class _WorkProvider implements SearchProvider<Work> {
  _WorkProvider(this.source, [this.spelling, this.confirmed]);
  final ConfirmedWork? confirmed;
  final String? spelling;
  final SearchProvider<VodTitle> source;
  @override
  Stream<SearchBatch<Work>> search(String query, {required int page}) =>
      source.search(spelling ?? query, page: page).map((b) {
        final filter = confirmed;
        if (filter == null) return b.map(Work.result);
        return SearchBatch(
          [
            for (final t in b.items)
              if (filter.accepts(t)) Work.result(t),
          ],
          completed: b.completed,
          total: b.total,
          failed: b.failed,
          more: b.more,
        );
      });
  @override
  void cancel() => source.cancel();
}
