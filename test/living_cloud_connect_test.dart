import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cloud_connect.dart';
import 'package:ghosten_player/pages_tv/living/cloud_connect_login.dart';
import 'package:ghosten_player/pages_tv/living/cloud_dav.dart';
import 'package:ghosten_player/pages_tv/living/media_stream.dart';

/// Only a test-local HTTP transport. All requests, including redirects, must
/// first pass through production HTTPS URL and origin checks.
class _Loopback extends HttpOverrides {
  _Loopback(this.port);
  final int port;
  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(super.createHttpClient(context), port);
}

class _Client implements HttpClient {
  _Client(this.inner, this.port);
  final HttpClient inner;
  final int port;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    expect(url.scheme, 'https');
    return inner.openUrl(method, url.replace(scheme: 'http', host: '127.0.0.1', port: port));
  }

  @override
  set connectionTimeout(Duration? timeout) => inner.connectionTimeout = timeout;

  @override
  void close({bool force = false}) => inner.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _run(Future<void> Function(HttpRequest) respond, Future<void> Function() check) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final subscription = server.listen((request) async {
    await respond(request);
    await request.response.close();
  });
  try {
    await HttpOverrides.runWithHttpOverrides(check, _Loopback(server.port));
  } finally {
    await server.close(force: true);
    await subscription.cancel();
  }
}

