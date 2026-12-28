import 'dart:async';

import 'initials.dart';
import 'search_provider.dart';
import 'search_titles.dart';
import 'vod_library.dart';

/// Transport and paging belong to the adapter, never to a page widget.
final class TvBoxProvider implements SearchProvider<VodTitle> {
  TvBoxProvider(this.sources, {VodBoxSearch? client, this.resolve = searchTitles, this.confirmed})
    : _client = client ?? VodBoxSearch();
  final List<VodSource> sources;
  final VodBoxSearch _client;
  final ConfirmedWork? confirmed;
  final Future<List<String>> Function(String) resolve;
  List<String> _titles = const [];
  bool _cancelled = false;

  @override
  Stream<SearchBatch<VodTitle>> search(String query, {required int page}) async* {
    if (_cancelled) return;
    Future<List<String>>? deferred;
    if (page == 1) {
      Future<List<String>> expand() async {
        try {
          return _titles = await resolve(query).timeout(const Duration(seconds: 3));
        } on Object {
          // The bundled dictionary is optional. Keep literal CMS search usable.
          return _titles = const [];
        }
      }

      _titles = const [];
      final loading = expand();
      // The in-memory initials index normally resolves in this event turn.
      // On cold boot, overlap one literal request with local index loading.
      final ready = await loading.then((_) => true).timeout(const Duration(milliseconds: 24), onTimeout: () => false);
      if (_cancelled) return;
      if (!ready) deferred = loading;
    }
    await for (final batch in _client.search(
      sources,
      query,
      page: page,
      titles: _titles,
      deferredTitles: deferred,
      confirmed: confirmed,
    )) {
      if (_cancelled) return;
      yield SearchBatch(
        batch.titles,
        completed: batch.completed,
        total: batch.total,
        failed: batch.failed,
        more: batch.hasNext,
      );
    }
  }

  @override
  void cancel() {
    _cancelled = true;
    _client.cancel();
  }
}

final class MovieIndex implements LocalSearchProvider<VodTitle> {
  const MovieIndex(this.items);
  final Iterable<VodTitle> items;
  static final _keys = Expando<List<InitialsIndex>>();
  static bool _matches(VodTitle title, String term) {
    final entries =
        _keys[title] ??= [InitialsIndex(title.name), for (final alias in title.aliases) InitialsIndex(alias)];
    return entries.any((key) => key.contains(term));
  }

  @override
  List<VodTitle> search(String query) {
    final term = query.toLowerCase().replaceAll(RegExp(r'\s+'), '');
    return items
        .where((t) => VodBox.matchesName(t, term) || t.genre.toLowerCase().contains(term) || _matches(t, term))
        .toList();
  }
}

class VodDiscovery extends SearchSession<VodTitle> {
  VodDiscovery(
    List<VodSource> sources,
    String query,
    List<VodTitle> local, {
    List<SearchProvider<VodTitle>> additional = const [],
  }) : super(
         query.trim(),
         local,
         providers(sources, additional),
         VodBox.merge,
         VodBox.sameWork,
         keys: (item) => item.subscribed ? [item.id, ...item.origins.values] : [item],
       );

  static List<SearchProvider<VodTitle>> providers(
    List<VodSource> sources, [
    List<SearchProvider<VodTitle>> additional = const [],
    List<String> aliases = const [],
    ConfirmedWork? confirmed,
  ]) => [
    if (sources.any((s) => s.cms && s.searchable))
      TvBoxProvider(sources, confirmed: confirmed, resolve: aliases.isEmpty ? searchTitles : (_) async => aliases),
    ...additional,
  ];
}
