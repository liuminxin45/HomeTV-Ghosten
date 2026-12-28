import 'cloud_catalog.dart';
import 'cloud_dav.dart';
import 'cloud_library.dart';
import 'search_provider.dart';

/// Ephemeral result for an explicitly private search. The path is relative
/// to the connected folder; it is never a playable or authenticated URL.
final class CloudHit {
  const CloudHit({required this.title, required this.path, required this.caption});

  final String title;
  final String path;
  final String caption;
}

abstract interface class PrivateSearchProvider {
  List<CloudHit> titles(String query);
}

/// Search the user's cached index only. Account access, subtitle resolution
/// and permission checks belong to the cloud player, after selection.
final class CloudSearchProvider implements LocalSearchProvider<CloudEntry>, PrivateSearchProvider {
  const CloudSearchProvider(this._library);

  final CloudLibrary _library;

  @override
  List<CloudEntry> search(String query) {
    final text = query.trim();
    if (text.isEmpty) return const [];
    final matches = _library.search(text);
    if (matches.isEmpty) return const [];
    final byPath = _library.catalog.byPath;
    final matchedPaths = {for (final entry in matches) entry.path};
    final last = _library.lastPlayed;
    final seen = <CloudTitle>{};
    final result = <CloudEntry>[];
    for (final file in matches) {
      final title = byPath[file.path];
      if (title == null || !title.series) {
        // Audio and films from different directories have separate identities.
        result.add(file);
      } else if (seen.add(title)) {
        // A match on an episode filename takes precedence over a bookmark
        // outside the matching subset. The catalog already sorts season/episode.
        final resume = _library.resume(title, last[title]);
        result.add(
          resume != null && matchedPaths.contains(resume.path)
              ? resume
              : title.parts.firstWhere((part) => matchedPaths.contains(part.file.path)).file,
        );
      }
    }
    return result;
  }

  @override
  List<CloudHit> titles(String query) => search(query).map(_hit).toList(growable: false);

  CloudHit _hit(CloudEntry entry) {
    final title = _library.catalog.byPath[entry.path];
    final name = title?.name ?? entry.label.substring(0, entry.label.lastIndexOf('.'));
    return CloudHit(title: name.isEmpty ? entry.label : name, path: entry.path, caption: title?.summary ?? '音乐');
  }
}
