import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'public_releases.dart';
import 'work_identity.dart';

/// Compiled by tools/public_catalog.py from fixed public category lists.
/// Only display metadata is included. The same file is used by every member.
typedef PublicEntry = ({int category, String id, String title, String year, String poster});

final class PublicCatalog {
  const PublicCatalog._(this.titles, this._index);
  static const empty = PublicCatalog._([], {});
  final List<String> titles;
  final Map<String, List<PublicEntry>> _index;

  List<PublicEntry> find(String title) => _index[catalogName(title)] ?? const [];
}

final _punctuation = RegExp(r'[\s·:！!？?\-，,、（）()《》]');
final _season = RegExp(r'第([零一二三四五六七八九十]{1,3})季$');
final _firstSeason = RegExp(r'第0*1季$');

/// Only normalize equivalent spellings. Keep sequel numbers and subtitles.
String catalogName(String title) {
  final clean = catalogWorkTitle(title).toLowerCase().replaceAll(_punctuation, '');
  final season = clean.replaceFirstMapped(_season, (m) {
    final parts = m[1]!.split('十');
    int digit(String s) => s.length == 1 ? '零一二三四五六七八九'.indexOf(s) : -1;
    if (parts.length == 1 && digit(parts.first) > 0) return '第${digit(parts.first)}季';
    if (parts.length == 2) {
      final tens = parts.first.isEmpty ? 1 : digit(parts.first);
      final ones = parts.last.isEmpty ? 0 : digit(parts.last);
      if (tens > 0 && ones >= 0) return '第${tens * 10 + ones}季';
    }
    return m[0]!;
  });
  // The unnumbered original and an explicit first season share a lookup
  // bucket. The caller still rejects duplicate IDs and mismatched years.
  final value = season.replaceFirst(_firstSeason, '');
  return knownWorkTitle(value) ?? value;
}

PublicCatalog decodePublicCatalog(Uint8List bytes) {
  final rows = jsonDecode(utf8.decode(gzip.decode(bytes))) as List;
  final index = <String, List<PublicEntry>>{};
  final titles = <String>{};
  for (final row in rows) {
    if (row case [final int cat, final String id, final String title, final String year, final String image]) {
      titles.add(title);
      (index[catalogName(title)] ??= []).add((
        category: cat,
        id: id,
        title: title,
        year: originalYear('cn.$cat.$id', title, year),
        poster: image.isEmpty ? '' : 'https://$image',
      ));
    }
  }
  return PublicCatalog._(List.unmodifiable(titles), index);
}

Future<PublicCatalog>? _catalog;
Future<PublicCatalog> loadPublicCatalog() => _catalog ??= _load();

Future<PublicCatalog> _load() async {
  try {
    final asset = await rootBundle.load('assets/living/public_catalog.json.gz');
    return await compute(decodePublicCatalog, Uint8List.sublistView(asset));
  } on Object {
    // Optional for non-living builds. Existing providers remain usable.
    return PublicCatalog.empty;
  }
}

Future<List<String>> publicTitles() async => (await loadPublicCatalog()).titles;
