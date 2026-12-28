import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'music_pad_page.dart';
import 'phone_input.dart' show bindHomeInterface, isHomeAddress;
import 'trial.dart';

/// One trusted home LAN, one WebSocket, one foreground native dialog.
/// No input strings, screen contents, account state, or generic key commands.
class MusicPadServer {
  MusicPadServer._(this._server, this._confirm, this._deliver, this._ended, Duration lifetime) {
    final secret = base64Url.encode(List.generate(24, (_) => _random.nextInt(256)));
    _protocol = 'touch-$secret';
    address = Uri.http('$host:$port', '/pad').replace(fragment: secret);
    _limit = Timer(lifetime, close);
    _server.idleTimeout = const Duration(seconds: 4);
    _server.listen(_handle, onError: (Object _) => close());
  }

  final HttpServer _server;
  final Future<bool> Function(int) _confirm;
  final Future<bool> Function(String, int, int) _deliver;
  final VoidCallback _ended;
  final _random = Random.secure();
  late final String _protocol;
  late final Uri address;
  late final Timer _limit;
  WebSocket? _socket;
  bool _claimed = false, _closed = false, _accepted = false;
  String get host => _server.address.address;
  int get port => _server.port;
  final _window = Stopwatch()..start();
  int _messages = 0, _pending = 0;
  static final _delta = RegExp(r'^m,(-?[0-9]{1,3}),(-?[0-9]{1,3})$');
  static const _buttons = {'tap', 'drag', 'release', 'cancel', 'keys'};

  @visibleForTesting
  static Future<MusicPadServer> local({
    required Future<bool> Function(int) confirm,
    required Future<bool> Function(String, int, int) deliver,
    required VoidCallback ended,
    Duration lifetime = const Duration(seconds: 30),
  }) async =>
      MusicPadServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0), confirm, deliver, ended, lifetime);

  Future<void> _handle(HttpRequest req) async {
    final response = req.response;
    var upgraded = false;
    try {
      response.headers
        ..set('Cache-Control', 'no-store')
        ..set('X-Content-Type-Options', 'nosniff')
        ..set('Referrer-Policy', 'no-referrer')
        ..set('X-Frame-Options', 'DENY')
        ..set(
          'Content-Security-Policy',
          "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src ws://$host:$port; "
              "frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
        );
      final peer = req.connectionInfo?.remoteAddress;
      if (_closed ||
          _claimed ||
          req.method != 'GET' ||
          req.headers.value('host') != address.authority ||
          peer == null ||
          !(_server.address.isLoopback ? peer.isLoopback : isHomeAddress(peer)) ||
          req.contentLength > 0 ||
          req.headers[HttpHeaders.transferEncodingHeader] != null) {
        response.statusCode = 404;
        return;
      }
      if (req.uri.toString() == '/pad') {
        response.persistentConnection = false;
        response.headers.contentType = ContentType.html;
        response.write(musicPadPage);
        return;
      }
      if (req.uri.toString() != '/gesture' ||
          !WebSocketTransformer.isUpgradeRequest(req) ||
          req.headers.value('origin') != address.origin ||
          req.headers.value('sec-websocket-protocol') != _protocol) {
        response.statusCode = 403;
        return;
      }
      _claimed = true;
      upgraded = true;
      final ws = await WebSocketTransformer.upgrade(
        req,
        protocolSelector: (_) => _protocol,
        compression: CompressionOptions.compressionOff,
      );
      if (_closed) {
        await ws.close();
        return;
      }
      _socket = ws;
      ws.pingInterval = const Duration(seconds: 6);
      ws.listen(_message, onDone: close, onError: (Object _) => close(), cancelOnError: true);
      // The code only identifies the phone requesting control. The remote's
      // physical OK is required before accepting even one pointer event.
      final code = 1000 + _random.nextInt(9000);
      ws.add('pair:$code');
      if (!await _confirm(code).timeout(const Duration(seconds: 40)) || _closed) return close();
      _accepted = true;
      ws.add('ready');
    } on Object {
      if (upgraded) close();
    } finally {
      if (!upgraded) {
        try {
          await response.close().timeout(const Duration(seconds: 2));
        } on Object {
          // A QR scanner's anonymous preview may disappear without pairing.
        }
      }
    }
  }

  void _message(dynamic data) {
    if (_closed) return;
    if (!_accepted || data is! String || data.length > 16 || _pending >= 8) return close();
    if (_window.elapsedMilliseconds >= 1000) {
      _messages = 0;
      _window.reset();
    }
    if (++_messages > 100) return close();
    final move = _delta.firstMatch(data);
    if (move == null && !_buttons.contains(data)) return close();
    final dx = move == null ? 0 : int.parse(move[1]!);
    final dy = move == null ? 0 : int.parse(move[2]!);
    if (dx.abs() > 250 || dy.abs() > 250) return close();
    _pending++;
    unawaited(_dispatch(move == null ? data : 'move', dx, dy));
  }

  Future<void> _dispatch(String op, int dx, int dy) async {
    try {
      if (!await _deliver(op, dx, dy).timeout(const Duration(seconds: 1))) close();
    } on Object {
      close();
    } finally {
      _pending--;
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _limit.cancel();
    unawaited(_socket?.close(WebSocketStatus.normalClosure).catchError((Object _) {}));
    unawaited(_server.close(force: true));
    _ended();
  }
}

/// This channel is separate from the website grant channel. The native side
/// accepts only the current visit and never sends web content to the phone.
class MusicPad {
  MusicPad(this._visit);
  final int _visit;
  static const _channel = MethodChannel('living/music-pad');
  MusicPadServer? _server;
  bool _closed = false;
  static MusicPad? _owner;

  Future<bool> _call(String op, [List<Object> fields = const []]) async {
    try {
      return await _channel.invokeMethod<bool>(op, [_visit, ...fields]) ?? false;
    } on Object {
      return false;
    }
  }

  Future<void> open() async {
    if (_closed || _owner != null) return;
    _owner = this;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'ended' && call.arguments == _visit) close();
    });
    try {
      final listener = await bindHomeInterface();
      if (_closed) {
        await listener.close(force: true);
        return;
      }
      final server =
          _server = MusicPadServer._(
            listener,
            (code) async {
              final accepted = await _call('confirm', [code]);
              if (!_closed && accepted) Trial.event('music', 'auth', metrics: const {'scene': 27});
              return !_closed && accepted;
            },
            (op, x, y) => _call(op, [x, y]),
            close,
            const Duration(seconds: 300),
          );
      // Only a one-use controller QR bitmap crosses the native channel.
      final qr = QrImage(QrCode.fromData(data: server.address.toString(), errorCorrectLevel: QrErrorCorrectLevel.M));
      final side = qr.moduleCount;
      final bits = Uint8List(side * side);
      for (int y = 0; y < side; y++) {
        for (int x = 0; x < side; x++) {
          if (qr.isDark(y, x)) bits[y * side + x] = 1;
        }
      }
      if (_closed || !await _call('show', [side, bits]).timeout(const Duration(seconds: 4)) || _closed) return close();
      Trial.event('music', 'auth', metrics: const {'scene': 26});
    } on Object {
      if (!_closed) Trial.event('music', 'auth', status: 'warn', metrics: const {'scene': 26});
      close();
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _server?.close();
    if (identical(_owner, this)) {
      _owner = null;
      _channel.setMethodCallHandler(null);
      unawaited(_call('end'));
    }
  }
}
