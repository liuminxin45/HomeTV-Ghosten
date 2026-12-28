import 'media_text.dart';

/// Preserve the actual label used by existing history keys. Detect it before
/// feed metadata is stripped or an alternate title could hide a different cut.
final workEditionPattern = RegExp(
  r'导演剪辑版?|导演版|加长版|院线版|(?:未|无)删减版?|特别剪辑版?|重制版|'
  r'導演剪輯版?|導演版|加長版|院線版|(?:未|無)刪減版?|特別剪輯版?|重製版|'
  r'\bextended(?:[ ._-]cut)?\b|\bdirector.?s[ ._-]cut\b|\bremastered\b|\buncut\b|\btheatrical[ ._-]cut\b',
  caseSensitive: false,
);
String workEdition(String text) => workEditionPattern.firstMatch(text)?[0] ?? '';

/// Verified alternate spellings. A name alone never bridges years, media
/// types, seasons or editions. Aliases also power searches after consolidation.
const _titles = <String, List<String>>{
  '名姝': ['Harlots'],
  '聪明镇': ['聰明鎮', 'Bloody Smart'],
  '甄嬛传': ['后宫·甄嬛传', 'Empresses in the Palace'],
  '权力的游戏': ['Game of Thrones', '冰与火之歌：权力的游戏'],
  '龙之家族': ['House of the Dragon', '权力的游戏前传：龙之家族', '权力的游戏前传：龙族'],
  '金粉世家': ['The Story of a Noble Family'],
  '隐瞒之事': ['True Love in Disguise'],
  '武林外传': ['My Own Swordsman'],
  '现在就出发': ['Natural High'],
  '田耕纪': ['Romance on the Farm'],
  '琅琊榜': ['Nirvana in Fire'],
  '庆余年': ['Joy of Life'],
  '狂飙': ['The Knockout'],
  '绝命毒师': ['Breaking Bad'],
  '风骚律师': ['Better Call Saul'],
  '最后生还者': ['The Last of Us'],
  '怪奇物语': ['Stranger Things'],
  '老友记': ['Friends', '六人行'],
  '生活大爆炸': ['The Big Bang Theory'],
  '神探夏洛克': ['Sherlock'],
  '纸牌屋': ['House of Cards'],
  '西部世界': ['Westworld'],
  '唐朝诡事录': ['Strange Tales of Tang Dynasty'],
};

// Film spellings are confined to the local projection and catalogue. In
// particular, a private file called 朋友 or 姐姐 must never gain online lookup
// permission merely because its name also appears in this list.
const _films = <String, List<String>>{
  '阿凡达': ['Avatar'],
  '阿凡达：水之道': ['Avatar The Way of Water'],
  '阿凡达：火与烬': ['Avatar Fire and Ash'],
  '孤胆特工': ['孤胆特工大叔', 'The Man from Nowhere'],
  '黄海': ['The Yellow Sea'],
  '金福南杀人事件始末': ['Bedevilled'],
  '姐姐': ['姐姐韩国动作'],
  '蒙太奇': [],
  '朋友': [],
  '熔炉': ['熔炉 Silenced'],
  '神之一手：鬼手篇': ['神之一手鬼手', 'The Divine Move 2 The Wrathful'],
  '与犯罪的战争：坏家伙的全盛时代': ['Nameless Gangster Rules of the Time', '与犯罪的战争'],
  '追击者': ['追击者 The Chaser', 'The Chaser'],
};

final _punctuation = RegExp(r'[\s·.：:•、_\-《》]+');
String _key(String s) => s.toLowerCase().replaceAll(_punctuation, '');
final _index = <String, String>{
  for (final entry in _titles.entries)
    for (final name in [entry.key, ...entry.value]) _key(simplifiedMedia(normalizeMediaText(name))): entry.key,
};

final _filmIndex = <String, String>{
  for (final entry in _films.entries)
    for (final name in [entry.key, ...entry.value]) _key(name): entry.key,
};
final _releaseTag = RegExp(
  r'(?:[ ._-]+(?:USA|BD|HD|BDRip|Blu[ .-]?Ray)|(?:韩语|韩语中字|韩语中文字幕|英语中字|原声中字))+$',
  caseSensitive: false,
);
String? _filmName(String title) => _filmIndex[_key(title.replaceFirst(_releaseTag, ''))];

// These labels distinguish actual copies. Only share the poster lookup,
// leaving the edition and its separate playback position intact.
final _cutLabel = RegExp(r'(?:\s*-\s*Edition|\d{2,3}分钟版)(?:\s*·\s*Extended)?$', caseSensitive: false);
String catalogWorkTitle(String title) {
  final value = cleanWorkTitle(title);
  if (value == '朋友1') return '朋友';
  final cut = _cutLabel.firstMatch(value);
  if (cut == null) return value;
  return _filmName(value.substring(0, cut.start).trim()) ?? value;
}

// Apply only within Han words. In particular, never strip a URL, path,
// edition, date, digit, or trailing subtitle to obtain a catalogue hit.
final _gaps = RegExp(r'([\u3400-\u9fff])[\s|丨∣│#*~^※_]+(?=[\u3400-\u9fff])');
final _initial = RegExp(r'([\u3400-\u9fff])[-_|丨∣│#*~^※]+[a-zA-Z][\s\-_|丨∣│#*~^※]+(?=[\u3400-\u9fff])');
final _distractor = RegExp(r'([\u3400-\u9fff])[a-zA-Z](?=[\u3400-\u9fff])');
final _space = RegExp(r'\s+');

String _clean(String title) =>
    simplifiedMedia(normalizeMediaText(title)).trim().replaceAllMapped(_gaps, (m) => m[1]!).replaceAll(_space, ' ');

String? _known(String value) {
  final direct = _index[_key(value)];
  if (direct != null || value.length > 96) return direct;
  // A mixed-script token can be meaningful. Ignore an inserted letter only
  // if the entire result is an independently known, unambiguous title.
  if (!_initial.hasMatch(value) && !_distractor.hasMatch(value)) return null;
  final bare = value.replaceAllMapped(_initial, (m) => m[1]!).replaceAllMapped(_distractor, (m) => m[1]!);
  return _index[_key(bare)];
}

// An independent SxxEyy or folder season must agree with the compact
// suffix. Never turn the sequel number of an arbitrary film into a season.
final _compactSeason = RegExp(r'^((?:19|20)\d\d)([\u3400-\u9fff]{2,30})([1-9]\d?)$');
({String title, String year})? compactWorkSeason(String title, int season) {
  if (season < 1 || season > 99) return null;
  final m = _compactSeason.firstMatch(_clean(title));
  if (m == null || int.parse(m[3]!) != season) return null;
  final name = _known(m[2]!);
  return name == null ? null : (title: name, year: m[1]!);
}

/// For local matching only. Remote use still requires the caller's consent
/// and safety checks. This function is deliberately not a credential filter.
String? knownWorkTitle(String title, {int? season}) =>
    _known(_clean(title)) ?? (season == null ? null : compactWorkSeason(title, season)?.title);

String cleanWorkTitle(String title) {
  final value = _clean(title);
  return _known(value) ?? _filmName(value) ?? value;
}

List<String> workAliases(String title) {
  final name = knownWorkTitle(title) ?? _filmName(_clean(title));
  return name == null ? const [] : [name, ...(_titles[name] ?? _films[name]!)];
}
