import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/cloud.dart';
import 'package:ghosten_player/pages_tv/living/cloud_dav.dart';
import 'package:ghosten_player/pages_tv/living/cloud_library.dart';

const _ok = LogicalKeyboardKey.select;
const _down = LogicalKeyboardKey.arrowDown;
const _left = LogicalKeyboardKey.arrowLeft;
const _right = LogicalKeyboardKey.arrowRight;
const _base = 'https://cloud.example/dav';
const _film = CloudEntry('a/春.mp4', etag: 'A');
const _other = CloudEntry('b/春.mp4', etag: 'B');
const _items = [CloudEntry('a/'), CloudEntry('b/'), _film, _other, CloudEntry('a/春.srt')];

class _Remote implements CloudTransport {
  bool offline = false;
  bool authorized = false;
  Completer<List<CloudEntry>>? pending;
  String checked = '';

  @override
  void close() {}

  @override
  Future<void> check(String path) async {
    checked = path;
    if (!authorized) throw const CloudFailure('授权已过期');
  }

  @override
  Future<List<CloudEntry>> list(String directory) async {
    if (pending != null) return pending!.future;
    if (directory == 'b/' && offline) throw const CloudFailure('无法连接网盘');
    return directory == ''
        ? [const CloudEntry('a/'), const CloudEntry('b/'), for (var i = 1; i <= 7; i++) CloudEntry('Music $i.mp3')]
        : [
          for (final item in _items)
            if (item.parent == directory) item,
        ];
  }
}

