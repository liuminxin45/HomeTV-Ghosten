import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'cloud_dav.dart';

const _invalid = CloudFailure('请确认这是 Nextcloud 的 HTTPS 站点地址，服务器需支持扫码授权');
const _unavailable = CloudFailure('无法连接 Nextcloud，请检查服务器和网络后重新扫码');

/// Nextcloud Login Flow v2. The TV never receives the user's account password.
/// The authorization URL is for the phone, the poll token stays on the TV.
final class NextcloudLogin {
  NextcloudLogin(String address) : _base = _checkedBase(address);

  final Uri _base;
  final _client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  String? _token;
  Uri? _endpoint;
  bool _closed = false;

  String get authority => _base.authority;

  static Uri _checkedBase(String address) {
    final value = address.trim();
    final base = Uri.tryParse(value);
    if (base == null ||
        base.scheme != 'https' ||
        base.host.isEmpty ||
        base.userInfo.isNotEmpty ||
        base.port <= 0 ||
        base.port > 65535 ||
        base.hasQuery ||
        base.hasFragment ||
        value.length > 256 ||
        value.contains(r'\') ||
        base.pathSegments.any((s) => s.contains(RegExp(r'[/\\\x00-\x1F\x7F]')))) {
      throw _invalid;
    }
    return base.path.endsWith('/') ? base : base.replace(path: '${base.path}/');
  }

  // Nextcloud may omit index.php when URL rewriting is enabled.
  Uri _loginUrl(String raw, {required bool poll}) {
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        raw.length > 550 ||
        raw.contains(r'\') ||
        uri.scheme != 'https' ||
        uri.origin != _base.origin ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        !uri.path.startsWith(_base.path)) {
      throw _invalid;
    }
    final suffix = uri.path.substring(_base.path.length);
    final expected =
        poll ? RegExp(r'^(?:index\.php/)?login/v2/poll$') : RegExp(r'^(?:index\.php/)?login/v2/flow/[a-zA-Z0-9_-]+$');
    if (!expected.hasMatch(suffix)) throw _invalid;
    return uri;
  }

  Future<Uri> start() => _guard(() async {
    if (_token != null) throw _invalid;
    final data = await _json(_base.resolve('index.php/login/v2'));
    final poll = data?['poll'] as Map<String, dynamic>;
    final token = poll['token'] as String;
    final endpoint = _loginUrl(poll['endpoint'] as String, poll: true);
    final login = _loginUrl(data!['login'] as String, poll: false);
    if (token.isEmpty || token.length > 1024 || login.pathSegments.last == token) throw _invalid;
    _endpoint = endpoint;
    _token = token;
    return login;
  });

  /// A 404 means the user has not approved the app yet.
  Future<CloudAccount?> poll() => _guard(() async {
    final endpoint = _endpoint;
    if (endpoint == null || _token == null) throw _invalid;
    final response = await _json(endpoint, pollToken: _token);
    if (response == null) return null;
    _token = null;
    if (_checkedBase(response['server'] as String) != _base) throw _invalid;
    final login = response['loginName'] as String;
    final password = response['appPassword'] as String;
    final identity = CloudAccount(_base.toString(), login, password);
    // The login can be an email address whereas DAV uses the canonical user ID.
    final profile = await _json(_base.resolve('ocs/v1.php/cloud/user?format=json'), account: identity);
    final envelope = profile?['ocs'] as Map<String, dynamic>;
    final details = envelope['data'] as Map<String, dynamic>;
    final uid = details['id'] as String;
    if (uid.isEmpty || uid.contains('/')) throw _invalid;
    return identity.at('remote.php/dav/files/$uid/');
  });

  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      if (_closed) throw _invalid;
      final result = await action().timeout(const Duration(seconds: 15));
      if (_closed) throw _invalid;
      return result;
    } on CloudFailure {
      rethrow;
    } on TypeError {
      throw _invalid;
    } on FormatException {
      throw _invalid;
    } on HandshakeException {
      throw const CloudFailure('无法验证 Nextcloud 的 HTTPS 证书，请检查服务器和电视时间');
    } on Exception {
      throw _unavailable;
    }
  }

  Future<Map<String, dynamic>?> _json(Uri url, {String? pollToken, CloudAccount? account}) async {
    if (_closed || url.origin != _base.origin) throw _invalid;
    final request = await _client.openUrl(account == null ? 'POST' : 'GET', url);
    request.followRedirects = false;
    request.headers
      ..set(HttpHeaders.userAgentHeader, 'Ghosten Living TV')
      ..set(HttpHeaders.acceptHeader, 'application/json')
      ..set(HttpHeaders.acceptLanguageHeader, 'zh-CN');
    if (account != null) {
      request.headers.set('OCS-APIRequest', 'true');
      account.headers.forEach(request.headers.set);
    } else if (pollToken != null) {
      final bytes = utf8.encode('token=${Uri.encodeQueryComponent(pollToken)}');
      request.headers.contentType = ContentType('application', 'x-www-form-urlencoded');
      request.contentLength = bytes.length;
      request.add(bytes);
    } else {
      request.contentLength = 0;
    }
    final response = await request.close();
    if (response.statusCode != 200) {
      await response.listen(null).cancel();
      if (pollToken != null && response.statusCode == 404) return null;
      if (response.statusCode == 429) throw const CloudFailure('请求过于频繁，请稍后重试');
      throw _invalid;
    }
    final data = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (data.length + chunk.length > 65536) throw _invalid;
      data.add(chunk);
    }
    return jsonDecode(utf8.decode(data.takeBytes())) as Map<String, dynamic>;
  }

  void close() {
    _closed = true;
    _token = null;
    _endpoint = null;
    _client.close(force: true);
  }
}
