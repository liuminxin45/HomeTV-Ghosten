import 'package:flutter/foundation.dart';

import 'initials.dart';
import 'media_text.dart';
import 'public_catalog.dart';

final _searchKey = RegExp(r'^[a-z][a-z0-9]{2,23}$');
final _han = RegExp(r'[\u3400-\u9fff]');
final _season = RegExp(
  r'\s*(?:第\s*([零〇一二三四五六七八九十百\d]+)\s*季|(?:season\s*|s)(\d{1,2})|\s+((?:19|20)\d\d))\s*$',
  caseSensitive: false,
);
final _prefix = RegExp(r'^后宫\s*[·•:：\-]?\s*(.{3,})$');

/// Only public catalogue names are eligible. Never complete a public query
/// from the active member's search results, aliases or private filenames.
Future<List<String>> searchTitles(String query) async {
  final key = normalizeMediaText(query).toLowerCase().replaceAll(RegExp(r'\s+'), '');
  if (!_searchKey.hasMatch(key)) return const [];
  return _match(key, await _titlesIndex());
}

// Built in a worker once from the public asset, without access to search text,
// accounts or filenames. A bucket stores masks rather than spelling variants.
typedef _PublicNames = Map<int, List<(String, InitialsIndex)>>;
Future<_PublicNames>? _index;
Future<_PublicNames> _titlesIndex() => _index ??= _buildIndex();

Future<_PublicNames> _buildIndex() async {
  try {
    final names = await publicTitles();
    if (names.isNotEmpty) return await compute(_groupNames, names);
  } on Object {
    // A missing optional asset must not block literal CMS requests.
  }
  return const {};
}

Future<void> warmSearchTitles() async {
  await _titlesIndex();
}

_PublicNames _groupNames(List<String> names) {
  final groups = <int, List<(String, InitialsIndex)>>{};
  final seen = <String>{};
  for (final name in names) {
    if (name.length > 70 || !_han.hasMatch(name)) continue;
    final plain = simplifiedMedia(normalizeMediaText(name)).trim();
    final season = _season.firstMatch(plain);
    final title = season == null ? plain : plain.substring(0, season.start).trim();
    if (title.isEmpty) continue;
    final core = _prefix.firstMatch(title)?[1];
    for (final candidate in [title, if (core != null) core]) {
      if (!seen.add(candidate)) continue;
      final initials = InitialsIndex(candidate);
      final size = initials.primary.length;
      if (size >= 3 && size <= 24) (groups[size] ??= []).add((candidate, initials));
    }
  }
  return groups;
}

/// Prefer primary initials to alternate pronunciations. Keep catalogue order
/// for collisions and look up a show's base name, not just this week's season.
List<String> _match(String key, _PublicNames index) {
  final group = index[key.length];
  if (group == null) return const [];
  final direct = <String>[], alternatives = <String>[];
  for (final (title, initials) in group) {
    if (initials.primary == key) {
      direct.add(title);
      if (direct.length == 2) break;
    } else if (alternatives.length < 2 && initials.contains(key)) {
      alternatives.add(title);
    }
  }
  return [...direct, ...alternatives].take(2).toList();
}

@visibleForTesting
List<String> matchSearchTitles(({String key, List<String> names}) input) =>
    _searchKey.hasMatch(input.key) ? _match(input.key, _groupNames(input.names)) : const [];
