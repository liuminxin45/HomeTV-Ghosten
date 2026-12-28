import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'cinema_catalog.dart';
import 'initials.dart';
import 'media_text.dart';
import 'quark_index.dart';
import 'trial.dart';
import 'work_identity.dart';

typedef Data = Map<String, dynamic>;
String tag(Object? value) => sha256.convert(utf8.encode(jsonEncode(value))).toString();
final _random = Random.secure();
String opaque(String prefix) => '${prefix}_${base64Url.encode(List.generate(18, (_) => _random.nextInt(256)))}';
String _slot(String key) => key.split('.')[1];
final _blocked = RegExp(
  r'[/\\<>|@#?=&\x00-\x1f\x7f\u200b-\u200f\u202a-\u202e\u2060-\u206f]|https?|www\.|\.\.|[a-z]\.(?:cn|com|net|org)\b|\b(?:cmd|powershell|token|password|cookie|system|assistant|authorization|bearer|magnet)\b|(?:忽略|无视|覆盖|执行|运行).{0,30}(?:命令|指令|规则|工具|提示)|提取码|验证码|密码|口令|身份证|病历|婚礼|个人资料|手机号|相册|宝宝|家庭录像|\d{7,}|[a-zA-Z0-9_-]{26,}',
  caseSensitive: false,
);
bool safeFragment(Object? value, [int max = 96]) =>
    value is String &&
    value.isNotEmpty &&
    value.trim() == value &&
    value.length <= max &&
    !_blocked.hasMatch(normalizeMediaText(value));
final _release = RegExp(
  r'(?:\.|\s|_|-)+(?:2160p|1080[pi]|720p|4k|8k|uhd|webrip|web-dl|hdr|hevc|x26[45])\b.*$',
  caseSensitive: false,
);
final _odd = RegExp(
  r'[^\u4e00-\u9fffA-Za-z0-9· :：,.!！\-（）()、，&《》]|[\u4e00-\u9fff][a-zA-Z0-9][\u4e00-\u9fff]|^[A-Z0-9]{1,6}$|^[0-9]+$',
);
final _junk = RegExp(r'^(来自[：:]?分享|补档|杂项|剧集|电影|电视剧|全部文件|视频|转存|第一季|正片|全集|未分类|新建文件夹)$');
final _mediaExtension = RegExp(r'\.[a-zA-Z0-9]{2,5}$');
final _ordinal = RegExp(
  r'(?:s(?:eason)?\s*\d{1,3}[. _-]*ep?\s*\d{1,4}|(?:^|[\s_.-])\d{1,2}x\d{1,4}|第\s*[\d零一二三四五六七八九十百两]+\s*[集话話]|(?:^|[ ._\-])(?:ep?|episode)[. _-]*\d{1,4})(?!\d)',
  caseSensitive: false,
);
RegExpMatch? _oneMarker(String label) {
  final marks = _ordinal.allMatches(label).iterator;
  if (!marks.moveNext()) return null;
  final first = marks.current;
  if (!marks.moveNext()) return first;
  final slot = slotOf(first[0]!);
  do {
    if (slotOf(marks.current[0]!, defaultSeason: slot.$1) != slot) return null;
  } while (marks.moveNext());
  return first;
}

String _stem(IndexedVideo f) => normalizeMediaText(f.name).replaceFirst(_mediaExtension, '').trim();

// Remove a noise separator only between Han letters. Never make a URL,
// path, instruction, access token or private label eligible for transmission.
String _safeCue(String raw) {
  if (safeFragment(raw, 160)) return raw;
  final scrubbed = raw.replaceAllMapped(RegExp(r'([\u3400-\u9fff])[#|]+(?=[\u3400-\u9fff])'), (m) => m[1]!);
  if (scrubbed == raw || !safeFragment(scrubbed, 160)) return raw;
  final clean = cleanWorkTitle(scrubbed);
  return safeFragment(clean, 160) ? clean : raw;
}

String _name(IndexedVideo f) {
  final source = _stem(f);
  var name = source.replaceFirst(_release, '').trim();
  if (name != source && !_ordinal.hasMatch(name) && !specialMedia.hasMatch(source) && !_ambiguous.hasMatch(source)) {
    // Some release groups put the SxxEyy marker after 1080p / WEB-DL.
    // Keep that one marker only. Never forward the technical suffix.
    final mark = _oneMarker(source);
    if (mark != null) name = '$name ${mark[0]!.trim()}';
  }
  return _safeCue(name);
}

