import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'naming_index.dart' show Data;
import 'quark_api.dart';
import 'trial.dart';

class CacheRejected implements Exception {
  const CacheRejected(this.status);
  final int status;
}

/// An authenticated private media endpoint. Media3 receives only an opaque
/// loopback URL. Neither NAS credentials nor remote origin URLs enter it.
class LanCache {
  LanCache(Data config)
    : host = config['host'] as String,
      port = config['port'] as int,
      _token = config['token'] as String {
    if (port == 18766 && config['catalogueKey'] is String && validId(config['catalogueKey'] as String)) {
      _catalogueKey = config['catalogueKey'] as String;
    }
    final address = InternetAddress(host);
    final b = address.rawAddress;
    if (b.length != 4 ||
        !(b[0] == 10 || b[0] == 192 && b[1] == 168 || b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        port < 1024 ||
        port > 65535 ||
        !validId(_token)) {
      throw const FormatException();
    }
    final context = SecurityContext()..setTrustedCertificatesBytes(utf8.encode(config['pem'] as String));
    _client =
        HttpClient(context: context)
          ..findProxy = ((_) => 'DIRECT')
          ..connectionTimeout = const Duration(seconds: 3)
          ..idleTimeout = const Duration(seconds: 8);
  }
  // Mutual TLS to the paired media agent. Its endpoint serves one approved,
  // content-verified public file and cannot be used as a network proxy.
  LanCache.openEdition(this.host, this.port, this._token, HttpClient client) {
    _edition = true;
    _client = client;
  }
  static const publicId = 'fd508a5a099b42a4d08ae2be039a206ee89713a14575d274d00c6ea85b6db01b';
  static const editionSize = 1084977963;
  bool _edition = false;

  Future<bool> verifyEdition() async {
    if (!_edition) return false;
    for (final start in [0, editionSize - 65536]) {
      final end = start == 0 ? 524287 : editionSize - 1;
      final req = await _open('GET', 'media/$publicId');
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
      final res = await req.close().timeout(const Duration(seconds: 5));
      if (res.statusCode != 206 ||
          res.headers.value('content-range') != 'bytes $start-$end/$editionSize' ||
          res.headers.contentType?.mimeType != 'video/webm' ||
          res.contentLength != end - start + 1) {
        await res.listen(null).cancel();
        return false;
      }
      final bytes = BytesBuilder(copy: false);
      await for (final b in res.timeout(const Duration(seconds: 5))) {
        bytes.add(b);
        if (bytes.length > end - start + 1) return false;
      }
      if (bytes.length != end - start + 1) return false;
      if (start == 0) {
        final data = bytes.takeBytes();
        if (data[0] != 26 ||
            data[1] != 69 ||
            data[2] != 223 ||
            data[3] != 163 ||
            !String.fromCharCodes(data.take(65536)).contains('V_VP9')) {
          return false;
        }
      }
    }
    return true;
  }

  final String host, _token;
  final int port;
  late final HttpClient _client;
  HttpServer? _local;
  Future<void>? _starting;
  final _leases = <String, String>{};
  final _views = <String, (String, String, bool Function())>{};
  final _holding = <String>{};

  QuarkStream? window(String id, String kind, String revision, String session, bool Function() permitted) {
    if (_closed ||
        !_holding.contains(session) ||
        !permitted() ||
        !validId(id) ||
        !RegExp(r'^[0-9a-f]{32}$').hasMatch(revision)) {
      return null;
    }
    if (_views[id]?.$1 != revision) _leases.remove(id);
    _views[id] = (revision, session, permitted);
    return stream(id, kind, temporary: true);
  }

  bool _closed = false;
  static bool validId(String s) => RegExp(r'^[0-9a-f]{64}$').hasMatch(s);
  static bool segment(String s) => RegExp(r'^(?:index\.m3u8|\d{6}\.ts)$').hasMatch(s);
  static bool validRange(String s) => RegExp(r'^bytes=(?:\d{1,18}-\d{0,18}|-\d{1,18})$').hasMatch(s);
  String? _catalogueKey;
  bool get hasCatalogue => _catalogueKey != null && !_closed && !_edition;
  Future<Data> catalogue() {
    if (!hasCatalogue) throw const FormatException();
    return _api('GET', 'explore').timeout(const Duration(seconds: 4));
  }

  Future<HttpClientRequest> _open(String method, String path) async {
    final public = path == 'explore';
    if (public && (!hasCatalogue || method != 'GET')) throw const FormatException();
    if (_closed || _edition && (path != 'media/$publicId' || !{'HEAD', 'GET'}.contains(method))) {
      throw const HttpException('closed');
    }
    final req = await _client
        .openUrl(method, Uri(scheme: 'https', host: host, port: public ? 18767 : port, path: '/v1/$path'))
        .timeout(const Duration(seconds: 4));
    req.followRedirects = false;
    if (_edition) {
      req.headers.set('X-Grant-Ref', _token);
    } else {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${public ? _catalogueKey : _token}');
    }
    req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    return req;
  }

  Future<Data> _api(String method, String path, [Data? body, String? trace]) async {
    final phase =
        path == 'play'
            ? 'play'
            : path == 'page'
            ? 'list'
            : path == 'hold'
            ? 'play'
            : method == 'DELETE'
            ? 'cancel'
            : method == 'POST'
            ? 'submit'
            : 'list';
    final span = Trial.start('lan', phase, trace: trace);
    int? http;
    try {
      final req = await _open(method, path);
      req.headers.set('X-Trial-Trace', span.trace);
      if (body != null) {
        final raw = utf8.encode(jsonEncode(body));
        req.headers.contentType = ContentType.json;
        req.contentLength = raw.length;
        req.add(raw);
      }
      final res = await req.close().timeout(const Duration(seconds: 5));
      http = res.statusCode;
      if (res.statusCode < 200 || res.statusCode >= 300) {
        await res.listen(null).cancel();
        throw CacheRejected(res.statusCode);
      }
      final bytes = <int>[];
      await for (final block in res.timeout(const Duration(seconds: 4))) {
        if (bytes.length + block.length > 262144) throw const FormatException();
        bytes.addAll(block);
      }
      final result = bytes.isEmpty ? <String, dynamic>{} : jsonDecode(utf8.decode(bytes)) as Data;
      span.end(metrics: {'http': res.statusCode, 'bytes': bytes.length});
      return result;
    } on Object catch (e) {
      span.end(status: Trial.failure(e), metrics: {if (http != null) 'http': http});
      rethrow;
    }
  }

  bool? _rolling;
  List<Data>? _previous;
  int _revision = 0;

  Future<bool> _supported() async => _rolling ??= (await _api('GET', 'health'))['rolling'] == 1;

  Future<List<Data>> jobs() async {
    if (!await _supported()) return ((await _api('GET', 'jobs'))['jobs'] as List).whereType<Data>().toList();
    // Publish only one complete generation, even when the NAS turns over mid-scan.
    for (var attempt = 0; attempt < 2; attempt++) {
      final rows = <Data>[];
      var cursor = 0, revision = 0;
      try {
        do {
          final page = await _api('POST', 'page', {'cursor': cursor, 'revision': revision});
          final generation = page['revision'] as int;
          if (cursor == 0 && generation == _revision && _previous != null) return _previous!;
          if (cursor != 0 && revision != generation) throw const CacheRejected(409);
          revision = generation;
          final items = (page['jobs'] as List).cast<Data>();
          final next = page['next'] as int;
          if (items.length > 64 || next != 0 && (items.isEmpty || next != cursor + items.length)) {
            throw const FormatException();
          }
          rows.addAll(items);
          cursor = next;
        } while (cursor != 0);
        _revision = revision;
        _previous = rows.every((j) => j['state'] == 'ready' || j['state'] == 'failed') ? rows : null;
        return rows;
      } on CacheRejected catch (e) {
        if (e.status != 409 || attempt > 0) rethrow;
      }
    }
    throw const CacheRejected(409);
  }

  Future<Data> request(
    String id,
    String url,
    bool night, {
    required String work,
    required bool priority,
    String? trace,
  }) async {
    if (!validId(id) || !validId(work) || !publicMedia(url)) throw const FormatException();
    final current = await _supported();
    return _api('POST', 'jobs', {
      'id': id,
      'url': url,
      'night': night,
      if (current) 'work': work,
      if (current) 'priority': priority,
    }, trace);
  }

  Future<void> hold(String session, String work, int seconds) async {
    if (_closed || !validId(session) || !validId(work)) return;
    if (seconds == 0) _holding.remove(session);
    final generation = _releaseGeneration;
    try {
      if (await _supported()) {
        await _api('POST', 'hold', {'session': session, 'work': work, 'seconds': seconds});
        if (!_closed && seconds > 0 && generation == _releaseGeneration) _holding.add(session);
      }
    } on Object {
      // The playback and online fallback paths must remain available.
    }
  }

  Future<void> remove(String id) async {
    if (!validId(id)) throw const FormatException();
    await _api('DELETE', 'jobs/$id');
    _leases.remove(id);
  }

  int _pulse = 0;
  Future<void> priority(String id, int seconds, {bool watched = false}) async {
    if (id.isNotEmpty && !validId(id)) return;
    try {
      final pulse = ++_pulse;
      // Pin this media even when the downloader can run. The legacy
      // endpoint uses a separate global pause independent of keyed leases.
      final pin = id.isNotEmpty && seconds == 0;
      await _api('POST', 'play', {'id': id, 'seconds': pin ? 35 : seconds, if (watched) 'watched': true});
      if (pin && pulse == _pulse) await _api('POST', 'play', {'id': '', 'seconds': 0});
    } on Object {
      /* Playback is independent of the courtesy pause. */
    }
  }

  static bool publicMedia(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri.host.endsWith('.local') ||
        !uri.host.contains('.') ||
        value.length > 4096) {
      return false;
    }
    final ip = InternetAddress.tryParse(uri.host);
    if (ip != null) {
      final b = ip.rawAddress;
      if (b.length != 4 ||
          b[0] == 0 ||
          b[0] == 10 ||
          b[0] == 127 ||
          b[0] >= 224 ||
          b[0] == 169 && b[1] == 254 ||
          b[0] == 172 && b[1] >= 16 && b[1] <= 31 ||
          b[0] == 192 && b[1] == 168 ||
          b[0] == 100 && b[1] >= 64 && b[1] <= 127) {
        return false;
      }
    }
    return true;
  }

