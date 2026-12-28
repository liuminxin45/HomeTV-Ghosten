/// Numeric identifiers shared by the player, library and detail page.
/// An extra or an ambiguous multipart title never counts as an episode.
final _episode = RegExp(r'^(?:(?:第\s*(\d+)\s*季|S(\d+))\s*)?(?:第\s*(\d+)\s*[集话話]|(?:EP?)?(\d+))$', caseSensitive: false);

final _finale = RegExp(r'\s*(?:已?完结|大结局|收官)$');

typedef EpisodeNumber = ({int season, int number});

EpisodeNumber? episodeNumber(String label) {
  final raw = label.trim();
  final match = _episode.firstMatch(raw.replaceFirst(_finale, ''));
  if (match == null) return null;
  final season = int.tryParse(match[1] ?? match[2] ?? '1');
  final number = int.tryParse(match[3] ?? match[4]!);
  if (season == null || season < 1 || season > 999 || number == null || number < 1 || number > 9999) return null;
  return (season: season, number: number);
}

bool consecutiveEpisodes(String from, String to) {
  final a = episodeNumber(from), b = episodeNumber(to);
  return a != null && b != null && a.season == b.season && a.number + 1 == b.number;
}