void main() {
  const base = 'https://cloud.example/home';
  const login = '$base/index.php/login/v2/flow/phone-only';
  const endpoint = '$base/login/v2/poll';
  final failure = throwsA(isA<CloudFailure>());

  test('Nextcloud v2 handles pending approval, separate poll token and canonical DAV user ID', () async {
    var pending = true;
    await _run(
      (request) async {
        final response = request.response;
        final auth = request.headers.value('Authorization');
        final body = await utf8.decoder.bind(request).join();
        expect(request.headers.value('User-Agent'), 'Ghosten Living TV');
        switch (request.uri.path) {
          case '/home/index.php/login/v2':
            expect(request.method, 'POST');
            expect(body, isEmpty);
            expect(auth, isNull);
            response.write(
              jsonEncode({
                'login': login,
                'poll': {'token': 'tv+secret', 'endpoint': endpoint},
              }),
            );
          case '/home/login/v2/poll':
            expect(request.method, 'POST');
            expect(body, 'token=tv%2Bsecret');
            expect(auth, isNull);
            if (pending) {
              pending = false;
              response.statusCode = 404;
            } else {
              response.write(jsonEncode({'server': '$base/', 'loginName': 'test@example.org', 'appPassword': 'temp'}));
            }
          case '/home/ocs/v1.php/cloud/user':
            expect(request.method, 'GET');
            expect(request.uri.query, 'format=json');
            expect(request.headers.value('OCS-APIRequest'), 'true');
            expect(auth, CloudAccount(base, 'test@example.org', 'temp').headers['authorization']);
            response.write('{"ocs":{"data":{"id":"someone"}}}');
          default:
            fail('unexpected path');
        }
      },
      () async {
        final flow = NextcloudLogin(base);
        try {
          expect((await flow.start()).toString(), login);
          expect(await flow.poll(), isNull);
          final account = (await flow.poll())!;
          expect(account.user, 'test@example.org');
          expect(account.password, 'temp');
          expect(account.root.toString(), '$base/remote.php/dav/files/someone/');
          await expectLater(flow.poll(), failure);
        } finally {
          flow.close();
        }
      },
    );
  });

  test('Nextcloud rejects foreign, malformed and expired login sessions without redirecting credentials', () async {
    for (final address in ['http://cloud.example', 'https://u:p@cloud.example', '$base?hidden', '$base#bad']) {
      expect(() => NextcloudLogin(address), failure);
    }
    final variants = [
      {'login': 'https://other.example/login/v2/flow/page', 'endpoint': endpoint},
      {'login': login, 'endpoint': 'https://other.example/login/v2/poll'},
      {'login': login, 'endpoint': '$base/login/v2/poll?debug=1'},
      {'login': login, 'endpoint': '$base/login/v2/flow/user'},
      {'login': '$base/login/v2/flow/tv', 'endpoint': endpoint},
      {'login': login, 'endpoint': endpoint},
    ];
    var index = 0;
    await _run(
      (request) async {
        final response = request.response;
        expect(request.headers.value('Authorization'), isNull);
        await request.drain<void>();
        if (request.uri.path == '/home/login/v2/poll') {
          response.write('{"server":"https://evil.example/","loginName":"a","appPassword":"secret"}');
          return;
        }
        expect(request.uri.path, '/home/index.php/login/v2');
        final data = variants[index++];
        response.write(
          jsonEncode({
            'login': data['login'],
            'poll': {'token': 'tv', 'endpoint': data['endpoint']},
          }),
        );
      },
      () async {
        for (var i = 0; i < variants.length; i++) {
          final flow = NextcloudLogin(base);
          if (i < variants.length - 1) {
            await expectLater(flow.start(), failure);
          } else {
            await flow.start();
            await expectLater(flow.poll(), failure);
          }
          flow.close();
          await expectLater(flow.poll(), failure);
        }
      },
    );
  });

  test('DAV stores sidecar names, bounds reads and refuses media, HTML redirects and unsafe paths', () async {
    final account = CloudAccount(base, 'test', 'application');
    const names = ['poster.jpg', 'a.png', 'b.webp', 'C.JPEG', 'M.NFO', 'movie.mp4', 'misc.txt'];
    final xml = StringBuffer('<multistatus xmlns="DAV:">');
    for (final name in ['', ...names]) {
      xml.write('<response><href>/home/$name</href><propstat><prop><resourcetype>');
      if (name.isEmpty) xml.write('<collection/>');
      xml.write('</resourcetype></prop><status>HTTP/1.1 200 OK</status></propstat></response>');
    }
    xml.write('</multistatus>');
    final files = WebDav.parseDirectory(account.root, '', xml.toString());
    expect(files.map((e) => e.path), unorderedEquals(names.take(6)));
    expect(files.where((e) => e.media).single.path, 'movie.mp4');
    await _run(
      (request) async {
        expect(request.method, 'GET');
        expect(request.headers.value('Range'), isNull);
        expect(request.headers.value('Authorization'), account.headers['authorization']);
        if (request.uri.path.endsWith('a.png')) {
          request.response.statusCode = 302;
          request.response.headers.set('Location', 'https://other.example/poster.jpg');
          return;
        }
        request.response.write('data');
      },
      () async {
        final dav = WebDav(account);
        try {
          expect(utf8.decode(await dav.sidecar('M.NFO', 4)), 'data');
          for (final path in ['movie.mp4', '../poster.jpg', 'a.png']) {
            await expectLater(dav.sidecar(path, 10), failure);
          }
          await expectLater(dav.sidecar('b.webp', 3), failure);
        } finally {
          dav.close();
        }
      },
    );
  });

  test('Large collections parse outside the interface and an incomplete Nutstore page fails closed', () async {
    final account = CloudAccount(DrivePreset.nutstore.address, 'test', 'application');
    var count = 520;
    await _run(
      (request) async {
        await request.drain<void>();
        request.response.statusCode = 207;
        request.response.write('<multistatus xmlns="DAV:">');
        for (var index = 0; index <= count; index++) {
          final name = index == 0 ? '' : '$index.mp4';
          final type = index == 0 ? '<collection/>' : '';
          request.response.write(
            '<response><href>/dav/$name</href><propstat><prop>'
            '<resourcetype>$type</resourcetype></prop><status>HTTP/1.1 200 OK</status></propstat></response>',
          );
        }
        request.response.write('</multistatus>');
      },
      () async {
        final dav = WebDav(account);
        try {
          expect((await dav.list('')).length, count);
          count = 750;
          await expectLater(
            dav.list(''),
            throwsA(isA<CloudFailure>().having((e) => e.message, 'cap', contains('750'))),
          );
        } finally {
          dav.close();
        }
      },
    );
  });

  test('123 Drive allows only its own HTTPS hosts and never reattaches credentials to a redirect', () async {
    final account = CloudAccount(DrivePreset.pan.address, 'test', 'application');
    final clientHeaders = account.headers;
    var count = 0;
    await _run(
      (request) async {
        final path = request.uri.path;
        final response = request.response;
        count++;
        expect(request.headers.value('Range'), 'bytes=0-0');
        expect(
          request.headers.value('Authorization'),
          path.startsWith('/webdav/') ? clientHeaders['authorization'] : null,
        );
        final target = switch (path) {
          '/webdav/start' => 'https://cdn.123pan.cn/signed',
          '/signed' => 'https://webdav.123pan.cn/again',
          '/webdav/downgrade' => 'http://cdn.123pan.cn/bad',
          '/webdav/leak' => 'https://not123pan.cn/bad',
          '/webdav/private' => 'https://localhost/private',
          '/webdav/port' => 'https://cdn.123pan.cn:5555/bad',
          '/webdav/user' => 'https://a:p@cdn.123pan.cn/bad',
          '/again' => null,
          _ => throw StateError('Unexpected request'),
        };
        if (target != null) {
          response.statusCode = 302;
          response.headers.set('Location', target);
        } else {
          response.statusCode = 206;
          response.headers.set('Content-Range', 'bytes 0-0/4096');
          response.add([1]);
        }
      },
      () async {
        final client = HttpClient();
        final dav = WebDav(account);
        try {
          await dav.check('start');
          expect(count, 3);
          for (final path in ['downgrade', 'leak', 'private', 'port', 'user']) {
            await expectLater(
              requestCloudMedia(client, account.resolve(path), clientHeaders, range: 'bytes=0-0'),
              throwsA(isA<HttpException>()),
            );
          }
          expect(count, 8);
        } finally {
          client.close(force: true);
          dav.close();
        }
      },
    );
  });

  testWidgets('TV preset selection with remote uses designated endpoint and masked password', (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    CloudAccount? account;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder:
              (context) => TextButton(
                onPressed: () async {
                  account = await connectNutstore(context);
                },
                child: const Text('open'),
              ),
        ),
      ),
    );
    Future<void> key(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('在 123 云盘 App'), findsOneWidget);
    await key(LogicalKeyboardKey.arrowRight);
    expect(find.textContaining('在坚果云 App'), findsOneWidget);
    await key(LogicalKeyboardKey.arrowDown);
    for (final value in ['client@example.org', 'app-secret']) {
      await key(LogicalKeyboardKey.select);
      await tester.enterText(find.byType(TextFormField), value);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }
    expect(find.text('app-secret'), findsNothing);
    expect(find.text('应用密码已输入'), findsOneWidget);
    await key(LogicalKeyboardKey.select);
    expect(account?.root.toString(), 'https://dav.jianguoyun.com/dav/');
    expect(account?.user, 'client@example.org');
    expect(account?.password, 'app-secret');
  });
}
