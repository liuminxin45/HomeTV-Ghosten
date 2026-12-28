import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/media_stream.dart';
import 'package:ghosten_player/pages_tv/living/quark_api.dart';

const _auth = '__puus=synthetic-session';
const _url = 'https://download.quark.cn/media/e1/index.m3u8?sign=secret-root';
const _map = '../init.mp4?sign=secret-init';
const _first = 'parts/first.m4s?sign=secret-first';
const _second = 'https://cdn.uc.cn/slices/second.m4s?sign=secret-second';
const _higher = 'https://download.quark.cn/media/locked/index.m3u8';
const _child = 'https://download.quark.cn/media/e1/low/chunk.m3u8';

String _manifest({String map = _map, String second = _second}) => '''
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-TARGETDURATION:6
#EXT-X-MEDIA-SEQUENCE:0
#EXT-X-MAP:URI="$map"
#EXTINF:6.0,
$_first
#EXTINF:6.0,
$second
#EXT-X-ENDLIST
''';

// Intercept *all* upstream requests, even if the implementation were to
// attempt contacting a blocked host. The player uses a separate loopback client.
class _Local extends HttpOverrides {
  _Local(this.port);
  final int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(super.createHttpClient(context), port);
}

class _Client implements HttpClient {
  _Client(this.inner, this.port);
  final HttpClient inner;
  final int port;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final request = await inner.openUrl(method, url.replace(scheme: 'http', host: '127.0.0.1', port: port));
    request.headers.set('x-test-origin', url.origin);
    return request;
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);
  @override
  set connectionTimeout(Duration? timeout) => inner.connectionTimeout = timeout;
  @override
  set autoUncompress(bool value) => inner.autoUncompress = value;
  @override
  void close({bool force = false}) => inner.close(force: force);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Origin {
  _Origin(this.playlist);
  final String playlist;
  final seen = <String>[];
  final served = <String>[];
  bool rejectHigher = false;

  Future<void> serve(HttpRequest request) async {
    final path = request.uri.path;
    final origin = request.headers.value('x-test-origin');
    final url = '$origin$path';
    seen.add(url);
    final cookie = request.headers.value(HttpHeaders.cookieHeader);
    final response = request.response;
    try {
      if (origin == 'https://drive-pc.quark.cn') {
        expect(cookie, _auth);
        final args = jsonDecode(await utf8.decoder.bind(request).join()) as Map<String, dynamic>;
        response.headers.contentType = ContentType.json;
        if (path == '/1/clouddrive/file/download') {
          expect(args['fids'], ['file']);
          response.statusCode = 400;
          response.write('{"code":400}');
          return;
        }
        expect(path, '/1/clouddrive/file/v2/play');
        expect(args['fid'], 'file');
        response.write(
          jsonEncode({
            'code': 0,
            'data': {
              'video_list': [
                if (rejectHigher)
                  {
                    'resolution': 'super',
                    'video_info': {'url': _higher},
                  },
                {
                  'resolution': 'high',
                  'video_info': {'url': _url},
                },
              ],
            },
          }),
        );
        return;
      }
      if (url == _higher && rejectHigher) {
        response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        response.write('#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6.0,\nfirst.ts\n#EXT-X-ENDLIST\n');
        return;
      }
      if (url == 'https://download.quark.cn/media/locked/first.ts' && rejectHigher) {
        response.statusCode = 403;
        return;
      }
      if (url == _child) {
        expect(request.uri.queryParameters['sign'], 'secret-child');
        response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        response.write(_manifest(map: '../../init.mp4?sign=secret-init').replaceFirst(_first, '../$_first'));
        return;
      }
      if (url == 'https://download.quark.cn/media/e1/index.m3u8') {
        expect(request.uri.queryParameters['sign'], 'secret-root');
        response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        response.write(playlist);
        return;
      }
      final tag = switch (url) {
        'https://download.quark.cn/media/init.mp4' => 'init',
        'https://download.quark.cn/media/e1/parts/first.m4s' => 'first',
        'https://cdn.uc.cn/slices/second.m4s' => 'second',
        _ => fail('Unexpected upstream request: $url'),
      };
      if (tag == 'second') {
        expect(cookie, isNull);
        expect(request.headers.value(HttpHeaders.authorizationHeader), isNull);
      }
      expect(request.uri.queryParameters['sign'], 'secret-$tag');
      response.headers.contentType = ContentType('video', 'mp4');
      final range = request.headers.value(HttpHeaders.rangeHeader);
      final payload = utf8.encode('$tag-media');
      served.add('$tag $range');
      if (range == null) {
        response.add(payload);
      } else {
        final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range)!;
        final start = int.parse(match[1]!);
        final end = (int.tryParse(match[2]!) ?? payload.length - 1).clamp(start, payload.length - 1);
        response.statusCode = 206;
        response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/${payload.length}');
        response.add(payload.sublist(start, end + 1));
      }
    } finally {
      await response.close();
    }
  }
}

Future<void> _run(String manifest, Future<void> Function(_Origin, HttpClient, QuarkApi) check) async {
  final upstream = _Origin(manifest);
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final subscription = server.listen(upstream.serve);
  final player = HttpClient()..findProxy = (_) => 'DIRECT';
  try {
    await HttpOverrides.runWithHttpOverrides(() async {
      final api = QuarkApi(_auth);
      try {
        await check(upstream, player, api);
      } finally {
        api.close();
      }
    }, _Local(server.port));
  } finally {
    player.close(force: true);
    await server.close(force: true);
    await subscription.cancel();
  }
}