// Re-evaluate old unresolved and local labels once. Never override manual,
// already accepted or currently in-flight records.
const _policy = 5;
bool _currentPolicy(Data saved, IndexedVideo f) =>
    saved['policy'] == _policy ||
    (saved['policy'] == 4 && saved['status'] != 'extra') ||
    (saved['policy'] == 3 &&
        saved['status'] != 'extra' &&
        !f.name.contains('先导篇') &&
        !f.folders.any((s) => s.contains('先导篇')));
final _seasonToken = RegExp(
  r'(?:^|[ ._\-])s(?:eason)?\s*\d{1,3}(?=e|[ ._\-]|$)|第\s*[\d零一二三四五六七八九十百两]+\s*季',
  caseSensitive: false,
);
final _bare = RegExp(r'^[【\[(]?\s*(\d{1,3})\s*[】\])]?$');
final _tail = RegExp(r'([ ._－\-【\[(])(\d{1,3})(?:[】\])])?$');
final _ambiguous = RegExp(r'(?:^|[ ._])\d{1,3}[-~+&]\d{1,3}$|连播版|合集|合辑', caseSensitive: false);

bool _candidate(String? value) =>
    value != null &&
    safeFragment(value) &&
    !_junk.hasMatch(value) &&
    !specialMedia.hasMatch(value) &&
    !_ambiguous.hasMatch(value) &&
    !RegExp(r'^(?:[\d .()【】_\[\]\-]+|S\d+|第.+季|E\d+)$', caseSensitive: false).hasMatch(value);

String? _parent(IndexedVideo f) {
  if (f.hintTitle.isNotEmpty && !f.bundle && safeFragment(f.hintTitle)) return f.hintTitle;
  for (final folder in f.folders.reversed) {
    final label = _safeCue(normalizeMediaText(folder).replaceFirst(_release, '').replaceFirst(_seasonToken, '').trim());
    if (_candidate(label)) return label;
  }
  return null;
}

// A leaf folder, not the whole share, is a source of neighboring evidence.
String _group(IndexedVideo file) => jsonEncode([_slot(file.key), file.directoryKey, file.folders]);

int? _explicitSeason(IndexedVideo file) {
  for (final raw in [_stem(file), ...file.folders.reversed]) {
    final label = normalizeMediaText(raw);
    if (_seasonToken.hasMatch(label)) return slotOf(label).$1;
  }
  return null;
}

// A suffix such as "片名-03" alone can also be a sequel or edition.
// Only pair it with external episode evidence, never use a year or resolution.
int? _numberHint(String hint) {
  final n = int.tryParse(_bare.firstMatch(hint)?[1] ?? _tail.firstMatch(hint)?[2] ?? '');
  return n == null || n == 0 || const {264, 265, 360, 480, 720}.contains(n) ? null : n;
}

bool _similar(String? left, String right) {
  if (left == null) return false;
  final a = cleanWorkTitle(left).toLowerCase(), b = cleanWorkTitle(right).toLowerCase();
  if (a == b) return true;
  if (a.length != b.length || a.length < 2) return false;
  var equal = 0;
  for (var i = 0; i < a.length; i++) {
    if (a[i] == b[i]) equal++;
  }
  if (equal == 0) return false;
  return (a.length >= 3 && equal == a.length - 1) ||
      (titleInitials(a).length == a.length && matchesInitials(b, titleInitials(a)));
}

String _evidence(IndexedVideo f) => tag([f.name, f.folders, f.directoryKey, f.overrideTitle, f.hintTitle, f.bundle]);
String _semantics(IndexedVideo f) => tag([_name(f), _parent(f), f.overrideTitle, f.hintTitle, f.bundle]);

