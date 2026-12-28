import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;

import 'media_stream.dart';
import 'media_text.dart';
import 'trial.dart';

part 'quark_transfer.dart';
part 'quark_follow.dart';

final class QuarkFailure implements Exception {
  const QuarkFailure(
    this.message, {
    this.expired = false,
    this.noSpace = false,
    this.unavailable = false,
    this.followIssue,
  });
  final String? followIssue;
  final bool noSpace, unavailable;
  final String message;
  final bool expired;
}

final class QuarkUser {
  const QuarkUser(this.id, this.name);
  final String id;
  final String name;
}

final class QuarkPage {
  const QuarkPage(this.items, this.more, {this.verifiedEmpty = false, this.total, this.page, this.parentId});
  final bool verifiedEmpty;
  final int? total, page;
  final String? parentId;
  static const int pageSize = _pageSize;
  final List<QuarkItem> items;
  final bool more;
}

final class QuarkItem {
  const QuarkItem(this.id, this.name, {required this.folder, this.size = 0});
  final String id;
  final String name;
  final bool folder;
  final int size;

  static final _video = RegExp(r'\.(mp4|m4v|mkv|avi|webm|mov|ts|m2ts|mpg|mpeg|flv|3gp)$', caseSensitive: false);
  bool get video => !folder && _video.hasMatch(name);
}

bool cacheableQuarkUri(Uri uri) {
  if (!isQuarkMediaUri(uri) ||
      uri.query.isEmpty ||
      uri.toString().length > 4096 ||
      uri.path.isEmpty ||
      uri.path.startsWith('/1/clouddrive/')) {
    return false;
  }
  try {
    return !RegExp(
      r'cookie|__puus|__pus|authorization|bearer|access_token|refresh_token|[\x00-\x1f\\]',
      caseSensitive: false,
    ).hasMatch(Uri.decodeComponent(uri.toString()));
  } on FormatException {
    return false;
  }
}

/// Per-attempt only. No account or route identifier, never stored on disk.
final class QuarkPlayback {
  const QuarkPlayback({this.seek = false, this.exclude = const {}, this.trace, this.cacheOnly = false});
  // Only a download entitlement can issue a signed, standalone original.
  // Never substitute an authenticated player or a transcoded stream.
  final bool cacheOnly;
  final String? trace;
  final bool seek;
  final Set<String> exclude;
}

/// Short-lived. Never persist a URL or its headers. Playback leases stay local.
/// Only a separately probed headerless cache lease can reach the pinned NAS.
final class QuarkStream {
  const QuarkStream(this.url, this.headers, {this.rendition});
  // Only Quark's resolver supplies a fixed rendition. Other transports and
  // test doubles keep their existing renewal and failover behavior.
  final String? rendition;
  final String url;
  final Map<String, String> headers;
}

const _expired = QuarkFailure('夸克登录已过期，请重新登录', expired: true);
const _unavailable = QuarkFailure('暂时无法连接夸克，请稍后再试', followIssue: 'network_error');
const _invalid = QuarkFailure('夸克返回的数据不完整，请稍后再试', followIssue: 'invalid_data');
const _noMedia = QuarkFailure('该视频暂时无法在线播放');
const _pageSize = 100;
const _maxResponse = 2 * 1024 * 1024;
const _maxErrorResponse = 64 * 1024;
const _web = 'https://pan.quark.cn';

/// Keep the same desktop web session from sign-in through playback.
const quarkUserAgent =
    'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/119.0.0.0 Safari/537.36';
const _headers = {'User-Agent': quarkUserAgent, 'Referer': '$_web/', 'Origin': _web};
final _invalidText = RegExp(r'[\x00-\x1f\x7f]');
final _fileId = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');

typedef _Object = Map<String, Object?>;

String _text(Object? value) {
  if (value is int) return value.toString();
  return value is String && !_invalidText.hasMatch(value) ? value.trim() : '';
}

int? _number(Object? value) => value is int ? value : int.tryParse(_text(value));

_Object _decode(Uint8List bytes) {
  final Object? value = jsonDecode(utf8.decode(bytes));
  if (value is! _Object) throw _invalid;
  return value;
}

// Keep the socket, its session and the request timeout callback out of the
// closure sent to the worker isolate.
Future<_Object> _decodePage(Uint8List bytes) => Isolate.run(() => _decode(bytes));

