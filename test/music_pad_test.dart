import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/music_pad.dart';

Future<WebSocket> connect(Uri addr, {String? origin, String? token}) => WebSocket.connect(
  addr.replace(scheme: 'ws', path: '/gesture', fragment: '').removeFragment().toString(),
  headers: {'Origin': origin ?? addr.origin},
  protocols: ['touch-${token ?? addr.fragment}'],
  compression: CompressionOptions.compressionOff,
);

void main() {
  test('Local controller has no editor, referrer, public endpoint, query or cache', () async {
    final s = await MusicPadServer.local(confirm: (_) async => false, deliver: (_, _, _) async => false, ended: () {});
    addTearDown(s.close);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final a = s.address;
    final req = await client.getUrl(a.removeFragment());
    final r = await req.close();
    expect(r.statusCode, 200);
    expect(r.headers.value('cache-control'), 'no-store');
    expect(r.headers.value('referrer-policy'), 'no-referrer');
    expect(r.headers.value('content-security-policy'), contains("frame-ancestors 'none'"));
    final html = await utf8.decoder.bind(r).join();
    expect(html, contains('电视触控板'));
    expect(html, isNot(contains(a.fragment)));
    expect(html, isNot(matches(r'<input|<textarea|<form|localStorage|sessionStorage|document.cookie|fetch\(')));
    for (final path in ['/anything', '/pad?u=1', '/gesture']) {
      final res = await (await client.getUrl(a.resolve(path))).close();
      expect(res.statusCode, anyOf(403, 404));
      await res.drain<void>();
    }
    final badHost = await client.getUrl(a.removeFragment());
    badHost.headers.set('Host', 'invalid.test');
    expect((await badHost.close()).statusCode, 404);
    await expectLater(connect(a, origin: 'http://invalid.test'), throwsA(isA<WebSocketException>()));
    await expectLater(connect(a, token: 'wrong'), throwsA(isA<WebSocketException>()));
  });

  test('One socket and physical approval precede gestures. Arbitrary keys close session', () async {
    final answer = Completer<bool>();
    final events = <String>[];
    final ended = Completer<void>();
    final delivered = Completer<void>();
    final s = await MusicPadServer.local(
      confirm: (code) {
        expect(code, inInclusiveRange(1000, 9999));
        return answer.future;
      },
      deliver: (op, x, y) async {
        events.add('$op/$x/$y');
        if (events.length == 6) delivered.complete();
        return true;
      },
      ended: ended.complete,
    );
    addTearDown(s.close);
    final ws = await connect(s.address);
    final it = StreamIterator(ws);
    expect(await it.moveNext(), isTrue);
    expect(it.current, matches(r'^pair:\d{4}$'));
    await expectLater(connect(s.address), throwsA(isA<WebSocketException>()));
    expect(events, isEmpty);
    answer.complete(true);
    expect(await it.moveNext(), isTrue);
    expect(it.current, 'ready');
    ['m,3,-11', 'tap', 'keys', 'drag', 'm,44,-2', 'release'].forEach(ws.add);
    await delivered.future.timeout(const Duration(seconds: 3));
    expect(events, ['move/3/-11', 'tap/0/0', 'keys/0/0', 'drag/0/0', 'move/44/-2', 'release/0/0']);
    ws.add('enter');
    await ended.future.timeout(const Duration(seconds: 3));
    expect(events, hasLength(6));
    await it.cancel();
    await ws.close();
    await expectLater(connect(s.address), throwsA(isA<SocketException>()));
  });

  for (final mode in ['refused', 'early', 'leave', 'expiry', 'overflow', 'binary', 'lost-window']) {
    test('Controller stops safely on $mode', () async {
      final ended = Completer<void>();
      final answer = Completer<bool>();
      int actions = 0;
      final s = await MusicPadServer.local(
        confirm: (_) => answer.future,
        deliver: (_, _, _) async {
          actions++;
          return false;
        },
        ended: ended.complete,
        lifetime: Duration(milliseconds: mode == 'expiry' ? 600 : 3000),
      );
      addTearDown(s.close);
      final ws = await connect(s.address);
      final it = StreamIterator(ws);
      expect(await it.moveNext(), isTrue);
      if (mode == 'early') {
        ws.add('tap');
      } else if (mode == 'leave') {
        await ws.close();
      } else if (mode != 'expiry') {
        answer.complete(mode != 'refused');
        if (mode != 'refused') {
          expect(await it.moveNext(), isTrue);
          expect(it.current, 'ready');
          if (mode == 'binary') {
            ws.add([0, 1]);
          } else {
            ws.add(mode == 'overflow' ? 'm,500,10' : 'tap');
          }
        }
      }
      await ended.future.timeout(const Duration(seconds: 2));
      if (!answer.isCompleted) answer.complete(true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(actions, mode == 'lost-window' ? 1 : 0);
      await it.cancel();
      await ws.close();
    });
  }
}