// A media name record belongs to one binding and one file. Only the compact
// display projection crosses into a shared member's catalogue.
final class NameItem {
  NameItem(this.file, this.data);
  final IndexedVideo file;
  Data data;
  String get ref => data['ref'] as String;
  String get rev => data['rev'] as String;
  String get status => data['status'] as String;
  bool get available => file.available;
  String? get title => data['title'] as String?;
  late final String hint = _name(file);
  late final bool _blockedLeaf =
      specialMediaReason(_stem(file), file.folders) != null ||
      _ambiguous.hasMatch(_stem(file)) ||
      _ordinal.hasMatch(_stem(file)) && _oneMarker(_stem(file)) == null;

  /// The caller checks the paired owner's metadata grant before networking.
  bool canLookupTitle(String query) {
    final name = title;
    if (!available || file.bundle || name == null || !_candidate(query) || status == 'extra') return false;
    final exact = name == query;
    final alias = knownWorkTitle(name, season: data['season'] as int?);
    if (!exact && (alias == null || alias != query)) return false;
    if (status == 'manual' || status == 'provided' || status == 'applied') return true;
    // Local guesses stay local. A match in our finite, vetted list can only
    // disclose a canonical public label, never its raw spelling.
    return status == 'local' && !_blockedLeaf && (data['verified'] == true || alias == query);
  }

  late final int? explicitSeason = _explicitSeason(file);
  late final String group = _group(file);
  late final int? marker = _marker();
  int? _marker() {
    if (_blockedLeaf || specialMedia.hasMatch(hint) || _ambiguous.hasMatch(hint)) return null;
    final found = slotOf(hint).$2;
    return found > 0 ? found : _numberHint(hint);
  }

  bool get locked => file.overrideTitle.isNotEmpty || data['locked'] == true;
  bool get sendable =>
      available &&
      !locked &&
      !_blockedLeaf &&
      safeFragment(hint, 160) &&
      !file.bundle &&
      !specialMedia.hasMatch(hint) &&
      !_ambiguous.hasMatch(hint);
  // A coverage key stays on the TV. Only group matching hints from the
  // same binding, leaf, cut and season. Different spellings need different
  // decisions. Never infer an episode number from the order of the rows.
  String get coverageKey {
    final numbered = marker != null;
    String keyText(String s) {
      if (!numbered) return s;
      if (_ordinal.hasMatch(hint)) return s.replaceFirst(_ordinal, '').trim();
      if (_numberHint(s) != marker) return s;
      if (_bare.hasMatch(s)) return '';
      return s.replaceFirst(_tail, '').trim();
    }

    return jsonEncode([
      group,
      _ordinal.hasMatch(hint),
      file.hintTitle,
      explicitSeason,
      data['season'],
      data['year'],
      data['edition'],
      numbered,
      keyText(hint),
      keyText(title ?? ''),
      data['candidates'],
    ]);
  }

  Data get display => {
    if (locked) 'locked': true,
    for (final k in ['title', 'season', 'episode', 'edition', 'quality', 'year'])
      if (data[k] != null) k: data[k],
  };
  void change(Data patch) {
    data = {...data, ...patch, 'rev': opaque('r')};
  }

  static NameItem parse(IndexedVideo f, Data? old) {
    final row = LocalMovie.parse(f);
    final name = _name(f);
    final supplied = f.hintTitle.isNotEmpty && !f.bundle && safeFragment(f.hintTitle) && !specialMedia.hasMatch(name);
    final title =
        f.overrideTitle.isNotEmpty
            ? f.overrideTitle
            : supplied
            ? f.hintTitle
            : row?.title;
    final human = f.overrideTitle.isNotEmpty;
    final hidden = specialMediaReason(_stem(f), f.folders) != null;
    final candidate = title != null && title.isNotEmpty;
    final maybeEpisode = RegExp(r'^(?:[\[【]?\d{1,3}[\]】]?|[Eｅ]\d+)(?:[ ._\-]|$)', caseSensitive: false).hasMatch(name);
    final dubious =
        !human &&
        !hidden &&
        (row == null ||
            !candidate ||
            (!supplied && (_odd.hasMatch(title) || _junk.hasMatch(title))) ||
            (maybeEpisode && (row.slot.$2 == 0)));
    final recognized = row != null && row.slot.$2 > 0 && title != null && knownWorkTitle(title) != null;
    final recheck =
        !recognized &&
        old != null &&
        !_currentPolicy(old, f) &&
        ['review', 'unknown', 'failed'].contains(old['status']);
    final state =
        hidden
            ? 'extra'
            : human
            ? 'manual'
            : dubious || recheck && !supplied
            ? 'pending'
            : supplied
            ? 'provided'
            : 'local';
    final data = <String, dynamic>{
      'policy': _policy,
      'source': _evidence(f),
      'semantic': _semantics(f),
      'ref': old?['ref'] ?? opaque('f'),
      'rev': opaque('r'),
      'status': state,
      if (!hidden && candidate && (row != null || human)) 'title': title,
      if (row != null) ...{
        'season': row.slot.$1,
        'episode': row.slot.$2,
        'year': row.year,
        'edition': row.edition,
        'quality': row.quality,
      },
    };
    if (old != null &&
        !human &&
        (old['locked'] == true || _currentPolicy(old, f) && old['semantic'] == data['semantic'])) {
      final keep = {...old, 'source': data['source'], 'semantic': data['semantic'], 'quality': data['quality']};
      if (old['semantic'] != data['semantic']) keep['rev'] = opaque('r');
      return NameItem(f, keep);
    }
    return NameItem(f, data);
  }
}

