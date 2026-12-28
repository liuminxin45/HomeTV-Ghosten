import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'activity.dart';
import 'art.dart';
import 'motion.dart';

Future<String?> phoneInput(BuildContext context, {String title = '手机输入'}) =>
    showDialog<String>(context: context, builder: (_) => _PhoneDialog(title));

bool isHomeAddress(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  final b = address.rawAddress;
  return b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] <= 31) || (b[0] == 192 && b[1] == 168);
}

/// Bind only to a physical Wi-Fi/Ethernet interface, never a VPN or wildcard.
Future<HttpServer> bindHomeInterface() async {
  final adapters = await NetworkInterface.list(type: InternetAddressType.IPv4);
  for (final network in adapters) {
    if (!RegExp(r'^(wlan|eth|en)\d+$').hasMatch(network.name)) continue;
    for (final ip in network.addresses.where(isHomeAddress)) {
      try {
        return await HttpServer.bind(ip, 0, backlog: 4);
      } on SocketException {
        // A disconnected adapter can remain visible while switching networks.
      }
    }
  }
  throw const SocketException('Home network unavailable');
}

/// A short-lived, write-only form. No account access or shared app routes.
class PhonePairing {
  PhonePairing._(this._server) {
    final random = Random.secure();
    final token = base64Url.encode(List<int>.generate(24, (_) => random.nextInt(256)));
    address = Uri.http('${_server.address.address}:${_server.port}', '/$token');
    _timer = Timer(const Duration(seconds: 120), close);
    _server.idleTimeout = const Duration(seconds: 5);
    _server.listen(_handle, onError: (Object _) => close());
  }

  final HttpServer _server;
  final _result = Completer<String?>();
  late final Timer _timer;
  late final Uri address;
  bool _claimed = false;
  Future<String?> get result => _result.future;

  static Future<PhonePairing> open() async => PhonePairing._(await bindHomeInterface());

  @visibleForTesting
  static Future<PhonePairing> loopback() async =>
      PhonePairing._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  void close([String? value]) {
    if (_result.isCompleted) return;
    _timer.cancel();
    _result.complete(value);
    unawaited(_server.close(force: true));
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    String? accepted;
    try {
      response.persistentConnection = false;
      response.headers
        ..contentType = ContentType.html
        ..set('Cache-Control', 'no-store')
        ..set('Referrer-Policy', 'strict-origin')
        ..set(
          'Content-Security-Policy',
          "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'",
        );
      final remote = request.connectionInfo?.remoteAddress;
      if (remote == null ||
          !(isHomeAddress(remote) || (_server.address.isLoopback && remote.isLoopback)) ||
          _claimed ||
          _result.isCompleted ||
          request.headers.value('host') != address.authority ||
          request.uri.toString() != address.path) {
        response.statusCode = 404;
        return;
      }
      if (request.method == 'GET') {
        response.write(_form);
        return;
      }
      if (request.method != 'POST' ||
          request.headers.value('origin') != address.origin ||
          request.headers.contentType?.mimeType != 'application/x-www-form-urlencoded') {
        response.statusCode = 403;
        return;
      }
      // A four-byte scalar uses at most 12 bytes in a percent-encoded form.
      if (request.contentLength <= 5 || request.contentLength > 120005) {
        response.statusCode = 413;
        return;
      }
      final body = await utf8.decoder.bind(request).join().timeout(const Duration(seconds: 5));
      if (!body.startsWith('text=') || body.contains('&')) {
        response.statusCode = 400;
        return;
      }
      final value = Uri.decodeQueryComponent(body.substring(5)).trim();
      if (value.isEmpty || value.runes.length > 10000 || value.contains('\u0000')) {
        response.statusCode = 400;
        response.write('请填写 1 至 10000 字，返回后重试。');
        return;
      }
      // A second POST may have reached this point while the first body was read.
      if (_claimed || _result.isCompleted) {
        response.statusCode = 410;
        return;
      }
      _claimed = true;
      accepted = value;
      response.write('已发送到电视，可以关闭此页。');
    } on Object {
      response.statusCode = 400;
    } finally {
      try {
        await response.close().timeout(const Duration(seconds: 1));
      } on Exception {
        // The phone may have already left the page.
      }
      if (accepted != null) close(accepted);
    }
  }
}

const _form = '''
<!doctype html>
<html lang="zh-CN"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>手机输入</title>
<style>
body{margin:9vh auto;max-width:30rem;padding:0 7%;font:17px system-ui;color:white;background:#10151d}
p{line-height:1.7;color:#c2c7cf}textarea,button{box-sizing:border-box;border:0;border-radius:14px;width:100%;padding:16px;font:inherit}
textarea{background:#252e39;color:white;margin:14px 0 22px}button{background:white;color:#10151d;font-weight:600}
</style>
<h1>发送到电视</h1>
<p>仅限可信的家庭 Wi-Fi。内容以明文传输，请勿输入账号、密码或其他敏感信息。</p>
<form method="post" autocomplete="off">
<textarea name="text" rows="6" maxlength="10000" required autofocus spellcheck="false" placeholder="在这里输入或粘贴文本"></textarea>
<button>发送到电视</button>
</form></html>''';

class _PhoneDialog extends StatefulWidget {
  const _PhoneDialog(this.title);
  final String title;

  @override
  State<_PhoneDialog> createState() => _PhoneDialogState();
}

class _PhoneDialogState extends State<_PhoneDialog> with WidgetsBindingObserver {
  PhonePairing? _session;
  bool _closed = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      final session = await PhonePairing.open();
      if (!mounted || _closed) {
        session.close();
        return;
      }
      setState(() => _session = session);
      final value = await session.result;
      if (!mounted || _closed) return;
      if (value == null) {
        setState(() => _notice = '二维码已失效，请返回后重新打开');
      } else if (ModalRoute.of(context)?.isCurrent ?? false) {
        Navigator.pop(context, value);
      }
    } on Object {
      if (mounted && !_closed) setState(() => _notice = '请检查电视的家庭网络连接，或改用遥控器输入');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _stop();
      if (mounted) setState(() => _notice = '二维码已失效，请返回后重新打开');
    }
  }

  void _stop() {
    _closed = true;
    _session?.close();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope<String>(
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) _stop();
    },
    child: Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: SizedBox(
        width: 428,
        child: TvGlass(
          tint: const Color(0xed171b25),
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.title, style: type(21, bold: true), textAlign: TextAlign.center),
              const SizedBox(height: 18),
              if (_notice case final notice?)
                Text(notice, style: type(15), textAlign: TextAlign.center)
              else if (_session case final session?) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: QrImageView(
                    data: session.address.toString(),
                    backgroundColor: Colors.white,
                    size: 194,
                    padding: const EdgeInsets.all(16),
                  ),
                ),
                const SizedBox(height: 15),
                Text(
                  '连接同一家庭 Wi-Fi，二维码两分钟内有效，仅限一次。\n明文传输，请勿输入账号、密码等敏感信息。',
                  style: type(13, color: muted).copyWith(height: 1.6),
                  textAlign: TextAlign.center,
                ),
              ] else
                const TvActivity(label: '正在准备二维码'),
              const SizedBox(height: 16),
              TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(98, 36),
                  backgroundColor: Colors.white,
                  foregroundColor: ink,
                  shape: const StadiumBorder(),
                  textStyle: type(15, bold: true),
                ),
                autofocus: true,
                onPressed: () => Navigator.pop(context),
                child: const Text('返回'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