  Future<void> bind() => _starting ??= _bind();
  Future<void> _bind() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    if (_closed) {
      await server.close(force: true);
      return;
    }
    _local = server;
    server.listen((r) => unawaited(_serve(r)), onError: (Object _) {});
  }

  QuarkStream? stream(String id, String kind, {bool temporary = false}) {
    if (!temporary && _views.remove(id) != null) _leases.remove(id);
    final server = _local;
    if (_closed || server == null || !validId(id) || !{'file', 'hls'}.contains(kind)) return null;
    final token = _leases.putIfAbsent(id, () {
      final random = Random.secure();
      return base64UrlEncode(List.generate(24, (_) => random.nextInt(256)));
    });
    // The pinned native plugin assumes long extensionless paths are HLS.
    // Keep the suffix on loopback only. Media3 can sniff a .bin file.
    final suffix = kind == 'hls' ? '/index.m3u8' : '.bin';
    return QuarkStream('http://127.0.0.1:${server.port}/$token/$id$suffix', const {});
  }

  static const sampleId = '80ad7dd3288a92ea643ec8dfc4cf79c0c4d305a36eb6c686c156f50e29c103ba';
  bool _interruptSample = false;
  void interruptSample() {
    _interruptSample = true;
  }

  int _releaseGeneration = 0;
  void release() {
    _releaseGeneration++;
    _views.clear();
    _holding.clear();
    _interruptSample = false;
    _leases.clear();
  }

  Future<void> _serve(HttpRequest req) async {
    final out = req.response;
    HttpClientRequest? upstream;
    TrialSpan? media;
    try {
      final parts = req.uri.pathSegments;
      final file = parts.length == 2 && parts[1].endsWith('.bin');
      final id =
          file
              ? parts[1].substring(0, parts[1].length - 4)
              : parts.length == 3
              ? parts[1]
              : '';
      final range = req.headers.value(HttpHeaders.rangeHeader);
      if (_closed ||
          req.uri.hasQuery ||
          req.uri.hasAuthority ||
          !{'HEAD', 'GET'}.contains(req.method) ||
          (parts.length != 2 && parts.length != 3) ||
          parts.length == 3 && !segment(parts.last) ||
          !validId(id) ||
          _leases[id] != parts.first ||
          (range != null && !validRange(range))) {
        out.statusCode = 404;
        return;
      }
      if (parts.length == 2 || parts.last == 'index.m3u8') {
        media = Trial.start('lan', _views.containsKey(id) ? 'window' : 'media');
      }
      final view = _views[id];
      bool allowed() =>
          !_closed && _leases[id] == parts.first && (view == null || _holding.contains(view.$2) && view.$3());
      if (!allowed()) throw const HttpException('closed');
      final base = view == null ? 'media' : 'window';
      final path = file ? '$base/$id' : '$base/$id/${parts.last}';
      final call = upstream = await _open(req.method, path);
      if (!allowed()) throw const HttpException('closed');
      if (view != null) {
        call.headers.set('X-Ghosten-Session', view.$2);
        call.headers.set('X-Ghosten-Window', view.$1);
      }
      if (media != null) call.headers.set('X-Trial-Trace', media.trace);
      if (range != null) call.headers.set(HttpHeaders.rangeHeader, range);
      final res = await call.close().timeout(const Duration(seconds: 5));
      media?.end(status: res.statusCode < 400 ? 'ok' : 'error', metrics: {'http': res.statusCode});
      if (!{200, 206, 416}.contains(res.statusCode)) {
        await res.listen(null).cancel();
        out.statusCode = 502;
        return;
      }
      out.statusCode = res.statusCode;
      for (final k in ['content-type', 'content-length', 'accept-ranges', 'content-range', 'etag', 'last-modified']) {
        final value = res.headers.value(k);
        if (value != null) out.headers.set(k, value);
      }
      out.headers.set('Cache-Control', 'no-store');
      if (req.method == 'HEAD') {
        await res.drain<void>();
        return;
      }
      if (view != null) {
        await out.addStream(
          res.timeout(const Duration(seconds: 5)).map((bytes) {
            if (!allowed()) throw const HttpException('closed');
            return bytes;
          }),
        );
      } else if (_interruptSample && id == sampleId) {
        // Stall only the middle of the fixed Sintel fixture. Preserve the
        // MP4 metadata seek near EOF, and let the actual decoder drive retries.
        var offset = int.tryParse(RegExp(r'^bytes=(\d+)').firstMatch(range ?? '')?.group(1) ?? '') ?? 0;
        await for (final block in res.timeout(const Duration(seconds: 10))) {
          if (offset >= 1024 * 1024 && offset < 3600000) {
            await out.flush();
            await Future<void>.delayed(const Duration(seconds: 18));
            return;
          }
          out.add(block);
          offset += block.length;
        }
      } else {
        await out.addStream(res.timeout(const Duration(seconds: 10)));
      }
    } on Object catch (e) {
      media?.end(status: Trial.failure(e));
      upstream?.abort();
      try {
        out.statusCode = 502;
      } on Object {
        /* Disconnected decoder. */
      }
    } finally {
      try {
        await out.close();
      } on Object {
        /* Client cancelled. */
      }
    }
  }

  void dispose() {
    _closed = true;
    release();
    _client.close(force: true);
    unawaited(_local?.close(force: true));
  }
}