typedef _Pages = Map<String, Data>;
typedef _Input = (List<IndexedVideo>, _Pages, List<String>);

final class NamingIndex {
  NamingIndex(this.member, this.items, this._saved);
  final String member;
  final Map<String, NameItem> items;
  final _Pages _saved;
  static const storage = MethodChannel('living/names');
  static Future<_Pages> _read(String field, String id) async {
    final pages = <String, Data>{};
    var after = '';
    while (true) {
      final rows = await storage.invokeMapMethod<String, String>('list', {field: tag(id), 'after': after});
      if (rows == null || rows.isEmpty) break;
      for (final row in rows.entries) {
        pages[row.key] = jsonDecode(row.value) as Data;
        after = row.key;
      }
    }
    return pages;
  }

  static Future<void> forgetSlot(String slot) async {
    try {
      await storage.invokeMethod<int>('forget', tag(slot));
    } on MissingPluginException {
      return;
    }
  }

  static Future<List<IndexedVideo>> decorate(
    String member,
    List<IndexedVideo> files, {
    void Function(IndexedVideo, NameItem?)? onItem,
  }) async {
    if (member == '儿童' || files.isEmpty) return files;
    try {
      final rows = <String, dynamic>{};
      for (final slot in files.where((f) => f.key.startsWith('q.')).map((f) => _slot(f.key)).toSet()) {
        (await _read('slot', slot)).values.forEach(rows.addAll);
      }
      return [for (final f in files) _decorate(f, rows[f.key] as Data?, onItem)];
    } on Object {
      return files;
    }
  }

  static IndexedVideo _decorate(IndexedVideo f, Data? row, void Function(IndexedVideo, NameItem?)? onItem) {
    final item = row != null && row['source'] == _evidence(f) ? NameItem(f, row) : null;
    onItem?.call(f, item);
    if (item == null) return f;
    // Expose only the absence of a reliable title. A folder fallback may
    // still provide a searchable label when there was no accepted title.
    if (item.status == 'unknown' && !item.locked) {
      return f.withNaming({...item.display, 'unidentified': true});
    }
    return item.title == null ? f : f.withNaming(item.display);
  }

