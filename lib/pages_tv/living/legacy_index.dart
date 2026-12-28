import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'cloud_dav.dart';
import 'cloud_library.dart';
import 'quark_api.dart';
import 'quark_index.dart';

/// Only the original household profile can opt an existing WebDAV root into
/// the unified catalogue. The random scope is discarded on disconnect.
abstract final class LegacyIndex {
  static const _household = '家庭';
  static final _paths = Expando<String>();
  static const _missing = QuarkFailure('目录未收录或影片已移除');

  static Future<CloudLibrary?> _current(String member) async {
    if (member != _household || await CloudLibrary.bound() != true) return null;
    try {
      final library = await CloudLibrary.read();
      if (library == null || library.catalogueScope.isEmpty) return null;
      return library;
    } catch (_) {
      return null;
    }
  }

  static Future<bool> enabled(String member) async => await _current(member) != null;

  static Future<void> setEnabled(String member, bool value) async {
    if (member != _household) throw _missing;
    await CloudLibrary.modify((lib) {
      if (value == lib.catalogueScope.isNotEmpty) return;
      final random = Random.secure();
      lib.catalogueScope = value ? base64Url.encode(List.generate(16, (_) => random.nextInt(256))) : '';
    });
    QuarkIndex.changes.value++;
  }

  static String _key(String scope, CloudEntry file) {
    final digest = sha256.convert(utf8.encode(jsonEncode([scope, file.path, file.etag])));
    return 'dav.$digest';
  }

  static List<(IndexedVideo, String)> _entries((String, String, List<CloudEntry>, Map<String, int>) data) {
    final (scope, folder, files, history) = data;
    final rank = {for (final (i, path) in history.keys.toList().reversed.indexed) path: i};
    return [
      for (final item in files)
        if (item.media && !item.audio)
          (
            IndexedVideo(
              key: _key(scope, item),
              name: item.label,
              folders: [if (folder.isNotEmpty) folder, ...item.parent.split('/').where((s) => s.isNotEmpty)],
              rank: rank[item.path] ?? -1,
              position: Duration(milliseconds: history[item.path] ?? 0),
            ),
            item.path,
          ),
    ];
  }

  static Future<List<IndexedVideo>> read(String member) async {
    final library = await _current(member);
    if (library == null) return const [];
    final name = library.account.root.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? '';
    final snapshot = (library.catalogueScope, name, library.entries.values.toList(), library.history);
    final large = library.entries.length >= 100;
    final result = large ? await compute(_entries, snapshot) : _entries(snapshot);
    if (large && (await _current(member))?.catalogueScope != library.catalogueScope) return const [];
    for (final (video, path) in result) {
      _paths[video] = path;
    }
    return [for (final row in result) row.$1];
  }

  static CloudEntry _resolve(CloudLibrary library, IndexedVideo file) {
    final scope = library.catalogueScope;
    if (scope.isEmpty || !file.key.startsWith('dav.')) throw _missing;
    final key = _paths[file];
    final cached = library.entries[key];
    if (key != null && cached == null) throw _missing;
    for (final item in cached == null ? library.entries.values : [cached]) {
      if (item.media && !item.audio && _key(scope, item) == file.key) return item;
    }
    throw _missing;
  }

  static Future<QuarkStream> open(String member, IndexedVideo file) async {
    final lib = await _current(member);
    if (lib == null) throw _missing;
    final item = _resolve(lib, file);
    return QuarkStream(lib.account.resolve(item.path).toString(), lib.account.headers);
  }

  static Future<void> record(String member, IndexedVideo file, Duration position, Duration total) async {
    if (member != _household) throw _missing;
    await CloudLibrary.modify((lib) => lib.record(_resolve(lib, file), position, total));
  }

  static Future<void> clearHistory(String member) async {
    if (member != _household || await CloudLibrary.bound() != true) return;
    await CloudLibrary.modify((lib) => lib.history.clear());
  }
}
