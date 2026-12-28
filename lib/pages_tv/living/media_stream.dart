import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;

part 'quark_hls.dart';

bool _quarkRequest(Map<String, String> credentials) =>
    credentials['Origin'] == 'https://pan.quark.cn' && credentials['Referer'] == 'https://pan.quark.cn/';

bool _trustedQuarkUri(Uri uri) {
  if (uri.scheme != 'https' || uri.port != 443 || uri.userInfo.isNotEmpty || uri.hasFragment) return false;
  return const ['.quark.cn', '.uc.cn', '.quarkcdn.com'].any(uri.host.endsWith);
}

/// Manifests require a separate transport. Never hand one out as a file.
bool isQuarkMediaUri(Uri uri) {
  if (!_trustedQuarkUri(uri)) return false;
  try {
    final path = uri.pathSegments.join('/').toLowerCase();
    return !path.endsWith('.m3u8') && !path.endsWith('.mpd');
  } on FormatException {
    return false;
  }
}

bool isBiliCdn(Uri uri) =>
    uri.scheme == 'https' &&
    uri.port == 443 &&
    !uri.hasFragment &&
    uri.userInfo.isEmpty &&
    const ['.bilivideo.com', '.bilivideo.cn', '.bilivideo.net'].any(uri.host.endsWith);

/// Only accept the same signed resource at the edge selected by the first
/// trusted Bilibili origin. These mirrors are never valid entry points.
bool biliMediaRedirect(Uri from, Uri target) {
  if (!isBiliCdn(from)) return false;
  if (isBiliCdn(target)) return true;
  return target.scheme == 'https' &&
      target.port == 443 &&
      target.userInfo.isEmpty &&
      !target.hasFragment &&
      RegExp(r'^zz[0-9]{1,3}\.yirujs\.com$').hasMatch(target.host) &&
      from.path.isNotEmpty &&
      from.hasQuery &&
      from.path == target.path &&
      from.query == target.query;
}

