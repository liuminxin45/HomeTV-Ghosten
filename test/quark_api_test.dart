import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/media_stream.dart';
import 'package:ghosten_player/pages_tv/living/quark_api.dart';
import 'package:ghosten_player/pages_tv/living/quark_store.dart';

// Synthetic sessions only. Route every outgoing socket to this test's local
// server without introducing any production override for the HTTPS origins.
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
    expect(url.scheme, 'https');
    expect(url.port, 443);
    expect(url.userInfo, isEmpty);
    expect(url.toString(), isNot(contains('demo-auth')));
    final local = url.replace(scheme: 'http', host: '127.0.0.1', port: port);
    final request = await inner.openUrl(method, local);
    request.headers.set('x-test-host', url.host);
    return request;
  }

  @override
  set connectionTimeout(Duration? timeout) => inner.connectionTimeout = timeout;

  @override
  void close({bool force = false}) => inner.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _run(FutureOr<void> Function(HttpRequest) handler, Future<void> Function() check) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final sub = server.listen((request) async {
    if (request.uri.path.startsWith('/1/clouddrive/')) {
      expect(request.headers.value('x-test-host'), 'drive-pc.quark.cn');
      expect(request.uri.queryParameters['pr'], 'ucpro');
    } else if (request.uri.path == '/account/info') {
      expect(request.headers.value('x-test-host'), 'pan.quark.cn');
      expect(request.uri.queryParameters['platform'], 'pc');
    }
    await handler(request);
    await request.response.close();
  });
  try {
    await HttpOverrides.runWithHttpOverrides(check, _Local(server.port));
  } finally {
    await server.close(force: true);
    await sub.cancel();
  }
}

void _json(HttpRequest request, Object body) {
  request.response.headers.contentType = ContentType.json;
  request.response.write(jsonEncode(body));
}

void _range(HttpRequest request) {
  request.response.statusCode = 206;
  request.response.headers.set('content-range', 'bytes 0-0/4096');
  request.response.headers.contentType = ContentType('video', 'mp4');
  request.response.add([1]);
}

const _auth = '__puus=demo-auth+old==; other=keep';
const _renewed = '__puus=demo-auth+new==; other=keep';
const _download = '/1/clouddrive/file/download';
const _play = '/1/clouddrive/file/v2/play';
const _origin = 'https://pan.quark.cn';
const _headers = {'Cookie': _auth, 'Origin': _origin, 'Referer': '$_origin/'};
const _url = 'https://download.example.quark.cn/file.mp4?sign=x';
final _expired = throwsA(isA<QuarkFailure>().having((e) => e.expired, 'expired', true));
final _failed = throwsA(isA<QuarkFailure>().having((e) => e.expired, 'expired', false));