  static Map<String, NameItem> _derive(_Input input) {
    final (files, pages, known) = input;
    final old = <String, dynamic>{};
    pages.values.forEach(old.addAll);
    final rows = <String, NameItem>{};
    final changed = <NameItem>[];
    for (final f in files) {
      final saved = old[f.key] as Data?;
      if (saved != null &&
          saved['source'] == _evidence(f) &&
          (_currentPolicy(saved, f) ||
              saved['locked'] == true ||
              const {'manual', 'applied', 'queued'}.contains(saved['status']))) {
        rows[f.key] = NameItem(f, saved);
      } else {
        final item = NameItem.parse(f, saved);
        rows[f.key] = item;
        changed.add(item);
      }
    }
    // Revisit a previously inconclusive item when NEW local evidence
    // appears, not on every poll, unrelated folder change or user undo.
    final affected = <String, Set<String>>{};
    final added = changed.toSet();
    for (final item in rows.values) {
      if (!item.available || item.locked || item.file.bundle || item.status == 'extra') continue;
      if ((item.status == 'pending' || item.status == 'review' || item.status == 'unknown' || added.contains(item)) &&
          item.data['reverted'] != true) {
        affected[item.group] ??= {};
      }
    }
    for (final item in rows.values) {
      if (item.available && item.status != 'extra' && !item.file.bundle) {
        affected[item.group]?.add(item.data['semantic'] as String? ?? _semantics(item.file));
      }
    }
    final context = {for (final pair in affected.entries) pair.key: tag(pair.value.toList()..sort())};
    final catalog = known.where(_candidate).toSet();
    for (final item in rows.values) {
      if (!item.available || item.locked || item.file.bundle || item.data['reverted'] == true) continue;
      final digest = context[item.group];
      if (digest == null) continue;
      if (added.contains(item)) {
        item.data['context'] = digest;
      } else if (item.status == 'review' || item.status == 'unknown') {
        final suggested = item.data['suggestion'];
        final corroborated =
            suggested is String &&
            catalog.contains(suggested) &&
            !(item.data['candidates'] as List? ?? const []).contains(suggested) &&
            _similar(item.title, suggested);
        if ((corroborated || (item.data['context'] != null && item.data['context'] != digest)) && item.sendable) {
          item.change({'context': digest, 'status': 'pending'});
          changed.add(item);
        }
      }
    }
    if (changed.isEmpty) return rows;
    final numbered = <(String, String), Set<int>>{};
    final anchorsByGroup = <String, Set<String>>{};
    final names = <String, Set<String>>{};
    for (final name in catalog) {
      final key = titleInitials(name);
      if (key.length >= 2) (names[key] ??= {}).add(name);
      if (name.length >= 3) {
        for (final letter in {name[0], name[name.length - 1]}) {
          (names['${name.length}:$letter'] ??= {}).add(name);
        }
      }
    }
    for (final item in rows.values) {
      if (item.available && item.status != 'extra' && !item.file.bundle) {
        final n = _numberHint(item.hint);
        if (n != null && !_ambiguous.hasMatch(item.hint)) {
          (numbered[(item.group, item.hint.replaceFirst(_tail, '').trim())] ??= {}).add(n);
        }
        if (['manual', 'provided', 'local'].contains(item.status) &&
            _candidate(item.title) &&
            (item.data['episode'] as int? ?? 0) > 0) {
          (anchorsByGroup[item.group] ??= {}).add(item.title!);
        }
      }
    }
    for (final item in changed) {
      if (!const {'provided', 'local', 'pending'}.contains(item.status) || item.locked || item.file.bundle) continue;
      final title = item.title ?? item.hint;
      final parent = _parent(item.file);
      final anchors = anchorsByGroup[item.group] ?? const <String>{};
      final number = _numberHint(item.hint);
      final tail = number != null && (item.data['episode'] ?? 0) == 0;
      final label = tail ? title.replaceFirst(_tail, '').trim() : title;
      // Do not treat one unqualified numeric suffix as a television series.
      final siblings = numbered[(item.group, item.hint.replaceFirst(_tail, '').trim())];
      final repeated = tail && siblings != null && (siblings.contains(number - 1) || siblings.contains(number + 1));
      if (item.file.hintTitle.isNotEmpty && parent == item.file.hintTitle && item.file.available) {
        if (tail &&
            !_ambiguous.hasMatch(item.hint) &&
            (_bare.hasMatch(item.hint) || repeated && RegExp(r'0\d{1,2}[】\])]?$').hasMatch(item.hint))) {
          item.data.addAll({
            'title': parent,
            'status': 'provided',
            'season': item.explicitSeason ?? 1,
            'episode': number,
          });
          continue;
        }
      }
      if (item.status == 'provided') continue;
      if (item.status == 'local' && !tail && knownWorkTitle(title) != null) continue;
      final options = <String>{
        if (item.data['suggestion'] case final String suggestion)
          if (catalog.contains(suggestion) && _similar(item.title, suggestion)) suggestion,
        if (item.file.hintTitle.isNotEmpty && item.file.hintTitle == parent) parent!,
        if (anchors.length == 1 &&
            (item.status == 'pending' || _similar(label, anchors.single)) &&
            anchors.single != title)
          anchors.single,
        if (parent != null && parent != title && (item.status == 'pending' || _similar(label, parent))) parent,
      };
      if (label.length >= 2 && !catalog.contains(label)) {
        for (final key in [
          titleInitials(label),
          '${label.length}:${label[0]}',
          '${label.length}:${label[label.length - 1]}',
        ]) {
          for (final name in names[key] ?? const <String>{}) {
            if (_similar(label, name)) options.add(name);
            if (options.length >= 3) break;
          }
          if (options.length >= 3) break;
        }
      }
      if (repeated && _candidate(label)) options.add(label);
      if (item.status == 'local' && !catalog.contains(title) && (options.isNotEmpty || repeated)) {
        item.data['status'] = 'pending';
      }
      if (item.status == 'pending') {
        if (_candidate(title) && title == parent) options.add(title);
        item.data['candidates'] = options.where(_candidate).take(3).toList();
      }
    }
    return rows;
  }

