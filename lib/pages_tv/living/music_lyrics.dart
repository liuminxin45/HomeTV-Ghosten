/// Timings are only accepted from an existing connected-library or local
/// transcript. Offsets into text are UTF-16 offsets used by TextPainter.
class MusicCue {
  const MusicCue(this.start, this.end, this.from, this.to);
  final int start, end, from, to;
}

class MusicWords {
  MusicWords._(this.text, this.cues, this.plain);
  final Map<int, String> text;
  final Map<int, List<MusicCue>> cues;
  final String plain;

  static final _line = RegExp(r'\[(\d{1,3}):([0-5]\d)(?:[.:](\d{1,3}))?\]');
  static final _mark = RegExp(r'<(\d{1,3}):([0-5]\d)(?:[.:](\d{1,3}))?>');
  static final _yrc = RegExp(r'^\[(\d{1,9}),(\d{1,8})\]');
  static final _word = RegExp(r'\((\d{1,9}),(\d{1,8})(?:,\d{1,4})?\)');
  static final _offset = RegExp(r'^\[offset:\s*([+-]?\d{1,7})\]', caseSensitive: false, multiLine: true);
  static final _meta = RegExp(r'^\[(?:ar|al|ti|by|re|ve|au|length|offset|id|language):', caseSensitive: false);
  static int _ms(Match m) =>
      (int.parse(m[1]!) * 60 + int.parse(m[2]!)) * 1000 + int.parse((m[3] ?? '').padRight(3, '0'));

  static MusicWords parse(String raw) {
    final text = <int, String>{}, cues = <int, List<MusicCue>>{}, plain = <String>[];
    if (raw.length > 64000) return MusicWords._(text, cues, '');
    final offset = int.tryParse(_offset.firstMatch(raw)?[1] ?? '') ?? 0;
    for (final input in raw.split('\n').take(2400)) {
      final line = input.trim();
      if (line.isEmpty || line.length > 2048 || _meta.hasMatch(line) || line.startsWith('{"t":')) continue;
      final y = _yrc.firstMatch(line);
      final times = _line.allMatches(line).map(_ms).toList();
      if (y == null && times.isEmpty) {
        plain.add(line);
        continue;
      }
      final base = y == null ? times.first : int.parse(y[1]!);
      final stop = y == null ? null : base + int.parse(y[2]!);
      final body = (y == null ? line.replaceAll(_line, '') : line.substring(y.end)).trim();
      final tags = (y == null ? _mark : _word).allMatches(body).toList();
      if (tags.length > 256) continue;
      final parts = <MusicCue>[];
      final out = StringBuffer(body.substring(0, tags.isEmpty ? body.length : tags.first.start));
      var valid = true;
      for (final (index, tag) in tags.indexed) {
        final next = tags.elementAtOrNull(index + 1);
        final value = body.substring(tag.end, next?.start ?? body.length);
        if (value.isEmpty) continue;
        final from = out.length;
        out.write(value);
        final start = y == null ? _ms(tag) : int.parse(tag[1]!);
        // Enhanced LRC may omit the terminal timestamp. The final segment
        // lights up at its supplied start without estimating its duration.
        final end = y == null ? (next == null ? start : _ms(next)) : start + int.parse(tag[2]!);
        if (start < base ||
            end < start ||
            stop != null && end > stop + 150 ||
            parts.isNotEmpty && parts.last.start > start) {
          valid = false;
        }
        parts.add(MusicCue(start + offset, end + offset, from, out.length));
      }
      final value = out.toString();
      if (value.trim().isEmpty) continue;
      for (final at in (y == null ? times : [base])) {
        final stamp = (at + offset).clamp(0, 86400000);
        text[stamp] = value;
        cues.remove(stamp);
        if (valid && parts.isNotEmpty && times.length <= 1) cues[stamp] = parts;
      }
    }
    return MusicWords._(text, cues, text.isEmpty ? plain.join('\n') : '');
  }
}
