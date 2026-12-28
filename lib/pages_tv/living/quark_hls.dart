part of 'media_stream.dart';

bool isQuarkPlaylistUri(Uri uri) {
  if (!_trustedQuarkUri(uri)) return false;
  try {
    return uri.pathSegments.join('/').toLowerCase().endsWith('.m3u8');
  } on FormatException {
    return false;
  }
}

const _invalidList = FormatException('Unsupported Quark playlist');
const _playlistBytes = 4 * 1024 * 1024;
const _maxResources = 16384;
typedef _HlsResource = ({Uri url, bool playlist});
typedef _Register = String Function(_HlsResource);

/// Only complete, validated manifests are returned to the local player.
typedef _Manifest = ({Uri base, String body});

Map<String, String> _mediaHeaders(Uri root, Uri url, Map<String, String> headers) =>
    url.origin == root.origin
        ? headers
        : {
          for (final e in headers.entries)
            if (const {'origin', 'referer', 'user-agent'}.contains(e.key.toLowerCase())) e.key: e.value,
        };

Future<_Manifest> _readQuarkPlaylist(HttpClient client, Uri uri, Map<String, String> headers) async {
  var base = uri;
  final response = await requestCloudMedia(client, uri, headers, playlist: true, onLocation: (url) => base = url);
  if (response.statusCode != 200 || response.contentLength > _playlistBytes) {
    debugPrint('LivingMedia hls http=${response.statusCode} oversized=${response.contentLength > _playlistBytes}');
    await response.listen(null).cancel();
    throw _invalidList;
  }
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in response.timeout(const Duration(seconds: 8))) {
    if (bytes.length + chunk.length > _playlistBytes) throw _invalidList;
    bytes.add(chunk);
  }
  final body = utf8.decode(bytes.takeBytes());
  if (!body.startsWith('#EXTM3U')) {
    debugPrint('LivingMedia hls invalidHeader');
    throw _invalidList;
  }
  return (base: base, body: body);
}

String _rewriteQuarkPlaylist(_Manifest manifest, _Register register, {void Function(_HlsResource)? first}) {
  final (:base, :body) = manifest;
  final output = StringBuffer();
  var count = 0, refs = 0;
  String rewrite(String raw, {bool playlist = false, bool media = false}) {
    if (++refs > _maxResources || raw.isEmpty || raw.length > 16384 || raw.contains(r'\') || raw.contains(r'{$')) {
      throw _invalidList;
    }
    final target = base.resolve(raw);
    final isList = isQuarkPlaylistUri(target);
    if (!isList && !isQuarkMediaUri(target)) {
      debugPrint(
        'LivingMedia hls invalidTarget https=${target.scheme == 'https'} sameHost=${base.host == target.host}',
      );
      throw _invalidList;
    }
    final resource = (url: target, playlist: playlist || isList);
    if (media && count == 0) first?.call(resource);
    return register(resource);
  }

  final attribute = RegExp(r'([:,]\s*URI\s*=\s*)"([^"]+)"');
  final urlKey = RegExp(r'(?:[:,]|-)\s*URI\s*=', caseSensitive: false);
  final exposed = RegExp(r'https?://', caseSensitive: false);
  var nested = false;
  for (final raw in const LineSplitter().convert(body)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (!line.startsWith('#')) {
      output.writeln(rewrite(line, playlist: nested, media: true));
      count++;
      nested = false;
      continue;
    }
    if (!line.startsWith('#EXT')) continue;
    if (line.startsWith('#EXT-X-STREAM-INF:')) nested = true;
    if (line.startsWith('#EXT-X-DEFINE:') || line.startsWith('#EXT-X-CONTENT-STEERING:')) throw _invalidList;
    // Never pass an unrecognized URL-bearing tag or a signed URL through.
    final rest = line.replaceAll(attribute, '');
    if (urlKey.hasMatch(rest) || exposed.hasMatch(rest)) throw _invalidList;
    final sublist =
        line.startsWith('#EXT-X-MEDIA:') ||
        line.startsWith('#EXT-X-I-FRAME-STREAM-INF:') ||
        line.startsWith('#EXT-X-RENDITION-REPORT:');
    output.writeln(line.replaceAllMapped(attribute, (m) => '${m[1]}"${rewrite(m[2]!, playlist: sublist)}"'));
  }
  if (count == 0 || nested) throw _invalidList;
  debugPrint('LivingMedia hls items=$count');
  return output.toString();
}

Future<void> probeQuarkPlaylist(HttpClient client, Uri uri, Map<String, String> headers) async {
  var current = uri;
  for (var depth = 0; depth < 3; depth++) {
    final body = await _readQuarkPlaylist(client, current, _mediaHeaders(uri, current, headers));
    late _HlsResource first;
    _rewriteQuarkPlaylist(body, (_) => 'local', first: (item) => first = item);
    current = first.url;
    if (first.playlist) continue;
    // Some qualities return a valid manifest but deny the first segment.
    final response = await requestCloudMedia(client, current, _mediaHeaders(uri, current, headers), range: 'bytes=0-0');
    final mime = response.headers.contentType?.mimeType.toLowerCase() ?? '';
    if ((response.statusCode != 200 && response.statusCode != 206) ||
        response.contentLength == 0 ||
        mime.contains('json') ||
        mime.contains('html') ||
        mime.contains('mpegurl')) {
      debugPrint('LivingMedia hls firstSegment http=${response.statusCode}');
      await response.listen(null).cancel();
      throw _invalidList;
    }
    if (await response.where((chunk) => chunk.isNotEmpty).isEmpty) throw _invalidList;
    return;
  }
  throw _invalidList;
}
