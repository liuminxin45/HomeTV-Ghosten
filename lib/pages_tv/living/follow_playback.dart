import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

/// Bind a native frame to the exact local Quark route. No URI, account,
/// timestamp or file ID leaves this isolate. No evidence is inferred from seeks.
final class FollowPlayback {
  FollowPlayback._(this._key);

  static const _channel = MethodChannel('living/follow-proof');
  static final _played = <String>{};
  static int _next = 0;

  static FollowPlayback? _witness;
  final String? _key;
  bool armed = false;
  Duration? _rendered;
  Duration? get firstFrame => _rendered;

  // Public playback can report render timing but has no account/route key.
  static FollowPlayback forSession(String? route) => forRoute(route) ?? FollowPlayback._(null);
  final int _nonce = ++_next;
  bool _pending = false, _done = false;
  int _attempts = 0;

  static String digest(String route) => sha256.convert(utf8.encode(route)).toString();
  static bool confirmed(String key) => _played.contains(key);
  static FollowPlayback? forRoute(String? route) =>
      route != null && route.startsWith('private:q.') ? FollowPlayback._(digest(route)) : null;

  Future<bool> _call(String method) async {
    try {
      return await _channel.invokeMethod<bool>(method, _nonce).timeout(const Duration(milliseconds: 350)) ?? false;
    } on Object {
      return false;
    }
  }

  Future<void> arm() async {
    if (_done) return;
    _witness = this;
    _channel.setMethodCallHandler((call) async {
      if (_done || _rendered != null || call.method != 'rendered' || !identical(this, _witness)) return;
      if (call.arguments case [final int nonce, final int ms]) {
        if (nonce == _nonce && ms >= 0) _rendered = Duration(milliseconds: ms);
      }
    });
    armed = await _call('arm') && !_done && identical(this, _witness);
    if (!armed) _done = true;
  }

  Future<void> check({void Function()? onVerified}) async {
    final key = _key;
    if (_done || _pending || !armed || _attempts++ >= 12) return;
    _pending = true;
    if (await _call('check') && !_done && identical(this, _witness)) {
      _done = true;
      if (key != null) {
        _played.add(key);
        if (_played.length > 120) _played.remove(_played.first);
      }
      onVerified?.call();
    }
    _pending = false;
  }

  void close() {
    _done = true;
    if (identical(this, _witness)) {
      _witness = null;
      _channel.setMethodCallHandler(null);
    }
    unawaited(_call('stop'));
  }
}