/// 123 Drive and Quark may respond with signed HTTPS CDN URLs.
/// No credential is ever attached to a redirected request.
/// Generic WebDAV providers must serve the file at the original URL.
Future<HttpClientResponse> requestCloudMedia(
  HttpClient client,
  Uri source,
  Map<String, String> credentials, {
  String method = 'GET',
  String? range,
  String? ifRange,
  bool playlist = false,
  void Function(Uri)? onLocation,
}) async {
  if (source.scheme != 'https' ||
      source.host.isEmpty ||
      source.userInfo.isNotEmpty ||
      !const {'GET', 'HEAD'}.contains(method)) {
    throw const FormatException('Invalid media request');
  }
  final bili =
      credentials['Referer'] == 'https://www.bilibili.com/' &&
      credentials.keys.every(const {'Referer', 'User-Agent'}.contains) &&
      isBiliCdn(source);
  final pan = source.origin == 'https://webdav.123pan.cn' && source.path.startsWith('/webdav/');
  final quark = _quarkRequest(credentials);
  bool allowed(Uri url) => isQuarkMediaUri(url) || (playlist && isQuarkPlaylistUri(url));
  if (playlist && !quark) throw const FormatException('Unexpected playlist');
  if (quark &&
      (!allowed(source) ||
          (!source.host.endsWith('.quark.cn') &&
              credentials.keys.any((key) => key.toLowerCase() == HttpHeaders.cookieHeader)))) {
    throw const FormatException('Invalid Quark media request');
  }
  var url = source;
  for (var hop = 0; hop <= 3; hop++) {
    final request = await client.openUrl(method, url);
    request.followRedirects = false;
    if (hop == 0 || bili) credentials.forEach(request.headers.set);
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
    if (ifRange != null) request.headers.set(HttpHeaders.ifRangeHeader, ifRange);
    final response = await request.close().timeout(const Duration(seconds: 18));
    if (!response.isRedirect) {
      onLocation?.call(url);
      return response;
    }
    final location = response.headers.value(HttpHeaders.locationHeader);
    await response.listen(null).cancel();
    if ((!pan && !quark && !bili) || location == null || location.contains(r'\')) break;
    final previous = url;
    url = url.resolve(location);
    if (bili) {
      if (!biliMediaRedirect(previous, url)) break;
      continue;
    }
    if (quark) {
      if (!allowed(url)) break;
      continue;
    }
    if (url.scheme != 'https' ||
        url.port != 443 ||
        url.userInfo.isNotEmpty ||
        url.hasFragment ||
        !(url.host.endsWith('.123pan.cn') || url.host.endsWith('.123pan.com'))) {
      break;
    }
  }
  throw const HttpException('Unsupported media redirect');
}

/// Expose only the selected file on a single, short-lived loopback endpoint.
/// The player plugin has no credential API. Never put WebDAV credentials in a URI.
class MediaStreamLease {
  MediaStreamLease._(this._server, this._remote, this._headers, this._route);
  final HttpServer _server;
  final Uri _remote;
  final Map<String, String> _headers;
  final String _route;
  final _routes = <String, _HlsResource>{};
  final _paths = <_HlsResource, String>{};
  Future<List<int>> _renderPlaylist(Uri url, Map<String, String> headers) async {
    // Stage routes until every tag in this playlist has passed validation.
    final staged = <_HlsResource, String>{};
    String register(_HlsResource resource) {
      return _paths[resource] ??
          staged.putIfAbsent(resource, () {
            if (_routes.length + staged.length >= _maxResources) throw _invalidList;
            final suffix =
                resource.playlist
                    ? '.m3u8'
                    : RegExp(
                          r'\.(?:mp4|m4s|ts|aac|vtt|mp3)$',
                          caseSensitive: false,
                        ).firstMatch(resource.url.path)?.group(0) ??
                        '.bin';
            return Uri.http('127.0.0.1:${_server.port}', '$_route/${_routes.length + staged.length}$suffix').toString();
          });
    }

    // Commit synchronously in the same isolate before another request can register routes.
    final body = await _readQuarkPlaylist(_client, url, headers);
    final result = _rewriteQuarkPlaylist(body, register);
    for (final entry in staged.entries) {
      _paths[entry.key] = entry.value;
      _routes[Uri.parse(entry.value).path] = entry.key;
    }
    return utf8.encode(result);
  }

  final _client =
      HttpClient()
        ..autoUncompress = false
        ..connectionTimeout = const Duration(seconds: 12);
  Uri get local => Uri.http('127.0.0.1:${_server.port}', _route);

  static Future<MediaStreamLease> open(Uri source, Map<String, String> headers) async {
    if (source.scheme != 'https' || source.host.isEmpty || source.userInfo.isNotEmpty) {
      throw const FormatException('Only HTTPS media can receive account headers');
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final random = Random.secure();
    final id = List.generate(24, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    final ext =
        _quarkRequest(headers) && isQuarkPlaylistUri(source)
            ? '.m3u8'
            : RegExp(r'\.[a-zA-Z0-9]{1,4}$').firstMatch(source.path)?.group(0) ?? '.bin';
    // The native bridge otherwise tags PHP paths as HLS even after the
    // authenticated Quark probe has established a progressive video.
    final suffix = _quarkRequest(headers) && ext.toLowerCase() == '.php' ? '.bin' : ext;
    final lease = MediaStreamLease._(server, source, headers, '/$id$suffix');
    server.listen(lease._serve, onError: (Object _) {});
    return lease;
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    try {
      final resource =
          request.uri.path == _route
              ? (url: _remote, playlist: _quarkRequest(_headers) && isQuarkPlaylistUri(_remote))
              : _routes[request.uri.path];
      if (resource == null || request.uri.hasQuery || !const ['GET', 'HEAD'].contains(request.method)) {
        response.statusCode = 404;
        return;
      }
      final url = resource.url;
      final headers = _mediaHeaders(_remote, url, _headers);
      if (resource.playlist) {
        final body = await _renderPlaylist(url, headers);
        response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        response.contentLength = body.length;
        if (request.method == 'GET') response.add(body);
        return;
      }
      final input = await requestCloudMedia(
        _client,
        url,
        headers,
        method: request.method,
        range: request.headers.value(HttpHeaders.rangeHeader),
        ifRange: request.headers.value(HttpHeaders.ifRangeHeader),
      );
      response.statusCode = input.statusCode;
      if (input.statusCode != 200 && input.statusCode != 206) {
        if (_routes.isNotEmpty) debugPrint('LivingMedia segment http=${input.statusCode}');
        await input.listen(null).cancel();
        return;
      }
      for (final k in ['content-type', 'content-range', 'accept-ranges', 'etag', 'last-modified', 'content-length']) {
        final value = input.headers.value(k);
        if (value != null) response.headers.set(k, value);
      }
      await response.addStream(input.timeout(const Duration(seconds: 30)));
    } on Exception {
      try {
        response.statusCode = 502;
      } on Object {
        /* disconnected while seeking */
      }
    } finally {
      try {
        await response.close();
      } on Exception {
        /* player disconnected */
      }
    }
  }

  Future<void> close() async {
    _client.close(force: true);
    await _server.close(force: true);
  }
}

Map<int, String> timedLyrics(String raw) {
  final lyrics = <int, String>{};
  final tag = RegExp(r'\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]');
  for (final line in raw.split('\n')) {
    final text = line.replaceAll(tag, '').trim();
    for (final m in tag.allMatches(line)) {
      lyrics[(int.parse(m[1]!) * 60 + int.parse(m[2]!)) * 1000 + int.parse((m[3] ?? '').padRight(3, '0'))] = text;
    }
  }
  return lyrics;
}
