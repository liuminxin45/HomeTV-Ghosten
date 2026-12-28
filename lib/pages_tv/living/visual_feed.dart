import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'episode_inventory.dart';
import 'vod_library.dart';
import 'work_identity.dart';

typedef ReadVisual = Future<Uint8List> Function(String filename, int maxBytes);
typedef _Json = Map<String, dynamic>;

const _prefix = 'visual-cache:';
final _image = RegExp(r'^[a-f0-9]{64}\.(?:jpg|png|webp)$');
final _record = RegExp(r'^[a-f0-9]{64}\.json$');
final _catalog = RegExp(r'^catalog\.(?:360\.[12]|tvmaze\.2|imdb\.1)\.[A-Za-z0-9_-]{3,64}$');
final _role = RegExp(
  r'^(?:poster|landscape|hero|clearLogo|actor\.[^:/\\<>\x00-\x1f]{1,54}|still\.[1-9]\d{0,2}\.[1-9]\d{0,3})$',
);

bool isCachedVisual(String value) => value.startsWith(_prefix) && _image.hasMatch(value.substring(_prefix.length));

Directory _root = Directory('${Directory.systemTemp.path}/ghosten-visuals-v1');

/// Upgrade in one same-volume rename. No network or per-image I/O on launch.
/// Keep the old location if the OS cannot move the directory.
Future<Directory> moveVisualCache(Directory previous, Directory destination) async {
  try {
    // Keep storage calls off the UI isolate while the startup fonts are loading.
    // ignore: avoid_slow_async_io
    if (await FileSystemEntity.type(destination.path, followLinks: false) == FileSystemEntityType.directory) {
      return destination;
    }
    // Keep storage calls off the UI isolate while the startup fonts are loading.
    // ignore: avoid_slow_async_io
    if (await FileSystemEntity.type(previous.path, followLinks: false) == FileSystemEntityType.directory) {
      return await previous.rename(destination.path);
    }
    return await destination.create(recursive: true);
  } on FileSystemException {
    return previous;
  }
}

Future<void> initVisualStorage() async {
  if (!Platform.isAndroid) return;
  try {
    final base = await const MethodChannel('living/launch').invokeMethod<String>('visualRoot');
    if (base != null && base.isNotEmpty) {
      _root = await moveVisualCache(_root, Directory('$base/ghosten-visuals-v1'));
    }
  } on PlatformException {
    // Cache storage remains available if private storage is unavailable.
  } on MissingPluginException {
    // Also support the desktop and test host.
  }
}

File cachedVisualFile(String value) {
  if (!isCachedVisual(value)) throw const FormatException();
  return File('${_root.path}/${value.substring(_prefix.length)}');
}

String _sha(Uint8List bytes) => sha256.convert(bytes).toString();
_Json _json(Uint8List bytes) => jsonDecode(utf8.decode(bytes)) as _Json;

/// Individually verified series that can arrive as one unnumbered file.
/// This authorizes display artwork only. A route is not an episode, and
/// the underlying playback category, inventory and title ID stay unchanged.
String? singleFileArtwork(VodTitle t) {
  if (t.series || t.episodes.length != 1 || t.year.isNotEmpty && t.year != '2026') return null;
  return switch (t.name) {
    '今天是太阳雨' => 'catalog.360.2.PLdxaX7nTGbtOX',
    '兰香如故' => 'catalog.360.2.PrNsaH7nTGHpM3',
    _ => null,
  };
}

final class _Entry {
  _Entry(this.hash, _Json data)
    : id = data['id'] as String,
      title = data['title'] as String,
      year = data['year'] as String,
      mask = data['mask'] == 'whitePaper',
      monochrome = data['monochrome'] == true,
      fields = Map<String, String>.from(data['fields'] as _Json),
      images = Map<String, String>.from(data['images'] as _Json),
      dead = List<String>.from(data['dead'] as List<dynamic>) {
    const keys = {'description', 'actors', 'director', 'rating', 'ratingSource', 'episodeTotal', 'episodeUpdated'};
    if (!_catalog.hasMatch(id) ||
        !_record.hasMatch(hash) ||
        !RegExp(r'^(19|20)\d{2}$').hasMatch(year) ||
        title.length > 80 ||
        title.isEmpty ||
        !keys.containsAll(fields.keys) ||
        fields.values.any(
          (s) =>
              s.isEmpty ||
              s.length > 600 ||
              RegExp(r'://|www\.|二维码|加群|提取码|公众号|添加微信|[<>\x00-\x1f]', caseSensitive: false).hasMatch(s),
        ) ||
        images.length > 1000 ||
        !images.keys.every(_role.hasMatch) ||
        !images.values.every(_image.hasMatch) ||
        !dead.every(_role.hasMatch) ||
        dead.any(images.containsKey)) {
      throw const FormatException();
    }
    for (final k in ['episodeUpdated', 'episodeTotal']) {
      if (fields.containsKey(k) && !RegExp(r'^[1-9]\d{0,3}$').hasMatch(fields[k]!)) throw const FormatException();
    }
    if (int.parse(fields['episodeUpdated'] ?? '0') > int.parse(fields['episodeTotal'] ?? '9999')) {
      throw const FormatException();
    }
  }
  final String id, title, year, hash;
  final bool mask, monochrome;
  final Map<String, String> fields, images;
  final List<String> dead;