Future<_Object> _readJson(HttpClientResponse response, {bool error = false}) async {
  final limit = error ? _maxErrorResponse : _maxResponse;
  final timeout = Duration(seconds: error ? 2 : 6);
  final deadline = Duration(seconds: error ? 2 : 10);
  final bytes = BytesBuilder(copy: false);
  final transfer = Stopwatch()..start();
  await for (final chunk in response.timeout(timeout)) {
    if (transfer.elapsed > deadline) throw _unavailable;
    if (bytes.length + chunk.length > limit) throw _invalid;
    bytes.add(chunk);
  }
  final raw = bytes.takeBytes();
  return raw.length > 65536 ? await _decodePage(raw) : _decode(raw);
}

Future<Never> _httpFailure(HttpClientResponse response) async {
  final status = response.statusCode;
  // Look for a structured quota error before treating a 403 as an unavailable
  // share. Never follow redirects, adopt error cookies, or treat a body as success.
  if (status >= 400 &&
      status < 600 &&
      status != 401 &&
      status != 429 &&
      status != 507 &&
      response.contentLength <= _maxErrorResponse) {
    _Object? detail;
    try {
      detail = await _readJson(response, error: true);
    } on Object {
      // HTML, partial JSON and slow or malformed replies retain HTTP semantics.
    }
    if (detail != null) _checkSpace(detail);
  } else {
    await response.listen(null).cancel();
  }
  if (status == 401) throw _expired;
  if (status == 507) throw _noSpace;
  if (status == 403 || status == 404 || status == 410) {
    throw QuarkFailure(
      '当前账号无权访问或内容已失效',
      unavailable: true,
      followIssue: status == 410 ? 'share_expired' : 'share_denied',
    );
  }
  if (status == 429) throw const QuarkFailure('访问频繁，请稍后再试');
  throw _unavailable;
}

Uri _drive(String action, [Map<String, String>? query]) =>
    Uri.https('drive-pc.quark.cn', '/1/clouddrive/$action', {'pr': 'ucpro', 'fr': 'pc', 'uc_param_str': '', ...?query});

Map<String, String> _parseSession(String session) {
  if (session.length > 32768 || _invalidText.hasMatch(session)) throw _expired;
  final result = <String, String>{};
  try {
    for (final raw in session.split(';')) {
      if (raw.trim().isEmpty) continue;
      final sep = raw.indexOf('=');
      if (sep < 1) throw _expired;
      final cookie = Cookie(raw.substring(0, sep).trim(), raw.substring(sep + 1).trim());
      if (cookie.value.isNotEmpty) result[cookie.name] = cookie.value;
    }
  } on ArgumentError {
    throw _expired;
  } on FormatException {
    throw _expired;
  }
  if (result.isEmpty) throw _expired;
  return result;
}

String _encodeSession(Map<String, String> cookies) => cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');

/// Per-account client. Cloud writes are confined to the share importer. The initial session comes from an explicit
/// sign-in in this app. No redirect is allowed on an authenticated API call.
interface class QuarkApi {
  QuarkApi(String session, {void Function(String updated)? onSession, QuarkPlayback? playback})
    : _playback = playback ?? const QuarkPlayback(),
      _session = _parseSession(session),
      _onSession = onSession;

  final QuarkPlayback _playback;
  final Map<String, String> _session;
  final void Function(String updated)? _onSession;
  final _client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
  bool _closed = false;
  final _probes = <HttpClient>{};

  void close() {
    _closed = true;
    _client.close(force: true);
    for (final client in _probes) {
      client.close(force: true);
    }
    _session.clear();
  }

  void _merge(List<Cookie> updates, Map<String, String> sent) {
    if (_closed || updates.isEmpty) return;
    final merged = {..._session};
    for (final cookie in updates) {
      // Never broaden a host-only or path-restricted cookie to all Quark hosts.
      final domain = cookie.domain?.toLowerCase();
      if ((domain != '.quark.cn' && domain != 'quark.cn') || cookie.path != '/') continue;
      // A reply from an older request must not overwrite a newly rotated token.
      if (_session[cookie.name] != sent[cookie.name]) continue;
      final age = cookie.maxAge;
      final expired = age != null ? age <= 0 : cookie.expires?.isBefore(DateTime.now()) ?? false;
      if (expired || cookie.value.isEmpty) {
        merged.remove(cookie.name);
      } else {
        merged[cookie.name] = cookie.value;
      }
    }
    final next = _encodeSession(merged);
    if (next == _encodeSession(_session)) return;
    if (next.isEmpty || next.length > 32768) throw _expired;
    _session
      ..clear()
      ..addAll(merged);
    _onSession?.call(next);
  }

