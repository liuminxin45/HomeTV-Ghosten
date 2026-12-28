// A station identifier, bitrate, episode number or date is not a resolution.
// Require a unit, a conventional pair of dimensions, or an explicit quality tag.
final _resolutions = <RegExp, String>{
  for (final spec in const [
    ('8K', '4320', '7680', '8K'),
    ('4K', '2160', '3840', '4K|UHD'),
    ('2K', '1440', '2560', '2K|QHD'),
    ('1080P', '1080', '1920', 'FHD'),
    ('720P', '720', '1280', null),
    ('480P', '480', '854', null),
    ('360P', '360', '640', null),
  ])
    RegExp(
          '(?:^|[^A-Z0-9])(?:${spec.$2}\\s*[PI](?:24|25|30|50|60|120)?|${spec.$3}\\s*[X×]\\s*${spec.$2}[PI]?'
          '${spec.$4 == null ? "" : "|${spec.$4}"})(?![A-Z0-9])',
          caseSensitive: false,
        ):
        spec.$1,
  RegExp('高清'): '高清',
};

String? resolutionLabel(String description) {
  for (final e in _resolutions.entries) {
    if (e.key.hasMatch(description)) return e.value;
  }
  return null;
}