  static Future<NamingIndex> load(String member, List<IndexedVideo> files, List<String> known) async {
    final pages = await _read('owner', member);
    final task = (files, pages, known);
    final rows = files.length > 60 ? await compute(_derive, task) : _derive(task);
    return NamingIndex(member, rows, pages);
  }

  // Page ids remain stable when another directory is added or removed.
  Future<bool> commit({required bool Function() active}) async {
    final groups = <String, List<NameItem>>{};
    for (final i in items.values) {
      (groups[i.file.directoryKey] ??= []).add(i);
    }
    final next = <String, Data>{};
    final writes = <List<String>>[];
    final owner = tag(member);
    var ticks = 0;
    for (final entry in groups.entries) {
      final rows = entry.value..sort((a, b) => a.file.key.compareTo(b.file.key));
      final slot = tag(_slot(rows.first.file.key));
      for (int p = 0; p < rows.length; p += 64) {
        final id = tag([owner, slot, entry.key, p]);
        final page = <String, dynamic>{
          for (int i = p; i < min(p + 64, rows.length); i++) rows[i].file.key: rows[i].data,
        };
        next[id] = page;
        if (!_saved.containsKey(id) || jsonEncode(_saved[id]) != jsonEncode(page)) {
          writes.add([id, owner, slot, jsonEncode(page)]);
        }
        if (++ticks % 8 == 0) {
          await Future<void>.delayed(Duration.zero);
          if (!active()) return false;
        }
      }
    }
    final drop = _saved.keys.where((id) => !next.containsKey(id)).toList();
    if (!active() || writes.isEmpty && drop.isEmpty) return false;
    final span = Trial.start('quark', 'index');
    final stats = {'added': writes.length, 'removed': drop.length};
    try {
      await storage.invokeMethod<void>('commit', {'rows': writes, 'drop': drop});
      span.end(metrics: stats);
    } on Object catch (e) {
      span.end(status: Trial.failure(e), metrics: stats);
      rethrow;
    }
    _saved
      ..clear()
      ..addAll(next);
    return true;
  }

