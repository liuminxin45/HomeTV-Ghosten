import 'dart:async';

/// An index only searches data already available to this member.
abstract interface class LocalSearchProvider<T> {
  List<T> search(String query);
}

/// Each call returns snapshots for one page, not deltas. A provider owns
/// cancellation and transport. A fresh instance is used for every query.
abstract interface class SearchProvider<T> {
  Stream<SearchBatch<T>> search(String query, {required int page});
  void cancel();
}

final class SearchBatch<T> {
  const SearchBatch(this.items, {this.total = 1, this.completed = 1, this.failed = 0, this.more = false});
  final List<T> items;
  final int total;
  final int completed;
  final int failed;
  final bool more;
  SearchBatch<R> map<R>(R Function(T) f) =>
      SearchBatch(items.map(f).toList(), total: total, completed: completed, failed: failed, more: more);
}

/// One query owns its local, partial and final hits. A local-only query has
/// no external providers, so its text has no path to an external endpoint.
class SearchSession<T> {
  SearchSession(
    this.query,
    this._local,
    this._providers,
    this._merge,
    this._same, {
    this.keys,
    this.timeout = const Duration(seconds: 21),
  }) : items = _merge(_local),
       _next = [..._providers];
  // The catalogue keeps only this token, never a user's query or hits.
  final Object identity = Object();
  final Duration timeout;
  final Iterable<Object> Function(T)? keys;
  final String query;
  final List<T> _local;
  final List<SearchProvider<T>> _providers;
  final List<T> Function(Iterable<T>) _merge;
  final bool Function(T, T) _same;
  final List<T> _earlier = [];
  List<SearchProvider<T>> _next;
  final List<StreamSubscription<SearchBatch<T>>> _subscriptions = [];
  Completer<void>? _pending;
  List<T> items;
  void Function()? _onSnapshot;
  bool get closed => _closed;

  /// Observe just the current page. A second selection supersedes the first.
  void followPage(void Function() onSnapshot) {
    if (busy && !_closed) _onSnapshot = onSnapshot;
  }

  int page = 0, completed = 0, total = 0, failed = 0, remoteHits = 0;
  bool _closed = false;
  final _cancelled = <SearchProvider<T>>{};

  void _release(SearchProvider<T> provider) {
    if (!_cancelled.add(provider)) return;
    try {
      provider.cancel();
    } on Object {
      // Cancellation is best effort. One faulty adapter must never strand
      // the rest of a search page or keep the screen waiting.
    }
  }

  Future<void> _detach(StreamSubscription<SearchBatch<T>> sub) async {
    try {
      await sub.cancel();
    } on Object {
      // The underlying transport can have closed before the subscription.
    }
  }

  bool get enabled => !_closed && query.isNotEmpty && _providers.isNotEmpty;
  bool get busy => _pending != null;
  bool get more => !busy && page > 0 && _next.isNotEmpty && !_closed;
  String get status {
    if (busy) return '正在搜索';
    if (total == 0) return '';
    if (failed >= total && remoteHits == 0) return '联网搜索暂不可用';
    return [if (failed > 0) '部分来源未响应', if (more) '底部按下翻页'].join(' · ');
  }

  Future<void> next(void Function() changed) {
    if (!enabled || busy || _next.isEmpty) return Future.value();
    final pending = _pending = Completer<void>();
    final current = _next;
    _next = [];
    page++;
    final batches = <SearchProvider<T>, SearchBatch<T>>{};
    var remaining = current.length;
    completed = total = failed = 0;
    changed();
    void update() {
      if (_closed) return;
      final incoming = [..._earlier, for (final batch in batches.values) ...batch.items];
      remoteHits = batches.length == 1 && _earlier.isEmpty ? incoming.length : _merge(incoming).length;
      final merged = _merge([..._local, ...incoming]);
      // Preserve the focus order even if a later reply supplies a better
      // poster, the canonical name or a different id for the same work.
      final ordered = <T>[];
      final used = <T>{};
      final lookup = keys;
      final indexed =
          lookup == null
              ? null
              : {
                for (final t in merged)
                  for (final key in lookup(t)) key: t,
              };
      for (final item in items) {
        final match =
            indexed == null
                ? merged.where((t) => !used.contains(t) && _same(item, t)).firstOrNull
                : lookup!(item).map((key) => indexed[key]).whereType<T>().firstOrNull;
        if (match != null && used.add(match)) ordered.add(match);
      }
      items = [...ordered, ...merged.where((t) => !used.contains(t))];
      completed = total = failed = 0;
      for (final b in batches.values) {
        completed += b.completed;
        total += b.total;
        failed += b.failed;
      }
      _onSnapshot?.call();
      changed();
    }

    void done(SearchProvider<T> provider) {
      if (_closed) return;
      if (!batches.containsKey(provider)) {
        batches[provider] = SearchBatch<T>([], failed: 1);
        update();
      }
      if (--remaining > 0) return;
      for (final entry in batches.entries) {
        _earlier.addAll(entry.value.items);
        if (entry.value.more) _next.add(entry.key);
      }
      _subscriptions.clear();
      _pending = null;
      _onSnapshot = null;
      if (!pending.isCompleted) pending.complete();
      changed();
    }

    for (final provider in current) {
      if (_closed) break;
      final stream = Stream<SearchBatch<T>>.multi((sink) {
        try {
          var finished = false;
          final sub = provider
              .search(query, page: page)
              .listen(
                sink.add,
                onError: sink.addError,
                onDone: () {
                  finished = true;
                  sink.close();
                },
              );
          final deadline = Timer(timeout, () {
            sink.addError(TimeoutException('Search timed out'));
            sink.close();
            _release(provider);
          });
          sink.onCancel = () {
            deadline.cancel();
            if (!finished) unawaited(_detach(sub));
          };
        } on Object catch (error, stack) {
          sink.addError(error, stack);
          sink.close();
        }
      });
      _subscriptions.add(
        stream.listen(
          (batch) {
            batches[provider] = batch;
            update();
          },
          onError: (Object error) {
            final prior = batches[provider];
            // A deadline or transport error only loses the unfinished sites.
            // The last usable snapshot and its successful sites still count.
            final sites = prior == null ? 1 : prior.total.clamp(1, 1 << 30);
            final success = prior == null ? 0 : (prior.completed - prior.failed).clamp(0, sites);
            final failures = (sites - success).clamp(1, sites);
            batches[provider] = SearchBatch<T>(prior?.items ?? [], total: sites, completed: sites, failed: failures);
            update();
          },
          onDone: () => done(provider),
        ),
      );
    }
    return pending.future;
  }

  /// Selecting a fast hit must not freeze a one-site copy. Complete the
  /// active page (which has a bounded deadline) before resolving its routes.
  Future<T?> resolve(T selected, void Function() changed) async {
    if (_closed) return null;
    if (enabled && page == 0) await next(changed);
    if (_pending case final pending?) await pending.future;
    if (_closed) return null;
    return items.where((t) => _same(selected, t)).firstOrNull ?? selected;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _onSnapshot = null;
    _providers.forEach(_release);
    for (final sub in _subscriptions) {
      unawaited(_detach(sub));
    }
    _subscriptions.clear();
    _pending?.complete();
    _pending = null;
  }
}
