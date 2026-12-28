import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/phone_input.dart';

void main() {
  test('Only private IPv4 addresses qualify as a home interface', () {
    for (final ip in ['10.0.0.1', '192.168.0.100', '172.16.0.1', '172.31.255.254']) {
      expect(isHomeAddress(InternetAddress(ip)), isTrue);
    }
    for (final ip in ['0.0.0.0', '127.0.0.1', '8.8.8.8', '172.32.0.1', '::1', '169.254.0.1']) {
      expect(isHomeAddress(InternetAddress(ip)), isFalse);
    }
  });

  test('One-time form rejects other paths, origins, sizes and additional fields and never echoes text', () async {
    final server = await PhonePairing.loopback();
    addTearDown(server.close);
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));
    final url = server.address;
    expect(url.path, matches(RegExp(r'^/[a-zA-Z0-9_-]{32}$')));
    Future<(int, String)> send(Uri url, {String? body, String? origin}) async {
      final request = await client.openUrl(body == null ? 'GET' : 'POST', url);
      if (body != null) {
        final bytes = utf8.encode(body);
        request.headers.contentType = ContentType('application', 'x-www-form-urlencoded');
        request.headers.set('origin', origin ?? url.origin);
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      final response = await request.close();
      return (response.statusCode, await utf8.decoder.bind(response).join());
    }

    expect((await send(url.resolve('/'))).$1, 404);
    expect((await send(url.replace(query: 'token=1'))).$1, 404);
    expect((await send(url)).$2, contains('发送到电视'));
    expect((await send(url, body: 'text=abc', origin: 'http://example.org')).$1, 403);
    expect((await send(url, body: 'text=one&text=two')).$1, 400);
    expect((await send(url, body: 'text=${'a' * 10001}')).$1, 400);
    const text = '中文 XTE & 中国+电影\n[00:09]测试';
    final response = await send(url, body: 'text=${Uri.encodeQueryComponent(text)}');
    expect(response.$1, 200);
    expect(response.$2, isNot(contains('XTE')));
    expect(await server.result, text);
    await expectLater(send(url), throwsA(isA<SocketException>()));
  });

  test('Closing the dialog invalidates the pairing and a new session has a different token', () async {
    final first = await PhonePairing.loopback();
    first.close();
    expect(await first.result, isNull);
    final second = await PhonePairing.loopback();
    addTearDown(second.close);
    expect(second.address.path, isNot(first.address.path));
  });
}