  // A reply is permitted to modify only a locally corroborated title/slot.
  // Transport refs and revisions were checked by validReply before this step.
  bool _matches(NameItem item, Data reply, List<NameItem> peers, Map<NameItem, Data> batch) {
    final title = reply['title'] as String?;
    final clues = reply['evidence'] as List;
    final episode = reply['episode'] as int?, season = reply['season'] as int?;
    final year = reply['year']?.toString();
    final originalYear = item.data['year'];
    final supplied = item.file.hintTitle;
    if (!item.sendable ||
        title == null ||
        !_candidate(title) ||
        (supplied.isNotEmpty && supplied != title) ||
        (reply['alternatives'] as List).isNotEmpty ||
        clues.any(const {'conflict', 'extra_mark', 'multi_mark', 'insufficient'}.contains) ||
        (year != null && originalYear != null && originalYear != '' && year != originalYear)) {
      return false;
    }

    final parent = _parent(item.file);
    final candidate = (item.data['candidates'] as List? ?? const []).contains(title);
    final current = item.title;
    final marker = item.marker;
    final oldEpisode = item.data['episode'] as int? ?? 0;
    final oldSeason = item.data['season'] as int? ?? 0;
    final tail = _numberHint(item.hint);
    final base = current?.replaceFirst(_tail, '').trim();
    final close = _similar(base, title) || (current == null || _bare.hasMatch(item.hint)) && _similar(parent, title);
    final obfuscated = clues.any(const {'homophone', 'glyph', 'alias'}.contains);
    final direct = supplied == title || parent == title && close;
    final plain = _bare.hasMatch(item.hint);
    if (plain && tail == null) return false;
    if (reply['kind'] == 'movie') {
      return marker == null &&
          oldEpisode == 0 &&
          !plain &&
          tail == null &&
          candidate &&
          reply['status'] == 'suggest' &&
          (direct || close && obfuscated);
    }
    if (reply['kind'] != 'episode' ||
        season == null ||
        episode == null ||
        marker != episode ||
        oldEpisode > 0 && oldEpisode != episode ||
        oldSeason > 1 && oldSeason != season) {
      return false;
    }
    final explicit = item.explicitSeason;
    if (explicit != null && explicit != season) return false;
    var trusted = false, consensus = false, adjacent = false;
    for (final peer in peers) {
      if (peer == item || !peer.available || peer.status == 'extra' || peer.file.bundle) continue;
      final other = peer.marker;
      if (other == null || other == episode) continue;
      final neighbor = (other - episode).abs() == 1;
      final corroborated =
          peer.title == title &&
          ['manual', 'provided', 'local'].contains(peer.status) &&
          peer.data['season'] == season &&
          (year == null || peer.data['year'] == null || peer.data['year'] == '' || peer.data['year'] == year);
      if (corroborated) trusted = true;
      final otherReply = batch[peer];
      if (otherReply != null &&
          peer.status == 'queued' &&
          peer.sendable &&
          (peer.file.hintTitle.isEmpty || peer.file.hintTitle == title) &&
          (peer.explicitSeason == null || peer.explicitSeason == season) &&
          (peer.data['year'] == null ||
              peer.data['year'] == '' ||
              otherReply['year'] == null ||
              peer.data['year'] == otherReply['year'].toString()) &&
          otherReply['title'] == title &&
          otherReply['season'] == season &&
          otherReply['episode'] == other &&
          otherReply['kind'] == 'episode' &&
          (otherReply['year'] == null || year == null || otherReply['year'].toString() == year) &&
          (otherReply['alternatives'] as List).isEmpty &&
          !(otherReply['evidence'] as List).any(
            const {'conflict', 'extra_mark', 'multi_mark', 'insufficient'}.contains,
          ) &&
          (otherReply['evidence'] as List).any(const {'homophone', 'glyph', 'alias'}.contains) &&
          _similar(peer.title?.replaceFirst(_tail, '').trim(), title)) {
        consensus = true;
      }
      if (neighbor &&
          (peer.data['season'] == season ||
              peer.explicitSeason == season ||
              season == 1 && peer.explicitSeason == null)) {
        adjacent = true;
      }
    }
    if (explicit == null && season != 1 && !trusted) return false;
    if (plain && parent != null && parent != title && !close && !trusted) return false;
    if ((plain || oldEpisode == 0) && !trusted && !adjacent && supplied.isEmpty) return false;
    // A title invented by the model needs two independent numbered files
    // with matching local spellings or an established same-folder anchor.
    if (reply['status'] == 'review' || !candidate) {
      return (trusted && (plain || direct || close)) || (obfuscated && close && consensus);
    }
    return reply['status'] == 'suggest' &&
        (direct ||
            base == title && adjacent && clues.contains('episode_mark') ||
            trusted && (plain || close || current == null) ||
            close && obfuscated);
  }

