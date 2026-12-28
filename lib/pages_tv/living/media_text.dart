// Normalize only media text. Directory authorization compares the original string.
part 'simplified_media_table.dart';

// Labels describing a file and labels describing a *collection* are not
// interchangeable. A range in a folder is normal ("第1-8季", "E01-E10").
const _extraLabel = r'花絮|预告|先导[片篇]|特辑|特典|幕后|片段|番外|解说|片花|预览|(?:上|下)半集|(?:trailer|featurette|sample|teaser|extras?)\b';
const _zeroLabel = r'第\s*[零〇0]+\s*[集话話季]|(?:^|[^a-z])(?:s(?:eason)?\s*0+(?=e|[ ._\-]|$)|ep?\s*0+(?!\d))';
// Collect *whole* tokens before deciding whether both sides describe
// episodes. Never let a substring in a codec, date or checksum act as "E".
final _range = RegExp(
  r'(?:(s(?:eason)?\s*\d{1,3})[ ._-]*ep?|(?:^|[^a-z0-9])ep?|第)\s*(\d{1,4})[集话話]?'
  r'\s*[-‐–—~至到+、]\s*((s(?:eason)?\s*\d{1,3}[ ._-]*)?ep?|第)?\s*(\d+)([集话話]?)',
  caseSensitive: false,
);
final _attached = RegExp(r'^[a-z0-9]|^(?:帧|码率|年|月|日|位|版|季|声道|比特|台|字幕)|^\.\d{1,2}(?![a-z0-9])', caseSensitive: false);
final _bonus = RegExp(_extraLabel, caseSensitive: false);
final _zero = RegExp(_zeroLabel, caseSensitive: false);
bool _hasRange(String stem) {
  for (final match in _range.allMatches(stem)) {
    final first = int.parse(match[2]!);
    final raw = match[5]!;
    if (raw.length > 4) continue;
    final next = int.parse(raw);
    final tail = stem.substring(match.end);
    if (next == 0 || _attached.hasMatch(tail)) continue;
    if (match[4] != null) {
      final season = int.tryParse(match[1]?.replaceAll(RegExp(r'\D'), '') ?? '');
      if (season != int.tryParse(match[4]!.replaceAll(RegExp(r'\D'), ''))) return true;
    }
    if (first == next) {
      if (RegExp(r'^\.\s+\d').hasMatch(tail)) return true;
      continue;
    }
    if (match[3] != null || match[6]!.isNotEmpty) return true;
    // Plain right-hand numbers are lower-confidence. A 4-digit year,
    // bare resolution, encoder suffix or a numeric date is not an episode.
    if (raw.length == 4 || const {264, 265, 360, 480, 540, 576, 720}.contains(next)) continue;
    if (RegExp(r'^[-.]\d{1,2}[-.]\d{2,4}(?!\d)').hasMatch(tail)) continue;
    return true;
  }
  return false;
}

const specialMedia = _SpecialMedia();

final class _SpecialMedia {
  const _SpecialMedia();
  bool hasMatch(String text) => _bonus.hasMatch(text) || _zero.hasMatch(text) || _hasRange(text);
}

final _pack = RegExp(
  r'(?:[+＋&含]|.+(?:送|附|赠|收录|包括)|正片[和及与、加带]|\bwith\b)\s*[【（(]?\s*(?:独家|精彩|全部|完整|全套|全|高清|所有|特别)*\s*(?:' +
      _extraLabel +
      r')',
  caseSensitive: false,
);
final _numbered = RegExp(
  r'(?:s(?:eason)?\s*\d+[ ._-]*ep?|(?:^|[ ._-])ep?|第)\s*\d+|(?:^|[ ._-])\d{1,2}x\d+|^\[?\d{1,3}\]?(?:$|[ ._\-])',
  caseSensitive: false,
);

/// Keep this diagnostic categorical. Paths and filenames stay on the TV.
String? specialMediaReason(String stem, Iterable<String> folders) {
  if (_bonus.hasMatch(stem)) return 'leaf_extra';
  if (_zero.hasMatch(stem)) return 'leaf_zero';
  if (_hasRange(stem)) return 'leaf_multi';
  for (final path in folders) {
    final folder = normalizeMediaText(path);
    if (_zero.hasMatch(folder)) return 'folder_zero';
    if (!_bonus.hasMatch(folder)) continue;
    // "全8季 + 花絮" may contain standard episodes. A dedicated nested
    // "花絮" folder still excludes its files even if numbered like episodes.
    if (!_pack.hasMatch(folder) || !_numbered.hasMatch(stem)) return 'folder_extra';
  }
  return null;
}

final _hanCount = RegExp(r'第\s*([零〇壹贰貳叁參肆伍陆陸柒捌玖拾佰十百两兩一二三四五六七八九0-9]+)\s*([话話集季])');
String normalizeMediaText(String input) {
  final text = String.fromCharCodes(
    input.runes.map(
      (r) =>
          r >= 0xff01 && r <= 0xff5e
              ? r - 0xfee0
              : r == 0x3000
              ? 32
              : r,
    ),
  );
  return text.replaceAllMapped(_hanCount, (m) {
    const a = '〇壹贰貳叁參肆伍陆陸柒捌玖拾佰兩';
    const b = '零一二二三三四五六六七八九十百两';
    final digits = m[1]!.split('').map((c) => a.contains(c) ? b[a.indexOf(c)] : c).join();
    return '第$digits${m[2]}';
  });
}

int? mediaOrdinal(String? text) {
  if (text == null || text.isEmpty) return null;
  final n = int.tryParse(text);
  if (n != null) return n;
  if (!text.contains('十') && !text.contains('百')) {
    final digits = text.replaceAll('两', '二').split('').map('零一二三四五六七八九'.indexOf);
    if (!digits.contains(-1)) return int.tryParse(digits.join());
  }
  var sum = 0, digit = 0;
  for (final char in text.replaceAll('两', '二').split('')) {
    if (char == '十' || char == '百') {
      sum += (digit == 0 ? 1 : digit) * (char == '十' ? 10 : 100);
      digit = 0;
    } else {
      final v = '零一二三四五六七八九'.indexOf(char);
      if (v < 0) return null;
      digit = v;
    }
  }
  return sum + digit;
}

String simplifiedMedia(String value) => String.fromCharCodes(value.runes.map((r) => _map[r] ?? r));
final _map = {for (var i = 0; i < _traditional.length; i++) _traditional.codeUnitAt(i): _simplified.codeUnitAt(i)};