  Future<_Object> _request(Uri uri, [_Object? body]) async {
    if (_closed) throw _unavailable;
    try {
      final request = await _client.openUrl(body == null ? 'GET' : 'POST', uri);
      request.followRedirects = false;
      final sent = {..._session};
      _headers.forEach(request.headers.set);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.headers.set(HttpHeaders.cookieHeader, _encodeSession(sent));
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.add(utf8.encode(jsonEncode(body)));
      }
      final response = await request.close().timeout(
        const Duration(seconds: 8),
        onTimeout: () {
          request.abort();
          throw _unavailable;
        },
      );
      final playback = uri.path.endsWith('/file/download') || uri.path.endsWith('/file/v2/play');
      if (playback && response.statusCode != 200) {
        debugPrint('LivingMedia request http=${response.statusCode}');
      }
      if (response.statusCode != 200) await _httpFailure(response);
      if (response.contentLength > _maxResponse) {
        await response.listen(null).cancel();
        throw _unavailable;
      }
      final json = await _readJson(response);
      if (_closed) throw _unavailable;
      final code = _text(json['code']);
      final result = _number(json['status']);
      // Only numeric protocol status, never server text or identifiers.
      if (playback && code != '0') {
        final number = RegExp(r'^-?[0-9]{1,6}$').hasMatch(code) ? code : 'other';
        debugPrint('LivingMedia request code=$number');
      }
      if (code == '31001' || code == '401' || result == 401) throw _expired;
      _checkSpace(json);
      if (const {'41007', '41008', '41009', '41010', '41012', '24000', '24001'}.contains(code) ||
          const {403, 404, 410}.contains(result) ||
          RegExp(
            r'取消分享|分享.*(?:已取消|已失效|被取消|不存在|过期)|链接.*(?:失效|过期)|提取码.*(?:不正确|错误)|share (?:expired|cancelled|canceled|invalid)|permission denied',
            caseSensitive: false,
          ).hasMatch(_text(json['message'] ?? json['msg']))) {
        final gone = RegExp(
          r'取消分享|分享.*(?:已取消|已失效|被取消|不存在|过期)|链接.*(?:失效|过期)|share (?:expired|cancelled|canceled)',
          caseSensitive: false,
        ).hasMatch(_text(json['message'] ?? json['msg']));
        throw QuarkFailure('分享已取消、不可访问或提取码有误', unavailable: true, followIssue: gone ? 'share_expired' : 'share_denied');
      }
      if (json['success'] == false ||
          (result != null && result != 200) ||
          (code.isNotEmpty && code != '0' && code != 'OK' && code != '200')) {
        throw const QuarkFailure('夸克暂时无法提供该内容');
      }
      _merge(response.cookies, sent);
      return json;
    } on QuarkFailure {
      rethrow;
    } on FormatException {
      throw _invalid;
    } on Object {
      // Socket, JSON and header errors can all contain private values.
      throw _unavailable;
    }
  }

  Future<QuarkUser> account() async {
    final json = await _request(Uri.https('pan.quark.cn', '/account/info', {'fr': 'pc', 'platform': 'pc'}));
    final data = json['data'];
    if (data == null || data is _Object && data.isEmpty) throw _expired;
    if (data is! _Object) throw _invalid;
    final name = _text(data['nickname'] ?? data['nick_name'] ?? data['name']);
    // Never identify an account by its display name or rotating session token.
    final ids = [data['uid'], data['user_id'], data['id'], data['account_id'], if (name.isNotEmpty) _session['__uid']];
    for (final value in ids) {
      final id = _text(value);
      if (id.isNotEmpty && id != '0' && id.length <= 256) {
        return QuarkUser(id, name.isEmpty ? '夸克账号' : name);
      }
    }
    throw const QuarkFailure('无法确认夸克账号，请重新登录', expired: true);
  }

  Future<QuarkPage> list(String folderId, {int page = 1}) async {
    if (!_fileId.hasMatch(folderId) || page < 1) throw _invalid;
    final json = await _request(
      _drive('file/sort', {
        'pdir_fid': folderId,
        '_page': '$page',
        '_size': '$_pageSize',
        '_fetch_total': '1',
        '_sort': 'file_type:asc,file_name:asc',
      }),
    );
    final data = json['data'];
    final rows = data is _Object ? data['list'] : null;
    if (rows is! List<Object?>) throw _invalid;
    final items = <QuarkItem>[];
    for (final row in rows) {
      if (row is! _Object) throw _invalid;
      final id = _text(row['fid']);
      // Keep the raw name, including whitespace. 入口名称必须精确匹配全角冒号。
      final name = row['file_name'];
      final parent = row['pdir_fid'];
      if (!_fileId.hasMatch(id) ||
          id == '0' ||
          id == folderId ||
          name is! String ||
          name.trim().isEmpty ||
          _invalidText.hasMatch(name) ||
          (parent != null && _text(parent) != folderId)) {
        throw _invalid;
      }
      final type = _number(row['file_type']);
      if (row['dir'] is! bool && type == null) throw _invalid;
      final folder = row['dir'] == true || type == 0;
      items.add(QuarkItem(id, name, folder: folder, size: _number(row['size']) ?? 0));
    }
    final metadata = json['metadata'];
    final total = metadata is _Object ? _number(metadata['_total']) : null;
    final more =
        rows.isNotEmpty && (total == null ? rows.length >= _pageSize : (page - 1) * _pageSize + rows.length < total);
    final reported = metadata is _Object ? metadata['_page'] : null;
    if (reported != null && _number(reported) != page) throw _invalid;
    return QuarkPage(
      items,
      more,
      total: total,
      page: page,
      parentId: folderId,
      verifiedEmpty: page == 1 && total == 0 && items.isEmpty,
    );
  }

  /// Confirm that the player can read the file with exactly the same URL,
  /// credentials, redirect policy and byte range as the media lease.
  Future<QuarkStream?> _probe(Object? value, String rendition, {bool playlist = false}) async {
    final url = _text(value);
    if (_closed || url.isEmpty || url.length > 16384 || url.contains(r'\')) return null;
    final uri = Uri.tryParse(url);
    if (uri == null || !(playlist ? isQuarkPlaylistUri(uri) : isQuarkMediaUri(uri))) {
      final category =
          uri?.scheme != 'https'
              ? 'scheme'
              : (uri!.path.endsWith('.m3u8') || uri.path.endsWith('.mpd'))
              ? 'manifest'
              : 'origin';
      debugPrint('LivingMedia probe blocked=$category');
      return null;
    }
    if (_playback.cacheOnly && (rendition != 'original' || !cacheableQuarkUri(uri))) return null;
    final headers =
        _playback.cacheOnly
            ? const <String, String>{}
            : {..._headers, if (uri.host.endsWith('.quark.cn')) 'Cookie': _encodeSession(_session)};
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    _probes.add(client);
    TrialSpan? seekCheck;
    int? seekStatus;
    String outcome = 'warn';
    try {
      if (playlist) {
        await probeQuarkPlaylist(client, uri, headers).timeout(const Duration(seconds: 4));
        return _closed ? null : QuarkStream(url, headers, rendition: rendition);
      }
      final response = await requestCloudMedia(
        client,
        uri,
        headers,
        range: 'bytes=0-0',
      ).timeout(const Duration(seconds: 4));
      final status = response.statusCode;
      final mime = response.headers.contentType?.mimeType.toLowerCase() ?? '';
      if (_closed ||
          response.contentLength == 0 ||
          (status != 200 && status != 206) ||
          mime.startsWith('text/') ||
          mime.contains('mpegurl') ||
          mime.contains('dash+xml') ||
          mime.contains('json')) {
        debugPrint(
          'LivingMedia probe http=$status empty=${response.contentLength == 0} invalidType=${mime.isNotEmpty}',
        );
        await response.listen(null).cancel();
        return null;
      }
      // Consume at most one nonempty chunk. A 200 response with no body or a
      // stalled first byte is not enough to send the user into the player.
      if (await response.where((part) => part.isNotEmpty).isEmpty.timeout(const Duration(seconds: 2)) || _closed) {
        return null;
      }
      if (_playback.cacheOnly &&
          (status != 206 ||
              !RegExp(
                r'^bytes 0-0/[1-9]\d*$',
              ).hasMatch(response.headers.value(HttpHeaders.contentRangeHeader) ?? ''))) {
        return null;
      }
      if (_playback.seek || _playback.cacheOnly) {
        // A successful first byte alone does not make this a seekable file.
        // Verify a non-zero byte of the same object. No playback position
        // is sent and no Range is forwarded to an untrusted redirect.
        final range = response.headers.value(HttpHeaders.contentRangeHeader);
        final size = int.tryParse(range?.split('/').last ?? '') ?? (status == 200 ? response.contentLength : -1);
        final offset = size > 1 ? size ~/ 2 : 1;
        seekCheck = Trial.start('quark', 'seek_probe', trace: _playback.trace);
        final middle = await requestCloudMedia(
          client,
          uri,
          headers,
          range: 'bytes=$offset-$offset',
        ).timeout(const Duration(seconds: 3));
        seekStatus = middle.statusCode;
        final match = RegExp(
          r'^bytes (\d+)-(\d+)/(\d+|\*)$',
          caseSensitive: false,
        ).firstMatch(middle.headers.value(HttpHeaders.contentRangeHeader)?.trim() ?? '');
        final total = int.tryParse(match?.group(3) ?? '');
        final type = middle.headers.contentType?.mimeType.toLowerCase() ?? '';
        if (middle.statusCode != 206 ||
            match == null ||
            int.tryParse(match.group(1)!) != offset ||
            int.tryParse(match.group(2)!) != offset ||
            (_playback.cacheOnly && total == null) ||
            (total != null && (total <= offset || size > 0 && total != size)) ||
            (middle.contentLength >= 0 && middle.contentLength != 1) ||
            type.startsWith('text/') ||
            type.contains('json') ||
            _closed) {
          await middle.listen(null).cancel();
          return null;
        }
        if (await middle.where((part) => part.isNotEmpty).isEmpty.timeout(const Duration(seconds: 2)) || _closed) {
          return null;
        }
      }
      outcome = 'ok';
      return QuarkStream(url, headers, rendition: rendition);
    } on Exception catch (error) {
      outcome = Trial.failure(error);
      final kind =
          error is TimeoutException
              ? 'timeout'
              : error is SocketException
              ? 'socket'
              : error is HandshakeException
              ? 'tls'
              : error is HttpException
              ? 'http'
              : 'other';
      debugPrint('LivingMedia probe error=$kind');
      return null;
    } finally {
      seekCheck?.end(
        status: _closed ? 'cancel' : outcome,
        metrics: {if (seekStatus != null) 'http': seekStatus, 'code': rendition == 'original' ? 1 : 2},
      );
      _probes.remove(client);
      client.close(force: true);
    }
  }

  Future<QuarkStream> open(String fileId) async {
    if (!_fileId.hasMatch(fileId)) throw _invalid;
    if (!_playback.exclude.contains('original')) {
      try {
        final json = await _request(_drive('file/download'), {
          'fids': [fileId],
        });
        final data = json['data'];
        if (data is List<Object?> && data.isNotEmpty && data.first is _Object) {
          final entry = data.first! as _Object;
          final original = await _probe(entry['download_url'], 'original');
          if (original != null) return original;
        }
      } on QuarkFailure catch (error) {
        // A file may be streamable but not downloadable under the account plan.
        if (error.expired || _closed) rethrow;
      }
    }
    if (_closed || _playback.cacheOnly) throw _noMedia;
    debugPrint('LivingMedia fallback=variants');
    final json = await _request(_drive('file/v2/play'), {
      'fid': fileId,
      'resolutions': 'normal,low,high,super,2k,4k',
      'supports': 'fmp4',
    });
    final data = json['data'];
    final videos = data is _Object ? data['video_list'] : null;
    if (videos is! List<Object?>) throw _noMedia;
    final urls = <String, String>{};
    final qualities =
        _playback.exclude.isNotEmpty || _playback.seek
            ? const ['super', 'high', 'normal', 'low', '2k', '4k']
            : const ['4k', '2k', 'super', 'high', 'normal', 'low'];
    for (final quality in qualities) {
      if (_playback.exclude.contains(quality)) continue;
      for (final entry in videos.whereType<_Object>()) {
        if (_text(entry['resolution']).toLowerCase() != quality) continue;
        final video = entry['video_info'];
        if (video is _Object) {
          final url = _text(video['url']);
          if (url.isNotEmpty) urls.putIfAbsent(url, () => quality);
        }
      }
    }
    debugPrint('LivingMedia variants count=${urls.length}');
    final timer = Stopwatch()..start();
    final playlists = <String>[];
    for (final url in urls.keys) {
      final uri = Uri.tryParse(url);
      if (uri != null && isQuarkPlaylistUri(uri)) {
        playlists.add(url);
        continue;
      }
      if (timer.elapsed > const Duration(seconds: 5) || _closed) break;
      final stream = await _probe(url, urls[url]!);
      if (stream != null) return stream;
    }
    for (final url in playlists) {
      if (timer.elapsed > const Duration(seconds: 8) || _closed) break;
      final stream = await _probe(url, urls[url]!, playlist: true);
      if (stream != null) return stream;
    }
    throw _noMedia;
  }
}