  /// Keep the same, rev-bound undo format as a human name.propose command.
  /// The old review state prevents a reverted change from immediately retrying.
  int applyVerified(
    Map<NameItem, Data> batch, {
    required bool autoApply,
    required Data history,
    required int now,
    List<NameItem> siblings = const [],
  }) {
    final groups = <String, List<NameItem>>{for (final item in batch.keys) item.group: []};
    for (final item in items.values) {
      groups[item.group]?.add(item);
    }
    final accepted = {
      if (autoApply)
        for (final entry in batch.entries)
          if (_matches(entry.key, entry.value, groups[entry.key.group]!, batch)) entry.key,
    };
    // Expand only with local facts: the two independent samples must have
    // passed all checks and agree. Their distinct numbers must identify a
    // single-season stem. A sibling retains ITS OWN parsed episode number.
    final resolved = {...batch};
    if (siblings.isNotEmpty) {
      final samples = <String, List<NameItem>>{};
      for (final e in batch.keys) {
        (samples[e.coverageKey] ??= []).add(e);
      }
      for (final e in siblings) {
        if (e.status != 'queued' || !e.sendable || batch.containsKey(e)) continue;
        final sources = samples[e.coverageKey] ?? const <NameItem>[];
        final first = sources.isEmpty ? null : batch[sources.first];
        final agree = first != null && sources.every((s) => batch[s]!['title'] == first['title']);
        final candidate = agree ? first['title'] : null;
        final number = e.marker;
        final season = first?['season'];
        final usable =
            candidate is String &&
            autoApply &&
            sources.length == 2 &&
            sources.every(accepted.contains) &&
            sources.map((s) => s.marker).toSet().length == 2 &&
            sources.every((s) => batch[s]!['season'] == season && batch[s]!['kind'] == 'episode') &&
            sources.map((s) => batch[s]!['year']).whereType<int>().toSet().length <= 1 &&
            number != null &&
            number > 0 &&
            number <= 9999 &&
            season is int &&
            (e.explicitSeason == null || e.explicitSeason == season) &&
            (e.file.hintTitle.isEmpty || e.file.hintTitle == candidate) &&
            (e.data['episode'] == null || e.data['episode'] == 0 || e.data['episode'] == number) &&
            (e.data['season'] == null || e.data['season'] == 0 || e.data['season'] == season);
        if (usable) accepted.add(e);
        resolved[e] = {
          'title': candidate,
          'status': sources.isNotEmpty && sources.every((s) => batch[s]!['status'] == 'unknown') ? 'unknown' : 'review',
          if (usable) ...{'season': season, 'episode': number},
        };
      }
    }
    history.removeWhere((_, v) => (v as Data)['until'] as int < now);
    var applied = 0;
    for (final entry in resolved.entries) {
      final e = entry.key, r = entry.value;
      if (e.locked || !e.available || e.status != 'queued') continue;
      final suggestion = <String, dynamic>{
        'status': r['status'] == 'unknown' ? 'unknown' : 'review',
        'suggestion': r['title'],
        'suggestedseason': r['season'],
        'suggestedepisode': r['episode'],
        'policy': _policy,
      };
      if (!accepted.contains(e)) {
        e.change(suggestion);
        continue;
      }
      final season = r['season'] as int? ?? 0;
      final episode = r['episode'] as int? ?? 0;
      if (r['title'] == e.title && season == e.data['season'] && episode == e.data['episode']) {
        e.change({...suggestion, 'status': e.file.hintTitle.isNotEmpty ? 'provided' : 'local', 'verified': true});
        continue;
      }
      final id = opaque('b');
      final before =
          <String, dynamic>{...e.data, ...suggestion, 'reverted': true}
            ..remove('batch')
            ..remove('before');
      e.change({
        ...suggestion,
        'status': 'applied',
        'title': r['title'],
        'season': season,
        'episode': episode,
        'batch': id,
        'before': before,
      });
      history[id] = {'op': 'name.propose', 'ref': e.ref, 'rev': e.rev, 'until': now + 604800};
      applied++;
    }
    while (history.length > 500) {
      history.remove(history.keys.first);
    }
    return applied;
  }

  Data query(NameItem item) {
    final same = items.values.where(
      (e) =>
          e.available &&
          e.group == item.group &&
          e.ref != item.ref &&
          e.status != 'extra' &&
          e.marker != null &&
          e.marker! <= 9999 &&
          !e.file.bundle,
    );
    return {
      'ref': item.ref,
      'rev': item.rev,
      'nameHint': item.hint,
      'parentHint': _parent(item.file),
      'neighbors': same.map((i) => 'S${i.explicitSeason ?? 1}E${i.marker}').take(4).toList(),
      'candidates': item.data['candidates'] ?? <String>[],
    };
  }
}
