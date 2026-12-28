import 'media_text.dart';
import 'quark_index.dart';

// Full show labels only, never a loose substring or a user directory name.
const _shows = {'现在就出发', '奔跑吧', '极限挑战', '你好星期六', '快乐再出发', '向往的生活', '王牌对王牌', '花儿与少年'};
final _show = RegExp(r'^([\u3400-\u9fff]{3,12}?)(?:\s*第([一二三四五六七八九十]|\d{1,2})季)?$');
final _segment = RegExp(
  r'^(20\d\d)-(\d\d)-(\d\d)[ ._]+第\s*(\d{1,3})\s*期\s*([上中下]?)(纯享|还有加更|加更)?'
  r'(?:[·•]([\u3400-\u9fffA-Za-z]{1,24}))?$',
);
final _extension = RegExp(r'\.[a-zA-Z0-9]{2,5}$');
final _release = RegExp(r'[ ._-]+(?:1080p|2160p|4k|720p)(?:[ ._-]+(?:HDR|HEVC|H26[45]))?$', caseSensitive: false);

typedef VarietyPart = ({String title, String year, int? season, String label, String stem});

VarietyPart? varietyPart(IndexedVideo file) {
  if (file.overrideTitle.isNotEmpty || file.naming?['locked'] == true || !file.name.contains('期')) return null;
  final stem = normalizeMediaText(file.name).replaceFirst(_extension, '').trim();
  final label = stem.replaceFirst(_release, '');
  final segment = _segment.firstMatch(label);
  if (segment == null || specialMediaReason(stem, file.folders) != null) return null;
  final date = label.substring(0, 10);
  final day = DateTime.tryParse(date);
  if (day == null || day.toIso8601String().substring(0, 10) != date || int.parse(segment[4]!) == 0) return null;
  if (segment[7] != null && segment[6] == null) return null;
  final names = <String>{}, seasons = <int>{};
  for (final raw in [if (!file.bundle) file.hintTitle, ...file.folders]) {
    final name = _show.firstMatch(simplifiedMedia(normalizeMediaText(raw)).trim());
    if (name == null || !_shows.contains(name[1])) continue;
    names.add(name[1]!);
    if (name[2] case final String s) {
      final number = int.tryParse(s) ?? '零一二三四五六七八九十'.indexOf(s);
      if (number < 1) return null;
      seasons.add(number);
    }
  }
  if (names.length != 1 || seasons.length > 1) return null;
  final season = seasons.firstOrNull;
  final title = season == null ? names.single : '${names.single} 第$season季';
  final mapped = file.naming;
  if (mapped != null &&
      ((mapped['episode'] as int? ?? 0) > 0 ||
          (mapped['year'] != '' && mapped['year'] != null && mapped['year'] != segment[1]))) {
    return null;
  }
  if (mapped?['title'] case final String prior) {
    if (!{label, stem, title, names.single, file.hintTitle}.contains(prior)) return null;
  }
  if (!file.bundle &&
      file.hintTitle.isNotEmpty &&
      !_shows.contains(_show.firstMatch(simplifiedMedia(file.hintTitle.trim()))?[1])) {
    return null;
  }
  return (title: title, year: segment[1]!, season: season, label: label, stem: stem);
}