  bool matches(VodTitle t, Map<String, String> info) {
    // Same exact premiere / local release pair as CinemaMetadata._choose.
    bool yearMatches(String value) =>
        value == year || (id == 'catalog.360.1.gaLiYkT5Qnb3Sx' && title == '阿凡达' && year == '2010' && value == '2009');
    if (id != info['source.catalog'] ||
        t.series != (id.split('.')[2] == '2') && singleFileArtwork(t) != id ||
        catalogWorkTitle(t.name) != catalogWorkTitle(title) ||
        t.year.isNotEmpty && !yearMatches(t.year) ||
        info['year'] != null && !yearMatches(info['year']!)) {
      return false;
    }
    if (singleFileArtwork(t) == id) return year == '2026';
    if (fields['episodeTotal'] case final total?) {
      if (!t.series || info['episodeTotal'] != null && info['episodeTotal'] != total) return false;
      final inventory = EpisodeInventory.fromTitle(t, fields);
      if (inventory.recorded > 0 && inventory.total == null) return false;
    }
    return true;
  }
}

/// Public, immutable blobs are shared by digest. Only the index of selected
/// records is member-specific and is saved through the encrypted vault.
final class VisualFeed {
  VisualFeed({Directory? directory}) : directory = directory ?? _root;
  final Directory directory;
  final _entries = <String, _Entry>{};
  final _available = <String>{};
  bool _busy = false;
  bool more = false;
  DateTime? _next;
  Set<String> _lastWanted = {};

  String get snapshot => jsonEncode({for (final e in _entries.values) e.id: e.hash});
  int get length => _entries.length;
  File _file(String name) => File('${directory.path}/$name');

  Future<void> restore(String? value) async {
    if (value == null) return;
    try {
      final map = jsonDecode(value) as _Json;
      if (map.length > 1600) return;
      final names =
          await directory.list(followLinks: false).where((e) => e is File).map((e) => e.uri.pathSegments.last).toSet();
      for (final e in map.entries) {
        final filename = e.value;
        if (filename is! String || !_record.hasMatch(filename) || !names.contains(filename)) continue;
        try {
          final raw = await _file(filename).readAsBytes();
          if (raw.length > 262144 || _sha(raw) != filename.substring(0, 64)) continue;
          final row = _Entry(filename, _json(raw));
          if (row.id != e.key) continue;
          _entries[e.key] = row;
          _available.addAll(row.images.values.where(names.contains));
        } on Object {
          // Repair missing or corrupt records from the next paired response.
        }
      }
    } on Object {
      // An empty, missing or unreadable store can be repaired by the next idle sync.
    }
  }

  void apply(VodTitle title, Map<String, String> info) {
    final entry = _entries[info['source.catalog']];
    if (entry == null || !entry.matches(title, info)) return;
    final source = entry.id.split('.').last;
    final artworkOnly = singleFileArtwork(title) == entry.id;
    bool canReplace(String k) =>
        info[k] == null ||
        info['source.$k'] == entry.id ||
        info['source.$k'] == source ||
        k.startsWith('actor.') ||
        k.startsWith('still.');
    for (final e in entry.fields.entries) {
      if (artworkOnly) break;
      if (!canReplace(e.key)) continue;
      final previous = info[e.key];
      if (previous != null && previous.length > e.value.length) {
        if (e.key == 'description' && previous.startsWith(e.value)) continue;
        if (const {'actors', 'director'}.contains(e.key)) {
          final split = RegExp(r'\s*(?:,|，|、|/|／|\||;|；)\s*');
          if (previous.split(split).toSet().containsAll(e.value.split(split))) continue;
        }
      }
      if (e.key == 'rating' || e.key == 'ratingSource') {
        if (entry.fields['ratingSource'] != 'TVmaze' ||
            !entry.id.startsWith('catalog.tvmaze.') ||
            !entry.fields.containsKey('rating') ||
            !canReplace('rating')) {
          continue;
        }
      }
      if (e.key == 'episodeUpdated' && int.parse(e.value) < (int.tryParse(info[e.key] ?? '') ?? 0)) continue;
      info[e.key] = e.value;
      info['source.${e.key}'] = entry.id;
    }
    for (final k in entry.dead) {
      if (artworkOnly) break;
      if (canReplace(k) && (info[k]?.startsWith('https://') ?? false)) {
        info.remove(k);
        info.remove('source.$k');
      }
    }
    for (final e in entry.images.entries) {
      if (artworkOnly && !const {'poster', 'hero', 'landscape', 'clearLogo'}.contains(e.key)) continue;
      if (!_available.contains(e.value) || !canReplace(e.key)) continue;
      info[e.key] = '$_prefix${e.value}';
      info['source.${e.key}'] = entry.id;
      if (e.key == 'clearLogo') {
        if (entry.monochrome && !entry.mask) {
          info['monochrome'] = '1';
        } else {
          info.remove('monochrome');
        }
        if (entry.mask) {
          info['mask'] = 'whitePaper';
        } else {
          info.remove('mask');
        }
      }
    }
  }

