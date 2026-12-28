import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import 'media_stream.dart';

/// Only these messages may reach the TV. Network errors can contain private URLs.
final class CloudFailure implements Exception {
  const CloudFailure(this.message);
  final String message;
}

const _badDirectory = CloudFailure('目录响应不完整，请检查 WebDAV 地址和目录权限');
const _large = CloudFailure('目录过大，请选择较小的影视目录');
const _authorization = CloudFailure('授权已过期或无权访问，请检查账号、应用密码和目录权限');
const _unavailable = CloudFailure('无法连接网盘，请检查网络和服务器后重试');
final _unsafe = RegExp(r'[/\\\x00-\x1F\x7F]');

bool _safe(String segment) => segment.isNotEmpty && segment != '.' && segment != '..' && !segment.contains(_unsafe);

bool _valid(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host.isNotEmpty &&
    uri.userInfo.isEmpty &&
    uri.port > 0 &&
    uri.port <= 65535 &&
    !uri.hasQuery &&
    !uri.hasFragment;

Iterable<String> _segments(Uri uri) {
  final parts = uri.pathSegments;
  return parts.isNotEmpty && parts.last.isEmpty ? parts.take(parts.length - 1) : parts;
}

final class CloudAccount {
  factory CloudAccount(String address, String user, String password) {
    final url = address.trim();
    final uri = Uri.tryParse(url);
    if (uri == null || !_valid(uri) || url.contains(r'\') || !_segments(uri).every(_safe)) {
      throw const CloudFailure('请填写 HTTPS WebDAV 地址，不带账号、参数或片段');
    }
    if (user.trim().isEmpty || user.contains(':') || password.isEmpty) {
      throw const CloudFailure('请填写账号和应用密码，账号不能包含冒号');
    }
    return CloudAccount._(uri.replace(pathSegments: [..._segments(uri), '']), user.trim(), password);
  }

  CloudAccount._(this.root, this.user, this.password);

  final Uri root;
  final String user;
  final String password;
  Map<String, String> get headers {
    final encoded = base64.encode(utf8.encode('$user:$password'));
    return {HttpHeaders.authorizationHeader: 'Basic $encoded'};
  }

  Uri resolve(String path) {
    if (path.isEmpty) return root;
    final parts = path.split('/');
    if (!parts.take(path.endsWith('/') ? parts.length - 1 : parts.length).every(_safe)) throw _badDirectory;
    return root.replace(pathSegments: [..._segments(root), ...parts]);
  }

  CloudAccount at(String directory) => CloudAccount._(resolve(directory), user, password);
}

/// Paths are decoded once, relative to the selected root. Directories end in "/".
final class CloudEntry {
  const CloudEntry(this.path, {this.etag = ''});

  final String path;
  final String etag;
  bool get folder => path.endsWith('/');
  String get label => (folder ? path.substring(0, path.length - 1) : path).split('/').last;
  String get parent => path.substring(0, path.length - label.length - (folder ? 1 : 0));
  String get _extension => label.split('.').last.toLowerCase();
  bool get audio => const {'mp3', 'm4a', 'aac', 'flac', 'opus', 'ogg', 'wav'}.contains(_extension);
  bool get subtitle => !folder && label.contains('.') && const {'srt', 'vtt'}.contains(_extension);
  bool get sidecar =>
      !folder && label.contains('.') && const {'nfo', 'jpg', 'jpeg', 'webp', 'png'}.contains(_extension);
  bool get media =>
      !folder &&
      label.contains('.') &&
      (audio ||
          const {
            'mp4',
            'm4v',
            'mkv',
            'avi',
            'webm',
            'mov',
            'ts',
            'm2ts',
            'mpg',
            'mpeg',
            'flv',
            '3gp',
          }.contains(_extension));
}

abstract interface class CloudTransport {
  Future<List<CloudEntry>> list(String directory);
  Future<void> check(String path);
  void close();
}

/// A Depth: 1 PROPFIND per directory keeps each response bounded. Only commit
/// the result when all subdirectories have been read successfully.
Future<List<CloudEntry>> scanCloud(CloudTransport transport) async {
  final pending = [''];
  final entries = <CloudEntry>[];
  for (var i = 0; i < pending.length; i++) {
    for (final entry in await transport.list(pending[i])) {
      if (entry.folder) pending.add(entry.path);
      entries.add(entry);
      if (entries.length > 6000 || pending.length > 300 || entry.path.length > 2048) throw _large;
    }
  }
  return entries;
}

final class WebDav implements CloudTransport {
  WebDav(this.account);
  final CloudAccount account;
  final _client = HttpClient()..connectionTimeout = const Duration(seconds: 8);

  static const _properties =
      '<?xml version="1.0" encoding="utf-8"?> '
      '<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getetag/></d:prop></d:propfind>';

  @override
  void close() => _client.close(force: true);

  static void _checkStatus(int code) {
    if (code == 401 || code == 403) throw _authorization;
    if (code == 429) throw const CloudFailure('网盘请求过于频繁，请稍后重试');
    if (code == 404) throw const CloudFailure('文件或目录不存在，请刷新网盘或检查地址');
    if (code >= 300 && code < 400) throw const CloudFailure('网盘要求跳转，请使用直接访问的 HTTPS WebDAV 地址');
    if (code == 507) throw _large;
    if (code < 200 || code >= 300) throw const CloudFailure('网盘请求失败，请检查 WebDAV 设置或稍后重试');
  }

  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action().timeout(const Duration(seconds: 18));
    } on CloudFailure {
      rethrow;
    } on HandshakeException {
      throw const CloudFailure('无法验证网盘的 HTTPS 证书，请检查地址和电视时间');
    } on Exception {
      throw _unavailable;
    }
  }

  Future<HttpClientResponse> _request(String path, {required bool directory}) async {
    final req = await _client.openUrl(directory ? 'PROPFIND' : 'GET', account.resolve(path));
    req.followRedirects = false;
    account.headers.forEach(req.headers.set);
    if (directory) {
      req.headers.set('Depth', '1');
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/xml; charset=utf-8');
      final body = utf8.encode(_properties);
      req.contentLength = body.length;
      req.add(body);
    } else {
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    }
    final response = await req.close();
    if (response.statusCode < 200 || response.statusCode >= 300) await response.listen(null).cancel();
    _checkStatus(response.statusCode);
    return response;
  }

  @override
  Future<void> check(String path) => _guard(() async {
    final response = await requestCloudMedia(_client, account.resolve(path), account.headers, range: 'bytes=0-0');
    final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
    if (response.statusCode != 206 || !RegExp(r'^bytes 0-0/[1-9][0-9]*$', caseSensitive: false).hasMatch(range)) {
      await response.listen(null).cancel();
      _checkStatus(response.statusCode);
      throw const CloudFailure('服务器不支持分段读取，无法快进或续播');
    }
    final bytes = await response.first;
    if (bytes.length != 1) throw _unavailable;
  });

  /// Sidecar paths come from the same DAV collection as the movie. Do not
  /// follow redirects or fetch a remote URL embedded inside an NFO.
  Future<Uint8List> sidecar(String path, int maxBytes) => _guard(() async {
    if (!CloudEntry(path).sidecar || maxBytes <= 0) throw _badDirectory;
    final limit = maxBytes.clamp(1, 4 * 1024 * 1024);
    final response = await _request(path, directory: false);
    if (response.statusCode != 200 || response.contentLength > limit) {
      await response.listen(null).cancel();
      throw const CloudFailure('封面或媒体信息读取失败');
    }
    final data = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (data.length + chunk.length > limit) throw const CloudFailure('封面或媒体信息过大');
      data.add(chunk);
    }
    return data.takeBytes();
  });

  @override
  Future<List<CloudEntry>> list(String directory) => _guard(() async {
    final response = await _request(directory, directory: true);
    if (response.statusCode != 207) {
      await response.listen(null).cancel();
      throw _badDirectory;
    }
    final data = BytesBuilder(copy: false);
    await for (final chunk in response) {
      data.add(chunk);
      if (data.length > 6 * 1024 * 1024) throw _large;
    }
    return _parseResponse(account.resolve(directory), directory, data.takeBytes());
  });

  // Keep large XML trees off the UI isolate. Capture only these values, never
  // the authenticated client or the connection currently scanning the library.
  static Future<List<CloudEntry>> _parseResponse(Uri parent, String directory, Uint8List bytes) async {
    List<CloudEntry> parse() => parseDirectory(parent, directory, utf8.decode(bytes));
    if (bytes.length > 48 * 1024) return Isolate.run(parse);
    return parse();
  }

  /// Only use the last component of href after matching the origin and parent.
  static List<CloudEntry> parseDirectory(Uri parent, String directory, String xml) {
    try {
      if (xml.contains('<!DOCTYPE')) throw _badDirectory;
      final root = XmlDocument.parse(xml).rootElement;
      if (root.name.local != 'multistatus' || root.name.namespaceUri != 'DAV:') throw _badDirectory;
      final base = _segments(parent).toList();
      final entries = <String, CloudEntry>{};
      var foundSelf = false;
      var children = 0;
      for (final item in root.findElements('response', namespace: 'DAV:')) {
        final href = item.getElement('href', namespace: 'DAV:')?.innerText.trim();
        if (href == null || href.isEmpty || href.contains(r'\')) throw _badDirectory;
        final uri = parent.resolve(href);
        if (!_valid(uri) || uri.origin != parent.origin) throw _badDirectory;
        final full = _segments(uri).toList();
        if (full.length < base.length || full.length > base.length + 1) throw _badDirectory;
        for (var i = 0; i < base.length; i++) {
          if (base[i] != full[i]) throw _badDirectory;
        }
        final failure = item.getElement('status', namespace: 'DAV:');
        if (failure != null) _checkStatus(_status(failure));
        XmlElement? type;
        String etag = '';
        for (final part in item.findElements('propstat', namespace: 'DAV:')) {
          final code = _status(part.getElement('status', namespace: 'DAV:'));
          final properties = part.getElement('prop', namespace: 'DAV:');
          final resource = properties?.getElement('resourcetype', namespace: 'DAV:');
          if (resource != null) {
            _checkStatus(code);
            type = resource;
          }
          if (code == 200) etag = properties?.getElement('getetag', namespace: 'DAV:')?.innerText ?? etag;
        }
        if (type == null) throw _badDirectory;
        final folder = type.getElement('collection', namespace: 'DAV:') != null;
        if (full.length == base.length) {
          if (!folder) throw _badDirectory;
          foundSelf = true;
          continue;
        }
        final name = full.last;
        if (!_safe(name)) throw _badDirectory;
        // Nutstore caps a single DAV page at 750 items. Fail closed rather
        // than replace a complete snapshot with a possibly truncated listing.
        if (++children >= 750 && parent.host == 'dav.jianguoyun.com') {
          throw const CloudFailure('坚果云单目录已达分页上限，请整理为每层少于 750 项的目录后再连接');
        }
        final path = folder ? '$directory$name/' : '$directory$name';
        final entry = CloudEntry(path, etag: folder ? '' : etag);
        if (folder || entry.media || entry.subtitle || entry.sidecar) entries[entry.path] = entry;
      }
      if (!foundSelf) throw _badDirectory;
      return entries.values.toList()..sort(
        (a, b) => a.folder == b.folder ? a.label.toLowerCase().compareTo(b.label.toLowerCase()) : (a.folder ? -1 : 1),
      );
    } on CloudFailure {
      rethrow;
    } on Exception {
      throw _badDirectory;
    }
  }

  static int _status(XmlElement? node) {
    final parts = node?.innerText.trim().split(RegExp(r'\s+'));
    if (parts == null || parts.length < 2) throw _badDirectory;
    return int.parse(parts[1]);
  }
}
