part of 'watch_hub.dart';

/// Only public release data enters this ranking. A daily tie breaker never
/// promotes an unrated record into a rated tier or a re-run into a new year.
abstract final class DiscoverRanking {
  static double? rating(DiscoverTitle r) {
    if (!const {'豆瓣', '豆瓣 · 360 资料', 'TVmaze', 'TMDB'}.contains(r.text('label'))) return null;
    if (r.text('label') == 'TMDB' && (int.tryParse('${r.record['votes']}') ?? 0) < 100) return null;
    final n = double.tryParse(r.text('score'));
    return n != null && n.isFinite && n > 0 && n <= 10 ? n : null;
  }

  static bool _out(DiscoverTitle r, DateTime today) {
    if (r.year > today.year) return false;
    final stamp = r.text('premiere');
    if (stamp.isEmpty) return true;
    final first = r.firstDay;
    // DateTime.parse silently normalizes 31 February. Require a real calendar day.
    if (first == null || stamp.length != 10 || !first.toIso8601String().startsWith(stamp)) return false;
    return first.year == r.year && !first.isAfter(today);
  }

  static int _age(DiscoverTitle r, DateTime today) => switch (today.year - r.year) {
    <= 1 => 0,
    <= 4 => 1,
    _ => 2,
  };

  static int _rank(DiscoverTitle r) {
    final n = r.record['chartRank'];
    return n is int && n >= 1 && n <= 10 ? n : 99;
  }

  static bool _reserve(DiscoverTitle r) =>
      r.text('score').isEmpty &&
      r.text('text').isNotEmpty &&
      (_rank(r) <= 10 || r.id.startsWith('local.') && r.poster.startsWith('assets/living/') && r.names.isNotEmpty);

  static bool _quality(DiscoverTitle r, int band) => (r.rating ?? 0) >= (band == 2 ? 8.5 : 7.5);

  static int _daily(String key, int day) {
    var seed = day;
    for (final c in key.codeUnits) {
      seed = ((seed ^ c) * 16777619) & 0x7fffffff;
    }
    return seed;
  }

  static List<DiscoverTitle> _ordered(Iterable<DiscoverTitle> records, DateTime today, Set<String> genres) {
    final day = DateTime.utc(today.year, today.month, today.day).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
    final candidates = <DiscoverTitle>[];
    final keys = <String, (int, int, int)>{};
    for (final r in records) {
      if (!_out(r, today) || r.poster.isEmpty) continue;
      final band = _age(r, today);
      final tier =
          _quality(r, band)
              ? 0
              : _reserve(r)
              ? 1
              : 2;
      final seed = _daily(r.id, day);
      final value =
          ((r.rating ?? 0) * 100).round() +
          (r.year == today.year ? 18 : 0) +
          (genres.any(r.genre.contains) ? 12 : 0) +
          (r.hero.isNotEmpty ? 3 : 0) +
          (tier == 1 ? (100 - _rank(r)) * 48 : 0) +
          seed % 10;
      keys[r.id] = (band * 3 + tier, value, seed);
      candidates.add(r);
    }
    candidates.sort((a, b) {
      final x = keys[a.id]!, y = keys[b.id]!;
      if (x.$1 != y.$1) return x.$1.compareTo(y.$1);
      if (x.$2 != y.$2) return y.$2.compareTo(x.$2);
      if (x.$3 != y.$3) return x.$3.compareTo(y.$3);
      return a.id.compareTo(b.id);
    });
    return candidates;
  }

  // Categories retain the complete catalogue, including older films.
  static List<DiscoverTitle> browse(Iterable<DiscoverTitle> records, {DateTime? today}) =>
      _ordered(records, today ?? DateTime.now(), const {});

  /// Seven disjoint daily slices when the eligible stock permits it. The
  /// calendar uses civil dates, including DST and December/January boundaries.
  static List<DiscoverTitle> weekly(
    Iterable<DiscoverTitle> records, {
    required DateTime today,
    Set<String> genres = const {},
  }) {
    final ready = <DiscoverTitle>[], all = <DiscoverTitle>[];
    final seen = <String>{};
    for (final r in records) {
      if (!_out(r, today) || r.poster.isEmpty || !_quality(r, _age(r, today)) || !seen.add(r.identity)) continue;
      all.add(r);
      if (WeeklyArt.ready(r.poster)) ready.add(r);
    }
    final stock = ready.length >= 42 ? ready : all;
    if (stock.length < 42) return select(records, today: today, genres: genres);
    final day = DateTime.utc(today.year, today.month, today.day).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
    final weekday = today.weekday - 1;
    final week = day - weekday;
    final groups = List.generate(3, (_) => <DiscoverTitle>[]);
    final scores = <String, int>{};
    for (final r in stock) {
      groups[_age(r, today)].add(r);
      scores[r.id] =
          ((r.rating ?? 0) * 100).round() +
          (r.year == today.year ? 25 : 0) +
          (genres.any(r.genre.contains) ? 14 : 0) +
          (_daily(r.id, week) % 38);
    }
    final result = <DiscoverTitle>[];
    final spare = <DiscoverTitle>[];
    for (final (i, group) in groups.indexed) {
      group.sort((a, b) {
        final score = scores[b.id]!.compareTo(scores[a.id]!);
        return score != 0 ? score : a.id.compareTo(b.id);
      });
      final count = const [30, 9, 3][i].clamp(0, group.length);
      // Interleave film and series so one provider cannot take the first screen.
      final films = group.where((r) => !r.series).iterator, shows = group.where((r) => r.series).iterator;
      final mixed = <DiscoverTitle>[];
      while (mixed.length < group.length) {
        if (films.moveNext()) mixed.add(films.current);
        if (shows.moveNext()) mixed.add(shows.current);
      }
      if (count == 0) continue;
      final offset = weekday * count % mixed.length;
      for (int j = 0; j < mixed.length; j++) {
        final r = mixed[(offset + j) % mixed.length];
        (j < count ? result : spare).add(r);
      }
    }
    return [...result, ...spare.take(42 - result.length)];
  }

  static List<DiscoverTitle> select(
    Iterable<DiscoverTitle> records, {
    required DateTime today,
    Set<String> genres = const {},
  }) {
    final bands = List.generate(3, (_) => <DiscoverTitle>[]);
    final reserve = <DiscoverTitle>[];
    final seen = <String>{};
    for (final r in _ordered(records, today, genres)) {
      if (!seen.add(r.identity)) continue;
      final band = _age(r, today);
      if (_quality(r, band)) {
        bands[band].add(r);
      } else if (band == 0 && _reserve(r)) {
        reserve.add(r);
      }
    }
    final middle = bands[1].take(3).toList();
    final classic = bands[2].take(1).toList();
    final slots = 12 - middle.length - classic.length;
    final recent = bands[0].take(slots).toList();
    // Keep films and series discoverable even when one provider dominates.
    if (recent.length == slots && recent.every((r) => r.series == recent.first.series)) {
      final other = bands[0].where((r) => r.series != recent.first.series).firstOrNull;
      if (other != null) recent[recent.length - 1] = other;
    }
    for (var n = 0; n < 2 && recent.length < 8 && reserve.isNotEmpty; n++) {
      final other = reserve.indexWhere((r) => recent.every((item) => item.series != r.series));
      recent.add(reserve.removeAt(other < 0 ? 0 : other));
    }
    // With a thin feed leave empty slots instead of backfilling with old hits.
    return [...recent, ...middle, if (recent.isNotEmpty || middle.isNotEmpty) ...classic];
  }
}
