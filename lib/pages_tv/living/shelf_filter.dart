import 'media_text.dart';

// Only classify standalone labels. A grouped variety show has its real
// title here, with the individual parts remaining in the episode picker.
final _part = RegExp(
  r'^(?:(?:19|20)\d{2}[-./年]?\d{1,2}[-./月]?\d{1,2}日?[\s._-]*)?'
  r'第\s*[0-9一二三四五六七八九十百零两]+\s*期'
  r'(?:$|[\s·:._\-上下中（(【]|纯享|加更|还有加更|精编|抢先|花絮|会员|正片)',
);
final _datePart = RegExp(r'^(?:19|20)\d{2}[-./年]?\d{1,2}[-./月]?\d{1,2}日?[\s._-]*(?:$|纯享|加更|精编|花絮|片段)');
final _ordinal = RegExp(r'^(?:s\d{1,3}(?:e\d{1,4})?|ep?\d{1,4}|第[0-9一二三四五六七八九十百零两]+[季集话])$', caseSensitive: false);
final _separator = RegExp(r'[\s._,:：/\\+&·|#【】\[\]（）()《》\-]+');
final _tag = RegExp(
  r'国内版|海外版|国际版|国语版?|英语版?|粤语版?|日语版?|韩语版?|普通话|原声|国粤|中英文|中英|'
  r'中文字幕|中字|双字|字幕|双语|双音轨|音轨|多音轨|无字幕|简体|繁体|简繁|简中|繁中|'
  r'未命名|新建文件夹|未知片名|无标题|正片|高清|超清|蓝光|杜比视界|导演剪辑版|加长版|'
  r'proxies|proxy|untitled|unknown|(?:480|720|1080|2160|4320)[pi]|[248]k|uhd|fhd|bd|'
  r'bluray|webdl|webrip|remux|hdr10|hdr|hd|sdr|dovi|hevc|av1|[xh]26[45]|aac|flac|dts|atmos|10bit|8bit',
  caseSensitive: false,
);

/// Evaluated once while grouping private files. Artwork availability and
/// the user's viewing history are deliberately not evidence of a title.
String? shelfExclusion(String title, {required bool unidentified}) {
  final text = simplifiedMedia(normalizeMediaText(title)).trim();
  if (_part.hasMatch(text) || _datePart.hasMatch(text)) return 'segment';
  final label = text.replaceAll(_separator, '');
  if (label.isEmpty || _ordinal.hasMatch(label)) return 'unidentified';
  // Consume the entire label. Language or codec suffixes on named works
  // are harmless. Do not drop a numeric film title based on digits alone.
  var offset = 0;
  while (offset < label.length) {
    final token = _tag.matchAsPrefix(label, offset);
    if (token == null) break;
    offset = token.end;
  }
  if (offset == label.length) return 'label';
  return unidentified ? 'unidentified' : null;
}