Future<({int status, String body, String? range})> _get(HttpClient client, Uri uri, {String? range}) async {
  expect(uri.scheme, 'http');
  expect(uri.host, '127.0.0.1');
  final request = await client.getUrl(uri);
  request.followRedirects = false;
  if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
  final response = await request.close();
  return (
    status: response.statusCode,
    body: await utf8.decoder.bind(response).join(),
    range: response.headers.value(HttpHeaders.contentRangeHeader),
  );
}

void main() {
  test(
    'Quark HLS fallback serves an opaque, bounded playlist with MAP, relative segments and UC byte ranges',
    () async {
      await _run(_manifest(), (origin, player, api) async {
        final stream = await api.open('file');
        expect(stream.url, _url);
        expect(origin.seen.take(2), [
          'https://drive-pc.quark.cn/1/clouddrive/file/download',
          'https://drive-pc.quark.cn/1/clouddrive/file/v2/play',
        ]);
        final lease = await MediaStreamLease.open(Uri.parse(stream.url), stream.headers);
        try {
          expect(lease.local.path, endsWith('.m3u8'));
          expect(lease.local.hasQuery, isFalse);
          final playlist = await _get(player, lease.local);
          expect(playlist.status, 200);
          final text = playlist.body;
          expect(text, startsWith('#EXTM3U'));
          expect(text, contains('#EXT-X-ENDLIST'));
          for (final secret in ['.quark.cn', '.uc.cn', 'sign=', 'secret-', _auth, '/media/', 'parts/', 'slices/']) {
            expect(text, isNot(contains(secret)));
          }
          Uri resolve(String ref) {
            final uri = lease.local.resolve(ref);
            expect(uri.origin, lease.local.origin);
            expect(uri.hasQuery, isFalse);
            expect(uri.path.length, lessThan(256));
            return uri;
          }

          final init = resolve(RegExp(r'#EXT-X-MAP:URI="([^"]+)"').firstMatch(text)![1]!);
          final parts =
              const LineSplitter().convert(text).where((s) => s.isNotEmpty && !s.startsWith('#')).map(resolve).toList();
          expect(parts, hasLength(2));
          expect({init, ...parts}, hasLength(3));
          expect((await _get(player, init)).body, 'init-media');
          expect((await _get(player, parts.first)).body, 'first-media');
          final range = await _get(player, parts.last, range: 'bytes=1-3');
          expect(range, (status: 206, body: 'eco', range: 'bytes 1-3/12'));
          expect(origin.served, contains('second bytes=1-3'));
          final count = origin.seen.length;
          expect((await _get(player, parts.first.resolve('unregistered.m4s'))).status, 404);
          expect(origin.seen, hasLength(count));
        } finally {
          await lease.close();
        }
      });
    },
  );

  test('a readable higher rendition with a denied first segment yields to the next rendition', () async {
    await _run(_manifest(), (origin, player, api) async {
      origin.rejectHigher = true;
      final stream = await api.open('file');
      expect(stream.url, _url);
      expect(
        origin.seen,
        containsAllInOrder([
          _higher,
          'https://download.quark.cn/media/locked/first.ts',
          'https://download.quark.cn/media/e1/index.m3u8',
          'https://download.quark.cn/media/e1/parts/first.m4s',
        ]),
      );
    });
  });

  test('master, relative child playlist and media are served through the same lease', () async {
    const master = '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=500000\nlow/chunk.m3u8?sign=secret-child\n';
    await _run(master, (origin, player, api) async {
      final stream = await api.open('file');
      expect(stream.url, _url);
      final lease = await MediaStreamLease.open(Uri.parse(stream.url), stream.headers);
      try {
        Future<Uri> firstReference(Uri url) async {
          final response = await _get(player, url);
          expect(response.status, 200);
          expect(response.body, startsWith('#EXTM3U'));
          expect(response.body, isNot(contains('secret-')));
          final line = const LineSplitter()
              .convert(response.body)
              .firstWhere((s) => s.isNotEmpty && !s.startsWith('#'));
          final local = url.resolve(line);
          expect(local.origin, lease.local.origin);
          expect(local.hasQuery, isFalse);
          return local;
        }

        final child = await firstReference(lease.local);
        expect(child.path, endsWith('.m3u8'));
        final first = await firstReference(child);
        expect((await _get(player, first)).body, 'first-media');
        expect(origin.seen, containsAllInOrder([_child, 'https://download.quark.cn/media/e1/parts/first.m4s']));
      } finally {
        await lease.close();
      }
    });
  });

  const blocked = 'https://cdn.uc.cn.example.invalid/video.mp4?sign=do-not-expose';
  for (final tag in ['map', 'segment']) {
    test('reject an untrusted HLS $tag before serving any of its URLs', () async {
      final manifest = tag == 'map' ? _manifest(map: blocked) : _manifest(second: blocked);
      await _run(manifest, (origin, player, api) async {
        MediaStreamLease? lease;
        try {
          final stream = await api.open('file');
          lease = await MediaStreamLease.open(Uri.parse(stream.url), stream.headers);
        } on QuarkFailure {
          // A preflight may reject the playlist before creating a lease.
        } on FormatException {
          // A malformed playlist may be rejected during lease creation.
        } on HttpException {
          // The lease may reject an invalid upstream before exposing a route.
        }
        if (lease != null) {
          try {
            final response = await _get(player, lease.local);
            expect(response.status, greaterThanOrEqualTo(400));
            expect(response.body, isNot(contains('do-not-expose')));
            expect(response.body, isNot(contains('#EXTM3U')));
          } finally {
            await lease.close();
          }
        }
        expect(origin.seen, contains('https://download.quark.cn/media/e1/index.m3u8'));
        expect(origin.seen.any((uri) => uri.contains('.invalid')), isFalse);
      });
    });
  }
}
