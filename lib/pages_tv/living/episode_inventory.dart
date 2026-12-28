import 'media_text.dart';
import 'vod_library.dart';

/// A catalogue reports what exists. The library only knows what it indexed.
/// A route is a version, and a numbered episode can occur more than once.
final class EpisodeInventory {
  EpisodeInventory._(
    this._seasons,
    this.recorded,
    this._other,
    this.total,
    this.updated,
    this.newEpisodes,
    this._sizes,
  );
  factory EpisodeInventory.fromTitle(VodTitle title, [Map<String, String>? info]) {
    final seasons = <int, Set<int>>{};
    int highest = 0, recorded = 0, other = 0, fresh = 0;
    final hasUpdate = title.hasUpdate;
    if (title.series) {
      for (final (index, episode) in title.episodes.indexed) {
        final slot = numberOf(episode.name);
        if (slot == null) {
          if (!specialMedia.hasMatch(episode.name.toLowerCase())) other++;
          continue;
        }
        if (!(seasons[slot.season] ??= {}).add(slot.number)) continue;
        recorded++;
        if (hasUpdate && index >= title.seenEpisodes) fresh++;
        if (slot.number > highest) highest = slot.number;
      }
    }
    // No authority for a second season or unnumbered specials. Never
    // fabricate a season boundary or use one season's count for the rest.
    int? total, updated;
    final metadata = info ?? title.info;
    final sizes = metadata['seasonSizes']?.split(',').map(_count).toList();
    if (sizes != null && sizes.length > 1) {
      // Ended programmes only. Season sizes must be independently verified,
      // with no holes or conflicting numbering before claiming completion.
      if (sizes.every((n) => n != null) &&
          seasons.length == sizes.length &&
          seasons.entries.every(
            (s) => s.key >= 1 && s.key <= sizes.length && s.value.every((n) => n > 0 && n <= sizes[s.key - 1]!),
          )) {
        total = sizes.cast<int>().reduce((a, b) => a + b);
      }
    } else if (seasons.length == 1 && seasons.containsKey(1)) {
      total = _count(metadata['episodeTotal']);
      updated = _count(metadata['episodeUpdated']);
      if (total != null && (highest > total || updated != null && updated > total)) {
        total = null;
        updated = null;
      } else if (updated != null && updated < highest) {
        updated = null;
      }
    }
    return EpisodeInventory._(
      seasons,
      recorded,
      other,
      total,
      updated,
      fresh,
      total != null && sizes != null && sizes.length > 1 ? sizes.cast<int>() : null,
    );
  }

  final Map<int, Set<int>> _seasons;
  final int recorded;
  final int _other;
  final int? total;
  final int? updated;
  final List<int>? _sizes;
  final int newEpisodes;

  static int? _count(String? raw) {
    final value = int.tryParse(raw ?? '', radix: 10);
    return value != null && value > 0 && value <= 9999 ? value : null;
  }

  static EpisodeNumber? numberOf(String name) {
    // A bare four-digit year is also common on unnumbered files.
    if (_year.hasMatch(name.trim())) return null;
    return episodeNumber(name);
  }

  static final _year = RegExp(r'^(?:19|20)\d\d$');

  int? seasonLength(int season) => season > 0 ? _sizes?.elementAtOrNull(season - 1) : null;
  bool get multipleSeasons => _seasons.length > 1;
  bool get contiguous =>
      recorded > 0 &&
      _seasons.length == 1 &&
      _seasons.containsKey(1) &&
      _seasons[1]!.every((n) => n > 0 && n <= recorded);
  bool get complete => total != null && recorded == total;
  String get collectionLabel =>
      recorded > 0
          ? '已收录 $recorded 集'
          : _other > 0
          ? '已收录 $_other 条'
          : '暂无编号正片';

  /// Provider counts describe a single season. "全" guarantees all numbered
  /// episodes are actually present, not simply that the title has finished.
  String get catalogueLabel {
    if (complete) return '全 $total 集';
    if (total == null) return '';
    if (updated != null && updated != total) return '更新至 $updated 集 · 共 $total 集';
    return '共 $total 集';
  }

  String get _countLabel {
    if (complete) return catalogueLabel;
    if (total == null) return collectionLabel;
    if (updated == recorded) return catalogueLabel;
    return '已收录 $recorded / $total 集';
  }

  String cardLabel(VodTitle title) {
    if (!title.series) return '';
    final current = title.episodes.elementAtOrNull(title.last);
    final slot = current == null ? null : numberOf(current.name);
    final progress = current != null && slot != null && (current.resume > Duration.zero || current.watched);
    if (newEpisodes == 0 && !progress) return _countLabel;
    final count =
        complete
            ? catalogueLabel
            : total == null
            ? collectionLabel
            : '收录 $recorded/$total 集';
    if (newEpisodes > 0) return '$count · 新增 $newEpisodes 集';
    if (slot == null) return count;
    final label = _seasons.length > 1 || slot.season > 1 ? 'S${slot.season}E${slot.number}' : '第 ${slot.number} 集';
    return '$count · 看到$label';
  }

  /// Limit work per refresh. A published total alone isn't proof of release.
  /// A later numbered episode proves a hole, never an unnumbered extra.
  Iterable<int> releasedGaps(int season, Set<int> available, {required bool ended}) sync* {
    final numbers = _seasons[season];
    if (numbers == null || numbers.isEmpty) return;
    final high = numbers.reduce((a, b) => a > b ? a : b);
    final end = seasonLength(season) ?? updated ?? (ended ? total : null) ?? high;
    if (end < high || end > 9999) return;
    for (int n = 1; n <= end; n++) {
      if (!available.contains(n)) yield n;
    }
  }

  /// Unreleased episodes aren't gaps. Ignore unknown tails and never insert
  /// phantom targets into the player's source indices.
  String? gapLabel(int season) {
    final numbers = _seasons[season];
    if (numbers == null || numbers.isEmpty) return null;
    final ordered = numbers.toList()..sort();
    final end = _sizes?[season - 1] ?? updated ?? ordered.last;
    final missing = end - ordered.length;
    if (missing <= 0) return null;
    final spans = <String>[];
    var next = 1;
    for (final n in ordered.followedBy([end + 1])) {
      if (n > next) {
        if (spans.length == 3) return '第 ${spans.first} 等 $missing 集暂缺';
        spans.add(n == next + 1 ? '$next' : '$next–${n - 1}');
      }
      next = n + 1;
    }
    return '第 ${spans.join('、')} 集暂缺';
  }
}
