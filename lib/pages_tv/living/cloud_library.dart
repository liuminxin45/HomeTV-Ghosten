import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'cloud_catalog.dart';
import 'cloud_dav.dart';
import 'initials.dart';

CloudCatalog _index((List<CloudEntry>, String) snapshot) => CloudCatalog(snapshot.$1, rootName: snapshot.$2);

/// Single connected account. One encrypted record keeps the complete snapshot,
/// playback history and credentials together across refresh and disconnect.
final class CloudLibrary {
  CloudLibrary(this.account, Iterable<CloudEntry> items) : entries = {for (final entry in items) entry.path: entry};

  static const _channel = MethodChannel('living/vault');
  static const _key = 'living.cloud.webdav.v1';

  // The sources tab only needs to know if setup has been completed.
  static Future<bool?> bound() async {
    try {
      return await _channel.invokeMethod<bool>('contains', _key);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  final CloudAccount account;
  final Map<String, CloudEntry> entries;
  final favorites = <String>{};
  final history = <String, int>{};
  bool autoplay = true;
  String catalogueScope = '';
  CloudCatalog? _catalog;
  String get _name => account.root.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? '';
  CloudCatalog get catalog => _catalog ??= CloudCatalog(entries.values, rootName: _name);

  Future<void> prepare() async {
    if (entries.length > 100) {
      _catalog = await compute(_index, (entries.values.toList(), _name));
    } else {
      _catalog = CloudCatalog(entries.values, rootName: _name);
    }
  }

  /// The last played episode wins over an older, partially watched episode.
  Map<CloudTitle, CloudEntry> get lastPlayed {
    final results = <CloudTitle, CloudEntry>{};
    for (final file in recent) {
      final title = catalog.byPath[file.path];
      if (title != null) results.putIfAbsent(title, () => file);
    }
    return results;
  }

  CloudEntry? resume(CloudTitle title, CloudEntry? last) {
    if (last == null || position(last) > Duration.zero) return last;
    final index = title.parts.indexWhere((episode) => episode.file.path == last.path);
    return index >= 0 && index + 1 < title.parts.length ? title.parts[index + 1].file : null;
  }

  List<CloudEntry> folder(String path) => [
    for (final entry in entries.values)
      if ((entry.folder || entry.media) && entry.parent == path) entry,
  ];

  List<CloudEntry> search(String text) {
    final query = text.trim().toLowerCase();
    final keys = query.replaceAll(RegExp(r'\s+'), '');
    return entries.values.where((item) {
      if (!item.media) return false;
      final title = catalog.byPath[item.path];
      if (item.label.toLowerCase().contains(query) || (title?.name.toLowerCase().contains(query) ?? false)) return true;
      return (title?.initials ?? InitialsIndex(item.label)).contains(keys);
    }).toList();
  }

  List<CloudEntry> get saved => [for (final path in favorites.toList().reversed) entries[path]!];
  List<CloudEntry> get recent => [for (final path in history.keys.toList().reversed) entries[path]!];

  String? subtitle(CloudEntry entry) {
    if (entry.audio) return null;
    final stem = entry.path.substring(0, entry.path.lastIndexOf('.'));
    for (final file in entries.values) {
      if (file.subtitle && file.path.substring(0, file.path.lastIndexOf('.')) == stem) {
        return account.resolve(file.path).toString();
      }
    }
    return null;
  }

  Duration position(CloudEntry entry) => Duration(milliseconds: history[entry.path] ?? 0);

  void record(CloudEntry entry, Duration position, Duration total) {
    if (total <= Duration.zero || position.isNegative || !entry.media) return;
    history.remove(entry.path);
    history[entry.path] = position.inMilliseconds >= total.inMilliseconds - 700 ? 0 : position.inMilliseconds;
  }

  CloudLibrary refreshed(CloudAccount identity, List<CloudEntry> items) {
    if (identity.user != account.user || identity.root != account.root) return CloudLibrary(identity, items);
    final fresh = {for (final item in items) item.path: item};
    bool unchanged(String path) => fresh[path]?.etag == entries[path]?.etag;
    // Preserve first-seen order across refreshes, independent of server sorting.
    final next =
        CloudLibrary(identity, [
            for (final path in entries.keys)
              if (unchanged(path)) fresh[path]!,
            for (final item in items)
              if (!unchanged(item.path)) item,
          ])
          ..autoplay = autoplay
          ..catalogueScope = catalogueScope;
    next.favorites.addAll(favorites.where(unchanged));
    for (final path in history.keys.where(unchanged)) {
      next.history[path] = history[path]!;
    }
    return next;
  }

  // Keep legacy navigation, unified player writes and disconnect ordered.
  static Future<void>? _pending;
  static Future<void> _write(Future<void> Function() operation) {
    final done = (_pending ?? Future<void>.value()).then((_) => operation());
    final tail = done.then<void>((_) {}, onError: (Object _) {});
    _pending = tail;
    return done.whenComplete(() {
      if (identical(_pending, tail)) _pending = null;
    });
  }

  static Future<void> modify(void Function(CloudLibrary) update) => _write(() async {
    final current = await read();
    if (current == null) throw const CloudFailure('目录已断开');
    update(current);
    await current._save();
  });

  Future<void> save() => _write(_save);

  Future<void> _save() async {
    final json = jsonEncode({
      'root': account.root.toString(),
      'user': account.user,
      'password': account.password,
      'files': [
        for (final item in entries.values) [item.path, item.etag],
      ],
      'favorites': favorites.toList(),
      'history': history,
      'autoplay': autoplay,
      if (catalogueScope.isNotEmpty) 'catalogueScope': catalogueScope,
    });
    if (utf8.encode(json).length > 3 * 1024 * 1024) {
      throw const CloudFailure('片库过大，无法保存在电视上，请选择较小的目录');
    }
    await _channel.invokeMethod<void>('write', {'key': _key, 'value': json});
  }

  static Future<CloudLibrary?> read() async {
    final raw = await _channel.invokeMethod<String>('read', _key);
    if (raw == null) return null;
    if (raw.length > 64 * 1024) return compute(_decode, raw);
    return _decode(raw);
  }

  static CloudLibrary _decode(String raw) {
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final account = CloudAccount(data['root'] as String, data['user'] as String, data['password'] as String);
    final files = (data['files'] as List<dynamic>).cast<List<dynamic>>();
    final library = CloudLibrary(account, [
      for (final file in files) CloudEntry(file[0] as String, etag: file[1] as String),
    ]);
    library.favorites.addAll((data['favorites'] as List<dynamic>).cast<String>());
    library.history.addAll((data['history'] as Map<String, dynamic>).cast<String, int>());
    library.autoplay = data['autoplay'] as bool? ?? true;
    library.catalogueScope = data['catalogueScope'] as String? ?? '';
    return library;
  }

  static Future<void> disconnect() => _write(() => _channel.invokeMethod<void>('delete', _key));
}