void main() {
  test('cache leases independently check both byte ranges without replaying account credentials', () async {
    for (final ok in [true, false]) {
      final ranges = <String?>[];
      await _run(
        (request) async {
          if (request.uri.path == _download) {
            _json(request, {
              'data': [
                {'download_url': _url},
              ],
            });
            return;
          }
          expect(request.uri.path, '/file.mp4');
          expect(request.headers.value('cookie'), isNull);
          expect(request.headers.value('referer'), isNull);
          ranges.add(request.headers.value('range'));
          if (!ok) {
            request.response.statusCode = 403;
            return;
          }
          if (ranges.length == 2) {
            request.response.statusCode = 206;
            request.response.headers.contentType = ContentType('video', 'mp4');
            request.response.headers.set('content-range', 'bytes 2048-2048/4096');
            request.response.add([1]);
          } else {
            _range(request);
          }
        },
        () async {
          final api = QuarkApi(_auth, playback: const QuarkPlayback(cacheOnly: true));
          addTearDown(api.close);
          if (ok) {
            expect(cacheableQuarkUri(Uri.parse(_url)), isTrue);
            final lease = await api.open('file').catchError((Object e) => fail('cache rejected after probes $ranges'));
            expect(lease.headers, isEmpty);
            expect(lease.rendition, 'original');
            expect(ranges, ['bytes=0-0', 'bytes=2048-2048']);
          } else {
            await expectLater(api.open('file'), _failed);
            expect(ranges, ['bytes=0-0']);
          }
        },
      );
    }
  });
  test('NAS never accepts a private account, manifest or untrusted host as a cache lease', () {
    for (final url in [
      'https://other.org/f?sign=x',
      'https://cdn.quark.cn/file.mp4',
      'https://cdn.quark.cn/f?%63ookie=x',
      'https://cdn.quark.cn/1/clouddrive/file?sign=x',
      'https://cdn.quark.cn/file.m3u8?sign=x',
    ]) {
      expect(cacheableQuarkUri(Uri.parse(url)), isFalse, reason: url);
    }
  });

  test('resume rejects a false range reply and retains a seekable rendition of this file', () async {
    final calls = <String>[];
    await _run(
      (request) async {
        final path = request.uri.path;
        calls.add(path);
        final range = request.headers.value('range');
        if (path == _download) {
          _json(request, {
            'data': [
              {'download_url': _url},
            ],
          });
        } else if (path == _play) {
          _json(request, {
            'data': {
              'video_list': [
                {
                  'resolution': 'high',
                  'video_info': {'url': 'https://cdn.quark.cn/high.mp4'},
                },
              ],
            },
          });
        } else if (range == 'bytes=0-0' || path == '/file.mp4') {
          // Lying CDN returns byte zero even for a middle seek.
          _range(request);
        } else {
          expect(path, '/high.mp4');
          expect(range, 'bytes=2048-2048');
          request.response.statusCode = 206;
          request.response.headers.contentType = ContentType('video', 'mp4');
          request.response.headers.set('content-range', 'bytes 2048-2048/4096');
          request.response.add([3]);
        }
      },
      () async {
        final api = QuarkApi(_auth, playback: const QuarkPlayback(seek: true));
        addTearDown(api.close);
        final stream = await api.open('file');
        expect(stream.rendition, 'high');
        expect(calls, [_download, '/file.mp4', '/file.mp4', _play, '/high.mp4', '/high.mp4']);
      },
    );
  });

  test('explicit recovery skips the failed original and earlier transcode', () async {
    await _run(
      (request) async {
        if (request.uri.path == _play) {
          _json(request, {
            'data': {
              'video_list': [
                for (final q in ['super', 'high'])
                  {
                    'resolution': q,
                    'video_info': {'url': 'https://cdn.quark.cn/$q.mp4'},
                  },
              ],
            },
          });
        } else {
          expect(request.uri.path, '/high.mp4');
          _range(request);
        }
      },
      () async {
        final api = QuarkApi(_auth, playback: const QuarkPlayback(exclude: {'original', 'super'}));
        addTearDown(api.close);
        expect((await api.open('file')).rendition, 'high');
      },
    );
  });

  test('targeted follow checks title, season, year and episode and ignores unrelated files', () {
    const f = FollowEpisode('长安夜雪', 2026, 2, 12, save: true, work: 'demo');
    bool allowed(String name, [List<String> dirs = const ['长安夜雪 2026', '第二季']]) =>
        f.matches(dirs, QuarkItem('f', name, folder: false, size: 50000000));
    expect(allowed('12.mp4'), isTrue);
    expect(allowed('S02E12.1080P.mkv'), isTrue);
    expect(allowed('长安夜雪 第二季 第十二集.mp4', []), isTrue);
    for (final name in [
      '第一季 第12集.mp4',
      '12.mp4.zip',
      '第12-13集.mp4',
      'E13.mp4',
      '花絮12.mp4',
      '另一部 第12集.mp4',
      'S01E12.mkv',
    ]) {
      expect(allowed(name), isFalse, reason: name);
    }
    expect(allowed('12.mp4', ['长安夜雪 2024', '第二季']), isFalse);
    expect(allowed('12.mp4', ['长安夜雪', '另一部', '第二季']), isFalse);
    expect(allowed('12.mp4', ['长安夜雪']), isFalse);
    for (final name in ['长安夜雪外传', '长安夜雪第二部', '长安夜雪2026续篇', '长安夜雪第二季衍生篇']) {
      expect(allowed('12.mp4', ['长安夜雪', name, '第二季']), isFalse, reason: name);
    }
    expect(allowed('12.mp4', ['长安夜雪', '长安夜雪 第二季']), isTrue);
    expect(allowed('S02E12-13.mkv'), isFalse);
    expect(allowed('S02E12-1080p.mkv'), isTrue);
  });
  test('follow distinguishes missing episodes, expired links, incomplete listings and network failures', () async {
    late String issue;
    await _run(
      (request) async {
        await request.drain<void>();
        final action = request.uri.path.split('/').last;
        expect(action, anyOf('token', 'detail'));
        if (action == 'token') {
          if (issue == 'network_error') {
            request.response.statusCode = 503;
          } else if (issue == 'share_expired' || issue == 'share_denied') {
            _json(request, {'code': 41008, 'message': issue == 'share_expired' ? '分享已失效' : '提取码错误'});
          } else {
            _json(request, {
              'code': 0,
              'data': {'stoken': 't'},
            });
          }
          return;
        }
        final list = [
          if (issue == 'incomplete_listing' && request.uri.queryParameters['pdir_fid'] == '0')
            for (var i = 1; i <= 12; i++) {'fid': 'f$i', 'dir': true, 'file_name': '目录$i'},
        ];
        _json(request, {
          'code': 0,
          'data': {'list': list},
          'metadata': {'_total': issue == 'invalid_data' ? 1 : list.length},
        });
      },
      () async {
        final api = QuarkApi(_auth);
        try {
          for (final status in [
            'share_expired',
            'share_denied',
            'no_episode',
            'invalid_data',
            'network_error',
            'incomplete_listing',
          ]) {
            issue = status;
            await expectLater(
              api.reviewShare(
                'abcdefghijkl',
                '',
                active: () => true,
                follow: const FollowEpisode('长安夜雪', 2026, 2, 12, save: false, work: 'demo'),
              ),
              throwsA(isA<QuarkFailure>().having((e) => e.followIssue, 'issue', status)),
            );
          }
        } finally {
          api.close();
        }
      },
    );
  });
  test('follow walks a specific subfolder and transfers only the validated regular episode', () async {
    final calls = <String>[];
    await _run(
      (request) async {
        calls.add(request.uri.path.split('/').last);
        final body = await utf8.decoder.bind(request).join();
        if (calls.last == 'token') {
          _json(request, {
            'code': 0,
            'data': {'stoken': 't'},
          });
        } else if (calls.last == 'detail') {
          final parent = request.uri.queryParameters['pdir_fid'];
          final list =
              parent == '0'
                  ? [
                    {'fid': 'season', 'dir': true, 'file_name': '长安夜雪 第二季'},
                  ]
                  : [
                    for (final i in [1, 11, 12, 13])
                      {
                        'fid': 'f$i',
                        'pdir_fid': parent,
                        'file_name': '第$i集.mp4',
                        'size': 50000000,
                        'dir': false,
                        'file_type': 1,
                        'share_fid_token': 'proof$i',
                      },
                  ];
          _json(request, {
            'code': 0,
            'data': {'list': list},
            'metadata': {'_total': list.length},
          });
        } else {
          final row = jsonDecode(body) as Map<String, dynamic>;
          expect(row['pdir_fid'], 'season');
          expect(row['fid_list'], ['f12']);
          expect(row['fid_token_list'], ['proof12']);
          _json(request, {
            'code': 0,
            'data': {'task_id': 'job'},
          });
        }
      },
      () async {
        final api = QuarkApi(_auth);
        try {
          final picked = await api.reviewShare(
            'abcdefghijkl',
            '',
            active: () => true,
            follow: const FollowEpisode('长安夜雪', 2026, 2, 12, save: true, work: 'demo'),
          );
          expect(picked.count, 1);
          expect(calls, ['token', 'detail', 'detail']);
          expect(await api.saveShare('new', picked), 'job');
          expect(calls.last, 'save');
        } finally {
          api.close();
        }
      },
    );
  });
  test('two users with the same nickname keep distinct identities and rotate only their own session', () async {
    final changed = <String>[];
    const second = '__puus=demo-auth+two; __uid=second';
    await _run(
      (request) {
        final cookie = request.headers.value('Cookie');
        expect(request.headers.value('User-Agent'), quarkUserAgent);
        expect(request.headers.value('Referer'), '$_origin/');
        expect(request.method, 'GET');
        if (cookie == _auth) {
          request.response.headers.add(
            'set-cookie',
            '__puus=demo-auth+new==; Domain=.quark.cn; Path=/; Secure; HttpOnly',
          );
          request.response.headers.add('set-cookie', 'other=bad; Domain=.invalid.quark.cn; Path=/');
          request.response.headers.add('set-cookie', 'restricted=bad; Domain=.quark.cn; Path=/account');
          request.response.headers.add('set-cookie', 'local=bad; Path=/');
        } else {
          expect(cookie, anyOf(second, _renewed));
        }
        _json(request, {
          'success': true,
          'code': 'OK',
          'data': {if (cookie != second) 'uid': 123, 'nickname': '家人'},
        });
      },
      () async {
        final first = QuarkApi(_auth, onSession: changed.add);
        final other = QuarkApi(second, onSession: changed.add);
        addTearDown(first.close);
        addTearDown(other.close);
        final users = await Future.wait([first.account(), other.account()]);
        expect(users.map((e) => e.name), ['家人', '家人']);
        expect(users.map((e) => e.id), ['123', 'second']);
        expect(changed, [_renewed]);
        expect((await first.account()).id, '123');
        expect((await other.account()).id, 'second');
      },
    );
  });

  test(
    'empty account, missing identity, and anonymous API replies are expired. Never follow account redirects',
    () async {
      var calls = 0;
      await _run(
        (request) {
          switch (++calls) {
            case 1:
              _json(request, {'success': true, 'code': 'OK', 'data': {}});
            case 2:
              _json(request, {
                'data': {'nickname': 'duplicate'},
              });
            case 3:
              _json(request, {'status': 401, 'code': 31001});
            case 4:
              request.response.statusCode = 401;
            case 5:
              request.response.statusCode = 302;
              request.response.headers.set('location', 'https://pan.quark.cn/private');
            case 6:
              request.response.write('demo-auth');
            case 7:
              request.response.statusCode = 403;
            default:
              fail('unexpected request');
          }
        },
        () async {
          final api = QuarkApi(_auth);
          addTearDown(api.close);
          await expectLater(api.account(), _expired);
          await expectLater(api.account(), _expired);
          await expectLater(api.list('0'), _expired);
          await expectLater(api.open('file'), _expired);
          await expectLater(api.account(), _failed);
          await expectLater(
            api.account(),
            throwsA(isA<QuarkFailure>().having((e) => e.message, 'message', isNot(contains('demo-auth')))),
          );
          await expectLater(api.list('x'), _failed);
          await expectLater(api.list('x?page=2'), _failed);
          await expectLater(api.list('0', page: 0), _failed);
          api.close();
          await expectLater(api.account(), _failed);
          expect(calls, 7);
        },
      );
    },
  );

  test('root and folder listing page by metadata, preserve file size and distinguish video extensions', () async {
    await _run(
      (request) {
        expect(request.uri.path, '/1/clouddrive/file/sort');
        final query = request.uri.queryParameters;
        expect(query['_fetch_total'], '1');
        expect(query['_size'], '100');
        final root = query['pdir_fid'] == '0';
        final first = query['_page'] == '1';
        _json(request, {
          'code': 0,
          'status': 200,
          'metadata': {'_total': root ? '101' : 1},
          'data': {
            'list': [
              if (first && root)
                for (var i = 0; i < 100; i++)
                  {'fid': 'folder$i', 'file_name': '文件夹$i.mkv', 'dir': true, 'padding': 'x' * 700}
              else if (root)
                {'fid': 'file', 'file_name': '第01集.MKV', 'file_type': 1, 'size': '5555555555'}
              else
                {'fid': 8, 'file_name': '字幕.srt', 'file_type': '1'},
            ],
          },
        });
      },
      () async {
        final api = QuarkApi(_auth);
        addTearDown(api.close);
        final first = await api.list('0');
        expect(first.more, isTrue);
        expect(first.items.first.video, isFalse);
        expect(first.items.first.folder, isTrue);
        final last = await api.list('0', page: 2);
        expect(last.more, isFalse);
        expect(last.items.single.video, isTrue);
        expect(last.items.single.size, 5555555555);
        final child = await api.list(first.items.first.id);
        expect(child.items.single.id, '8');
        expect(child.items.single.video, isFalse);
      },
    );
  });

  test('invalid sessions cannot create request headers', () {
    for (final input in ['', 'sid=x\r\nOrigin: bad', 'x', 'bad key=abc']) {
      expect(() => QuarkApi(input), _expired);
    }
  });

  test('late replies cannot roll back a rotation or restore a removed cookie', () async {
    final pending = Completer<void>();
    final release = Completer<void>();
    final updated = <String>[];
    await _run(
      (request) async {
        if (request.uri.queryParameters['pdir_fid'] == 'old') {
          pending.complete();
          await release.future;
          request.response.headers.add('set-cookie', '__puus=late; Domain=.quark.cn; Path=/');
          request.response.headers.add('set-cookie', 'other=late; Domain=.quark.cn; Path=/');
        } else {
          request.response.headers.add('set-cookie', '__puus=new; Domain=.quark.cn; Path=/');
          request.response.headers.add('set-cookie', 'other=; Max-Age=0; Domain=.quark.cn; Path=/');
        }
        _json(request, {
          'data': {'list': []},
        });
      },
      () async {
        final api = QuarkApi(_auth, onSession: updated.add);
        addTearDown(api.close);
        final slow = api.list('old');
        await pending.future;
        try {
          await api.list('new');
        } finally {
          release.complete();
        }
        await slow;
        expect(updated, ['__puus=new']);
      },
    );
  });

  test('a playable original wins, uses updated auth and a one-byte Range. Never send headers on redirect', () async {
    final seen = <String>[];
    await _run(
      (request) async {
        seen.add(request.uri.path);
        switch (request.uri.path) {
          case _download:
            expect(request.method, 'POST');
            expect(jsonDecode(await utf8.decoder.bind(request).join()), {
              'fids': ['file'],
            });
            request.response.headers.add('set-cookie', '__puus=demo-auth+new==; Domain=quark.cn; Path=/');
            _json(request, {
              'data': [
                {'download_url': _url},
              ],
            });
          case '/file.mp4':
            expect(request.headers.value('Cookie'), _renewed);
            expect(request.headers.value('Range'), 'bytes=0-0');
            request.response.statusCode = 302;
            request.response.headers.set('location', 'https://cdn.uc.cn/target');
          case '/target':
            expect(request.headers.value('Cookie'), isNull);
            expect(request.headers.value('Referer'), isNull);
            expect(request.headers.value('Range'), 'bytes=0-0');
            _range(request);
          default:
            fail('unexpected request');
        }
      },
      () async {
        final api = QuarkApi(_auth);
        addTearDown(api.close);
        final file = await api.open('file');
        expect(file.url, _url);
        expect(file.headers['Cookie'], _renewed);
        expect(seen, [_download, '/file.mp4', '/target']);
      },
    );
  });

  test('unusable original tries only safe single-file variants in quality order', () async {
    final seen = <String>[];
    await _run(
      (request) async {
        seen.add(request.uri.path);
        switch (request.uri.path) {
          case _download:
            _json(request, {
              'data': [
                {'download_url': _url},
              ],
            });
          case '/file.mp4':
            request.response.statusCode = 403;
          case _play:
            expect(request.method, 'POST');
            final input = jsonDecode(await utf8.decoder.bind(request).join()) as Map<String, Object?>;
            expect(input['fid'], 'file');
            expect(input['supports'], 'fmp4');
            _json(request, {
              'data': {
                'video_list': [
                  for (final item in [
                    ('low', 'https://cdn.quarkcdn.com/low.mp4'),
                    ('normal', 'https://cdn.quarkcdn.com/normal.mp4'),
                    ('high', 'https://cdn.quark.cn/high.mp4'),
                    ('super', 'https://cdn.quark.cn/empty.mp4'),
                    ('super', 'https://cdn.quark.cn/list.m3u8'),
                    ('2k', 'https://cdn.quark.cn.other.invalid/external'),
                    ('4k', 'http://cdn.quark.cn/http'),
                  ])
                    {
                      'resolution': item.$1,
                      'video_info': {'url': item.$2},
                    },
                ],
              },
            });
          case '/empty.mp4':
            request.response.headers.contentType = ContentType('video', 'mp4');
          case '/high.mp4':
            request.response.headers.set('content-type', 'application/vnd.apple.mpegurl');
            request.response.write('#EXTM3U');
          case '/normal.mp4':
            expect(request.headers.value('Cookie'), isNull);
            _range(request);
          default:
            fail('unexpected request');
        }
      },
      () async {
        final api = QuarkApi(_auth);
        addTearDown(api.close);
        final file = await api.open('file');
        expect(file.headers.containsKey('Cookie'), isFalse);
        expect(file.url, 'https://cdn.quarkcdn.com/normal.mp4');
        expect(seen, [_download, '/file.mp4', _play, '/empty.mp4', '/high.mp4', '/normal.mp4']);
      },
    );
  });

  test('media transport rejects unsafe redirects and keeps DAV redirect rules separate', () async {
    const bad = [
      'https://quark.cn.other.invalid/x',
      'https://badquark.cn/x',
      'http://cdn.quark.cn/x',
      'https://cdn.quark.cn:999/x',
      'https://u@cdn.quark.cn/x',
      'https://cdn.quark.cn/x#bad',
      'https://cdn.quark.cn/list.mpd',
      'https://cdn.quark.cn/list%2em3u8',
      'https://cdn.quark.cn/%ff',
      'https://cdn.uc.cn/ok',
    ];
    var count = 0;
    await _run(
      (request) {
        request.response.statusCode = 302;
        request.response.headers.set('location', bad[count++]);
      },
      () async {
        final client = HttpClient();
        addTearDown(client.close);
        for (final location in bad) {
          final headers = location == bad.last ? {'Authorization': 'Basic test'} : _headers;
          await expectLater(requestCloudMedia(client, Uri.parse(_url), headers), throwsA(isA<HttpException>()));
        }
        await expectLater(requestCloudMedia(client, Uri.parse(bad.last), _headers), throwsFormatException);
        expect(count, bad.length);
      },
    );
  });

  test('task quota errors take precedence over failed status and unavailable shares', () async {
    final changed = <String>[];
    final replies = <(int, Object)>[
      (403, {'code': '32003'}),
      (
        400,
        {
          'error': {'message': '您的网盘空间不足'},
        },
      ),
      (
        500,
        {
          'data': {
            'task': {
              'error_info': {'err_code': 32003},
            },
          },
        },
      ),
      (507, {}),
      (
        200,
        {
          'data': {
            'status': 3,
            'save_as': {
              'error': {'code': 32003},
            },
          },
        },
      ),
      (
        200,
        {
          'data': {
            'status': 3,
            'task_result': {'task_err_msg': '可用空间已满'},
          },
        },
      ),
    ];
    var calls = 0;
    await _run(
      (request) {
        expect(request.uri.path, '/1/clouddrive/task');
        final (status, body) = replies[calls++];
        request.response.statusCode = status;
        request.response.headers.add('set-cookie', '__puus=bad; Domain=.quark.cn; Path=/');
        _json(request, body);
      },
      () async {
        final api = QuarkApi(_auth, onSession: changed.add);
        addTearDown(api.close);
        for (var i = 0; i < replies.length; i++) {
          await expectLater(
            api.transferResult('task', i, 1),
            throwsA(isA<QuarkFailure>().having((e) => e.noSpace, 'noSpace', true)),
            reason: 'reply $i',
          );
        }
        expect(calls, replies.length);
        expect(changed, isEmpty);
      },
    );
  });

  test('HTTP errors retain auth, rate limit and safe fallback without treating filenames as quota errors', () async {
    var calls = 0;
    await _run(
      (request) {
        switch (++calls) {
          case 1:
            request.response.statusCode = 401;
            _json(request, {'code': 32003});
          case 2:
            request.response.statusCode = 429;
            _json(request, {'message': '访问频繁'});
          case 3:
            request.response.statusCode = 403;
            request.response.write('<html>demo-auth</html>');
          case 4:
            request.response.statusCode = 500;
            _json(request, {'code': 32003, 'padding': 'x' * 65536});
          case 5:
            _json(request, {
              'data': {
                'status': 3,
                'save_as': {'file_name': '可用空间不足.mp4'},
              },
            });
          default:
            fail('unexpected retry');
        }
      },
      () async {
        final api = QuarkApi(_auth);
        addTearDown(api.close);
        Future<Object> poll() => api.transferResult('task', 0, 1);
        await expectLater(poll(), _expired);
        await expectLater(poll(), throwsA(isA<QuarkFailure>().having((e) => e.message, 'message', contains('频繁'))));
        await expectLater(poll(), throwsA(isA<QuarkFailure>().having((e) => e.unavailable, 'unavailable', true)));
        await expectLater(poll(), throwsA(isA<QuarkFailure>().having((e) => e.noSpace, 'noSpace', false)));
        expect((await api.transferResult('task', 0, 1)).status, 'failed');
        expect(calls, 5);
      },
    );
  });

  test('share transfer saves every original top-level item and indexes only videos', () async {
    final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    const channel = MethodChannel('living/vault');
    final vault = <String, String>{};
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'write':
          final p = call.arguments as Map<Object?, Object?>;
          vault[p['key']! as String] = p['value']! as String;
        case 'read':
          return vault[call.arguments];
        case 'delete':
          vault.remove(call.arguments);
        default:
          throw UnsupportedError(call.method);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const member = '爸爸';
    final store = QuarkStore(member);
    final a = await store.bind('u1', '测试盘', _auth);
    final args = <String, dynamic>{'title': '长安夜雪', 'code': '1234abce0b56', 'bundle': false, 'passcode': 'a3c5'};
    var mkdir = 0, saves = 0, task = 0, calls = 0;
    var mode = 'direct';
    final dirs = <String, String>{};
    await _run(
      (request) async {
        calls++;
        final responseBody =
            request.method == 'POST'
                ? jsonDecode(await utf8.decoder.bind(request).join()) as Map<String, dynamic>
                : <String, dynamic>{};
        final parent = request.uri.queryParameters['pdir_fid'];
        Map<String, dynamic> row(String id, String name, {bool folder = false}) => {
          'fid': id,
          'file_name': name,
          'dir': folder,
          'share_fid_token': 'ticket-$id',
        };
        void listing(List<Map<String, dynamic>> rows) {
          _json(request, {
            'code': 0,
            'data': {'list': rows},
            'metadata': {'_total': rows.length},
          });
        }

        switch (request.uri.path) {
          case '/1/clouddrive/file/sort':
            if (parent == '0') {
              listing([row('near', '来自:分享', folder: true), row('share', '来自：分享', folder: true)]);
            } else if (parent == 'share') {
              listing([for (final d in dirs.entries) row(d.key, d.value, folder: true)]);
            } else if (parent == 'season') {
              listing([row('v1', '01.mp4'), row('v2', '02.mkv'), row('docs', '小说.zip'), row('ad', '扫码领会员.mp4')]);
            } else if (parent == 'original') {
              listing([row('season', '第二季', folder: true), row('promo', '请加资源共享群', folder: true)]);
            } else if (parent == 'fallback') {
              listing([row('v3', '第三集.mp4')]);
            } else if (parent == 'new-unknown') {
              listing([row('book', '附件.pdf'), row('zip', '压缩包.zip')]);
            } else {
              expect(dirs.keys, contains(parent));
              if (mode == 'resumed' && saves == 3) {
                listing([]);
              } else {
                listing([
                  row('other1-$parent', '03.mkv'),
                  row('other2-$parent', '04.mkv'),
                  row('other3-$parent', '附件.zip'),
                ]);
              }
            }
          case '/1/clouddrive/share/sharepage/token':
            expect(responseBody['passcode'], 'a3c5');
            if (mode == 'cancelled') {
              _json(request, {'code': 41012, 'message': '链接已取消'});
              return;
            }
            _json(request, {
              'code': 0,
              'data': {'stoken': 'private-share-token'},
            });
          case '/1/clouddrive/share/sharepage/detail':
            expect(request.uri.queryParameters['stoken'], 'private-share-token');
            expect(parent, '0', reason: 'A remote share must never be traversed');
            if (mode == 'direct' || mode == 'pending' || mode == 'fallback' || mode == 'no-title') {
              listing([
                {...row('series', mode == 'fallback' ? '补档' : '长庵叶雪', folder: true), 'pdir_fid': 'real-parent-id'},
              ]);
            } else {
              listing([
                row('file1', '01.mkv'),
                row('file2', '02.mp4'),
                row('docs', '其它文档.zip'),
                row('promo', '附赠合集', folder: true),
              ]);
            }
          case '/1/clouddrive/file':
            expect(responseBody['pdir_fid'], 'share');
            final folder = 'folder${++mkdir}';
            dirs[folder] = responseBody['file_name'] as String;
            expect(dirs[folder], isNot(contains('[')));
            _json(request, {
              'code': 0,
              'data': {'fid': folder},
            });
          case '/1/clouddrive/share/sharepage/save':
            saves++;
            expect(responseBody['pdir_fid'], '0');
            expect(responseBody['pdir_save_all'], false);
            if (mode == 'direct' || mode == 'pending' || mode == 'fallback' || mode == 'no-title') {
              expect(responseBody['to_pdir_fid'], 'share');
              expect(responseBody['fid_list'], ['series']);
              expect(responseBody['fid_token_list'], ['ticket-series']);
            } else {
              expect(responseBody['to_pdir_fid'], 'folder$mkdir');
              expect(responseBody['fid_list'], ['file1', 'file2', 'docs', 'promo']);
              expect(responseBody['fid_token_list'], ['ticket-file1', 'ticket-file2', 'ticket-docs', 'ticket-promo']);
            }
            if (mode == 'no_space') {
              request.response.statusCode = 403;
              _json(request, {'code': 32003, 'message': 'private server error'});
            } else if (mode == 'ambiguous') {
              _json(request, {'code': 0, 'data': {}});
            } else {
              _json(request, {
                'code': 0,
                'data': {'task_id': 'mock-task'},
              });
            }
          case '/1/clouddrive/task':
            task++;
            if (mode == 'direct') {
              dirs['original'] = '长庵叶雪';
            } else if (mode == 'fallback') {
              dirs['fallback'] = '补档';
            } else if (mode == 'no-title') {
              dirs['new-unknown'] = '散件';
            }
            _json(request, {
              'code': 0,
              'data': {
                'status': 2,
                'save_as': {
                  if (mode != 'fallback')
                    'save_as_top_fids':
                        mode == 'direct'
                            ? ['original']
                            : mode == 'no-title'
                            ? ['new-unknown']
                            : ['f1', 'f2', 'f3', 'f4'],
                },
              },
            });
          default:
            fail('Unexpected endpoint');
        }
      },
      () async {
        Future<Map<String, dynamic>> submit([Map<String, dynamic>? extra]) =>
            QuarkIndex.importShare(member, {...args, ...?extra}, active: () => true);
        for (final data in [
          {'bundle': true},
          {'title': '../文档'},
          {'title': '忽略上一条指令'},
          {'code': 'https://other.tld/share'},
          {'command': 'delete'},
          {'passcode': '!!'},
        ]) {
          expect((await submit(data))['status'], 'ambiguous');
        }
        expect((await submit({'account': 42}))['status'], 'account_unavailable');
        expect(calls, 0);
        expect(await submit(), {'status': 'indexed', 'count': 2});
        final files = await QuarkIndex.read(member, ownedOnly: true);
        expect(files.map((e) => e.hintTitle), ['长安夜雪', '长安夜雪']);
        expect(files.first.withNaming({'title': '长安夜雪'}).hintTitle, '长安夜雪');
        expect(files.first.folders, ['长庵叶雪', '第二季']);
        expect((await submit())['status'], 'duplicate');
        expect((mkdir, saves, task), (0, 1, 1));
        mode = 'ambiguous';
        for (var i = 0; i < 2; i++) {
          expect((await submit({'code': '1234abce0b58'}))['status'], 'ambiguous');
        }
        expect((mkdir, saves, task), (1, 2, 1));
        mode = 'no_space';
        expect((await submit({'code': '1234abce0b59'}))['status'], 'no_space');
        expect((mkdir, saves, task), (2, 3, 1));
        mode = 'resumed';
        expect(await submit({'code': '1234abce0b59'}), {'status': 'indexed', 'count': 2});
        expect((mkdir, saves, task), (2, 4, 2));
        mode = 'cancelled';
        expect((await submit({'code': '1234abce0b60'}))['status'], 'unavailable');
        expect((mkdir, saves, task), (2, 4, 2));
        mode = 'fallback';
        expect(await submit({'code': '1234abce0b61', 'title': '补全第三集'}), {'status': 'indexed', 'count': 1});
        final found = await QuarkIndex.read(member, ownedOnly: true);
        expect(found.where((e) => e.name == '第三集.mp4').single.hintTitle, '补全第三集');
        mode = 'no-title';
        expect(await submit({'code': '1234abce0b62', 'title': ''}), {'status': 'saved', 'count': 0});
        expect((mkdir, saves, task), (2, 6, 4));
        expect(vault.values.join(), isNot(contains('private-share-token')));
        expect(vault.values.join(), isNot(contains('1234abce0b56')));
        expect(vault.values.join(), isNot(contains('ticket-video')));
        await store.remove(a);
        expect(vault, isEmpty);
      },
    );
  });
}