/// Route only the mock HTTPS origin to a real, ephemeral loopback HTTP server.
/// Production WebDAV still uses normal TLS verification and has no HTTP option.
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
    expect(url.origin, 'https://cloud.example');
    return inner.openUrl(method, url.replace(scheme: 'http', host: '127.0.0.1', port: port));
  }

  @override
  set connectionTimeout(Duration? timeout) => inner.connectionTimeout = timeout;

  @override
  void close({bool force = false}) => inner.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('living/vault');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final vault = <String, String>{};
  final account = CloudAccount(_base, 'test', 'example');
  setUp(() {
    vault.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'read') return vault[call.arguments as String];
      if (call.method == 'delete') {
        vault.remove(call.arguments as String);
      } else {
        expect(call.method, 'write');
        final map = call.arguments as Map<Object?, Object?>;
        vault[map['key']! as String] = map['value']! as String;
      }
      return null;
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('HTTPS, literal paths and DAV XML. No credentials in URLs or server-chosen destinations', () {
    for (final url in [
      'http://cloud.example/dav/',
      'https://u:p@cloud.example/dav',
      '$_base?token=bad',
      '$_base#bad',
      '$_base/a%2Fb',
    ]) {
      expect(() => CloudAccount(url, 'test', 'example'), throwsA(isA<CloudFailure>()));
    }
    expect(account.root.toString(), '$_base/');
    expect(account.resolve('目录/片名 #100%.mp4').pathSegments, ['dav', '目录', '片名 #100%.mp4']);
    expect(account.resolve('a.mp4').userInfo, isEmpty);
    expect(() => account.resolve('../a.mp4'), throwsA(isA<CloudFailure>()));
    const xml = '''
<D:multistatus xmlns:D="DAV:">
<D:response><D:href>/dav/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
<D:response><D:href>https://cloud.example/dav/A%20%26%20B</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
<D:response><D:href>/dav/%E6%98%A5.MP4</D:href><D:propstat><D:prop><D:resourcetype/><D:getetag>a&amp;b</D:getetag></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
</D:multistatus>''';
    final entries = WebDav.parseDirectory(account.root, '', xml);
    expect(entries.map((entry) => entry.path), ['A & B/', '春.MP4']);
    expect(entries.last.etag, 'a&b');
    for (final href in ['https://other.example/dav/X.mp4', '/another/X.mp4', '/dav/a%2Fb.mp4', '/dav/X.mp4?secret=1']) {
      expect(
        () => WebDav.parseDirectory(account.root, '', xml.replaceFirst('/dav/%E6%98%A5.MP4', href)),
        throwsA(isA<CloudFailure>()),
      );
    }
    for (final malformed in [
      xml.substring(0, 300),
      xml.replaceFirst('200 OK', '403 Denied'),
      '<multistatus xmlns="DAV:"/>',
    ]) {
      expect(() => WebDav.parseDirectory(account.root, '', malformed), throwsA(isA<CloudFailure>()));
    }
  });

  test('Loopback DAV checks Depth, Basic auth, byte ranges and refuses redirects', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final paths = <String>[];
    final subscription = server.listen((request) async {
      final response = request.response;
      paths.add(request.uri.pathSegments.last);
      expect(request.headers.value('Authorization'), account.headers['authorization']);
      if (request.method == 'PROPFIND') {
        expect(request.headers.value('Depth'), '1');
        expect(await utf8.decoder.bind(request).join(), contains('d:resourcetype'));
        response.statusCode = 207;
        response.write('''
<multistatus xmlns="DAV:">
<response><href>/dav/</href><propstat><prop><resourcetype><collection/></resourcetype></prop><status>HTTP/1.1 200 OK</status></propstat></response>
<response><href>/dav/file.mp4</href><propstat><prop><resourcetype/></prop><status>HTTP/1.1 200 OK</status></propstat></response>
</multistatus>''');
      } else {
        expect(request.method, 'GET');
        expect(request.headers.value('Range'), 'bytes=0-0');
        response.statusCode = int.parse(paths.last);
        if (response.statusCode == 302) response.headers.set('Location', '/dav/unexpected');
        if (response.statusCode == 206) response.headers.set('Content-Range', 'bytes 0-0/4096');
        response.add([0]);
      }
      await response.close();
    });
    try {
      await HttpOverrides.runWithHttpOverrides(() async {
        final dav = WebDav(account);
        try {
          expect((await dav.list('')).single.path, 'file.mp4');
          await dav.check('206');
          for (final status in ['401', '403', '302', '200']) {
            await expectLater(dav.check(status), throwsA(isA<CloudFailure>()));
          }
          expect(paths, ['', '206', '401', '403', '302', '200']);
        } finally {
          dav.close();
        }
      }, _Loopback(server.port));
    } finally {
      await server.close(force: true);
      await subscription.cancel();
    }
  });

  test('Scoped favorites, completed media, partial scans and refresh with changed etag', () async {
    final lib = CloudLibrary(account, _items);
    lib.favorites.add(_film.path);
    lib.record(_film, const Duration(minutes: 32), const Duration(minutes: 90));
    lib.record(_other, const Duration(minutes: 90), const Duration(minutes: 90));
    await lib.save();
    expect(vault.keys, ['living.cloud.webdav.v1']);
    await expectLater(scanCloud(_Remote()..offline = true), throwsA(isA<CloudFailure>()));
    final restored = (await CloudLibrary.read())!;
    expect(restored.search('春').length, 2);
    expect(restored.folder('a/').single.path, _film.path);
    expect(restored.saved.single.path, _film.path);
    expect(restored.position(_film), const Duration(minutes: 32));
    expect(restored.position(_other), Duration.zero);
    expect(restored.subtitle(_film), account.resolve('a/春.srt').toString());
    expect(restored.subtitle(_other), isNull);
    final changed = restored.refreshed(account, [const CloudEntry('a/春.mp4', etag: 'new'), _other]);
    expect(changed.saved, isEmpty);
    expect(changed.position(_film), Duration.zero);
    for (final identity in [account.at('a/'), CloudAccount(_base, 'other', 'example')]) {
      final next = restored.refreshed(identity, _items);
      expect(next.history, isEmpty);
      expect(next.favorites, isEmpty);
    }
    expect(
      restored.refreshed(CloudAccount(_base, 'test', 'newPassword'), _items).position(_film),
      const Duration(minutes: 32),
    );
    await CloudLibrary.disconnect();
    expect(await CloudLibrary.read(), isNull);
  });

  testWidgets(
    'Cached directory opens offline, then passes the exact resume point and protected subtitle to ClipPlayer',
    (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      const player = MethodChannel('com.ghosten.player/player');
      // Inspect the route contract without creating any native player or remote network connection.
      messenger.setMockMethodCallHandler(player, (call) async {
        if (call.method == 'init') throw PlatformException(code: 'unavailable');
        return call.method == 'canPip' ? false : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(player, null));
      final lib = CloudLibrary(account, _items);
      const start = Duration(minutes: 32);
      const total = Duration(minutes: 90);
      lib.record(_film, start, total);
      await lib.save();
      final remote = _Remote()..authorized = true;
      await tester.pumpWidget(MaterialApp(home: CloudPage(open: (_) => remote)));
      await tester.pumpAndSettle();
      // Leave the new poster wall and verify the original file browser flow.
      for (final key in [_left, ...List.filled(6, _down), _right]) {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(_ok);
        await tester.pumpAndSettle();
      }
      final clip = tester.widget<ClipPlayer>(find.byType(ClipPlayer));
      expect(clip.asset, account.resolve(_film.path).toString());
      expect(clip.headers, account.headers);
      expect(clip.subtitleUrl, account.resolve('a/春.srt').toString());
      expect(clip.start, start);
      const next = Duration(minutes: 37);
      clip.onProgress(next, total);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect((await CloudLibrary.read())!.position(_film), next);
      expect(find.text('继续播放'), findsOneWidget);
      expect(find.text('0:37:00'), findsOneWidget);
    },
  );

  testWidgets('Remote setup, folder selection, paging, search, favorites, expired access and local cleanup', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final remote = _Remote();
    Future<void> press(LogicalKeyboardKey key, [int repeat = 1]) async {
      for (var i = 0; i < repeat; i++) {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }
    }

    Future<void> input(String value, {bool secret = false}) async {
      await press(_ok);
      expect(tester.widget<TextField>(find.byType(TextField)).obscureText, secret);
      await tester.enterText(find.byType(TextField), value);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(MaterialApp(home: CloudPage(open: (_) => remote)));
    await tester.pumpAndSettle();
    expect(find.text('连接网盘'), findsOneWidget);
    await input(_base);
    await input('test');
    await input('example', secret: true);
    expect(find.text('example'), findsNothing);
    await press(_ok);
    await press(_down);
    await press(_ok);
    expect(find.text('/a/'), findsOneWidget);
    await back();
    await press(_ok);
    await press(_ok);
    expect((await CloudLibrary.read())!.account.root, account.at('a/').root);
    await press(_left);
    await press(_down, 6);
    await press(_right);
    await press(_right);
    expect(find.text('Music 7.mp3'), findsOneWidget);
    await press(_left, 2);
    await press(_down, 3);
    await input('春');
    expect(find.text('春.mp4'), findsNWidgets(2));
    await press(_ok);
    await press(_down);
    await press(_ok);
    expect(find.text('取消收藏'), findsOneWidget);
    await press(LogicalKeyboardKey.arrowUp);
    await press(_ok);
    expect(remote.checked, _film.path);
    expect(find.text('授权已过期'), findsOneWidget);
    await back();
    await back();
    await press(_down);
    remote.offline = true;
    await press(_ok);
    expect(find.text('无法连接网盘'), findsOneWidget);
    expect((await CloudLibrary.read())!.saved.single.path, _film.path);
    remote.offline = false;
    remote.pending = Completer<List<CloudEntry>>();
    await press(_ok);
    await back();
    remote.pending!.complete([]);
    await tester.pumpAndSettle();
    remote.pending = null;
    expect((await CloudLibrary.read())!.saved.single.path, _film.path);
    await press(_down);
    await press(_ok);
    expect(find.text('更新应用密码'), findsOneWidget);
    await input('new', secret: true);
    expect((await CloudLibrary.read())!.account.password, 'new');
    expect((await CloudLibrary.read())!.saved.single.path, _film.path);
    await press(_left);
    await press(_down, 11);
    await press(_ok);
    await press(_down);
    await press(_ok);
    expect(find.text('确认清除并断开'), findsOneWidget);
    await press(_down);
    await press(_ok);
    expect(vault, isEmpty);
    expect(find.text('连接网盘'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
