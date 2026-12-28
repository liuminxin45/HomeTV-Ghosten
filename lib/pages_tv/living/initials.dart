import 'dart:typed_data';

part 'initials_table.dart';

final _spaces = RegExp(r'\s+');

/// A local search key, never an identity or a word to send to providers.
/// Store one dense primary spelling and allocate a bitset only for a title
/// containing alternative initials. No expansion into all pronunciation paths.
final class InitialsIndex {
  factory InitialsIndex(String name) {
    final result = StringBuffer();
    Uint32List? choices;
    for (final code in name.toLowerCase().runes) {
      if (code >= 97 && code <= 122 || code >= 48 && code <= 57) {
        result.writeCharCode(code);
        continue;
      }
      final first = code >= 0x3400 && code < 0xa000 ? _initials.codeUnitAt(code - 0x3400) : _supplementary[code];
      if (first == null || first == 32) continue;
      if (_alternates[code] case final mask?) {
        choices ??= Uint32List(name.length);
        choices[result.length] = mask;
      }
      result.writeCharCode(first);
    }
    return InitialsIndex._(result.toString(), choices);
  }

  InitialsIndex._(this.primary, this._choices);
  final String primary;
  final Uint32List? _choices;

  /// Compare a contiguous ASCII query at all possible word offsets.
  /// Positions with no alternate must agree exactly, including all digits.
  bool contains(String key) {
    if (key.isEmpty || key.length > primary.length) return false;
    if (primary.contains(key)) return true;
    final masks = _choices;
    if (masks == null) return false;
    final end = primary.length - key.length;
    start:
    for (var offset = 0; offset <= end; offset++) {
      for (var j = 0; j < key.length; j++) {
        final q = key.codeUnitAt(j);
        final i = offset + j;
        if (q == primary.codeUnitAt(i)) continue;
        if (q < 97 || q > 122 || masks[i] & (1 << (q - 97)) == 0) continue start;
      }
      return true;
    }
    return false;
  }
}

String titleInitials(String name) => InitialsIndex(name).primary;

bool matchesInitials(String title, String query) =>
    InitialsIndex(title).contains(query.toLowerCase().replaceAll(_spaces, ''));