  Future<Uint8List> _download(String filename, ReadVisual read, int limit) async {
    final raw = await read(filename, limit);
    if (raw.length > limit || raw.isEmpty) throw const FormatException();
    final sha = raw.length > 64000 ? await compute(_sha, raw) : _sha(raw);
    if (sha != filename.substring(0, 64)) throw const FormatException();
    final tmp = _file('$filename.tmp');
    await tmp.writeAsBytes(raw, flush: true);
    await tmp.rename(_file(filename).path);
    return raw;
  }

  /// One bounded idle slice. Metadata first, then cover art before stills.
  /// Never send a title, filename, history entry or member reference.
  Future<bool> sync(ReadVisual read, Map<String, VodTitle> wanted, {required bool Function() active}) async {
    if (_busy || wanted.isEmpty || !active()) return false;
    if ((_next?.isAfter(DateTime.now()) ?? false) && setEquals(_lastWanted, wanted.keys.toSet())) return false;
    _busy = true;
    more = false;
    final pending = Map.of(_entries);
    final loaded = <String>{};
    bool changed = false;
    final timer = Stopwatch()..start();
    int budget = 36;
    bool ready() => budget > 0 && timer.elapsedMilliseconds < 3500 && active();
    try {
      final bytes = await read('index.json', 262144);
      if (bytes.length > 262144 || !active()) return false;
      final index = _json(bytes);
      if (index['version'] != 1) return false;
      final hashes = Map<String, String>.from(index['records'] as _Json);
      if (hashes.length > 1600 || !hashes.keys.every(_catalog.hasMatch) || !hashes.values.every(_record.hasMatch)) {
        return false;
      }
      await directory.create(recursive: true);
      bool failed = false;
      final jobs = <String, int>{};
      for (final e in wanted.entries) {
        if (!ready()) break;
        final hash = hashes[e.key];
        if (hash == null) {
          changed = pending.remove(e.key) != null || changed;
          continue;
        }
        var row = pending[e.key];
        if (row?.hash != hash) {
          try {
            budget--;
            final raw = await _download(hash, read, 262144);
            if (!active()) return false;
            final next = _Entry(hash, _json(raw));
            if (next.id != e.key || !next.matches(e.value, {'source.catalog': e.key})) continue;
            row = pending[e.key] = next;
            changed = true;
          } on Object {
            failed = true;
          }
        }
        if (row == null) continue;
        for (final image in row.images.entries) {
          if (singleFileArtwork(e.value) == row.id &&
              !const {'poster', 'hero', 'landscape', 'clearLogo'}.contains(image.key)) {
            continue;
          }
          if (_available.contains(image.value)) continue;
          final k = image.key;
          final priority = switch (k) {
            'hero' || 'clearLogo' => 0,
            _ when k.startsWith('still.') => 100 + int.parse(k.split('.').last),
            _ when k.startsWith('actor.') => 5,
            _ => 1,
          };
          if (priority < (jobs[image.value] ?? 20000)) jobs[image.value] = priority;
        }
      }
      for (final job in jobs.entries.toList()..sort((a, b) => a.value.compareTo(b.value))) {
        if (!ready()) break;
        try {
          budget--;
          await _download(job.key, read, 4000000);
          if (!active()) return false;
          loaded.add(job.key);
          changed = true;
        } on Object {
          failed = true;
        }
      }
      if (!active()) return false;
      more = !failed && changed && !ready();
      if (ready() && !failed) {
        _next = DateTime.now().add(const Duration(hours: 1));
        _lastWanted = wanted.keys.toSet();
      }
      // A cancelled slice can leave immutable blobs on disk, never a partial
      // in-memory projection or a member pointer that points to a stale result.
      if (changed) {
        _entries
          ..clear()
          ..addAll(pending);
        _available.addAll(loaded);
      }
      return changed;
    } on Object {
      // Keep the last verified state when the paired agent or NAS is offline.
      return false;
    } finally {
      _busy = false;
    }
  }
}
