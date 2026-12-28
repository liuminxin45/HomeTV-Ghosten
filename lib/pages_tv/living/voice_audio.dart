import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data' show Endian;

import 'package:flutter/services.dart';

/// One foreground microphone and speaker. Session identifiers keep late
/// callbacks and queued audio out of a newly opened search.
class VoiceAudio {
  static const _channel = MethodChannel('living/voice');
  static int _nextId = 0;
  static VoiceAudio? _owner;
  final _frames = StreamController<Uint8List>.broadcast();
  int? _id;
  bool _aec = false;
  bool _disposed = false;

  /// 640-byte, 20 ms frames of signed little-endian 16 kHz mono PCM.
  /// Subscribe before calling [start]. Handle platform errors on this stream
  /// as well as the initial permission/availability error from [start].
  Stream<Uint8List> get frames => _frames.stream;

  /// Android reports the session's echo canceler as enabled. Otherwise the
  /// native side substitutes silence while the speaker is active.
  bool get aec => _aec;

  static double level(Uint8List pcm) {
    final samples = pcm.length ~/ 2;
    if (samples == 0) return 0;
    final bytes = ByteData.sublistView(pcm);
    var squares = 0.0;
    for (var i = 0; i < samples; i++) {
      final sample = bytes.getInt16(i * 2, Endian.little);
      squares += sample * sample;
    }
    final rms = math.sqrt(squares / samples);
    // Quiet-room floor and ordinary speaking levels on the built-in mic.
    return ((rms - 48) / 3000).clamp(0.0, 1.0);
  }

  Future<void> start() async {
    if (_disposed) throw StateError('VoiceAudio was disposed');
    if (_owner != null) throw PlatformException(code: 'busy');
    final id = ++_nextId;
    _owner = this;
    _id = id;
    _channel.setMethodCallHandler(_handleCall);
    try {
      final active = await _channel.invokeMethod<bool>('start', {'id': id});
      if (_id != id) throw PlatformException(code: 'canceled');
      _aec = active ?? false;
    } catch (_) {
      if (_id == id) _detach();
      rethrow;
    }
  }

  Future<void> _handleCall(MethodCall call) async {
    final args = call.arguments;
    if (_id == null || args is! List || args.length != 2 || args[0] != _id) {
      return;
    }
    final payload = args[1];
    if (call.method == 'frame' && payload is Uint8List && payload.length == 640) {
      _frames.add(payload);
    } else if (call.method == 'error' && payload is String) {
      _detach();
      _frames.addError(PlatformException(code: payload));
    }
  }

  /// Enqueue signed little-endian 24 kHz mono PCM without waiting for output.
  Future<void> play(Uint8List pcm) async {
    final id = _id;
    if (id == null || pcm.isEmpty) return;
    if (pcm.length.isOdd) throw ArgumentError('Expected complete PCM16 samples');
    await _channel.invokeMethod<void>('play', {'id': id, 'pcm': pcm});
  }

  /// Resolves once playback reaches the submitted frames, or upon interruption.
  Future<void> drain() => _command('drain');

  /// Discard buffered output. Recording continues.
  Future<void> interrupt() => _command('interrupt');

  Future<void> _command(String name) async {
    final id = _id;
    if (id != null) await _channel.invokeMethod<void>(name, {'id': id});
  }

  void _detach() {
    _id = null;
    _aec = false;
    if (_owner == this) {
      _channel.setMethodCallHandler(null);
      _owner = null;
    }
  }

  Future<void> stop() async {
    final id = _id;
    if (id == null) return;
    _detach();
    await _channel.invokeMethod<void>('stop', {'id': id});
  }

  Future<void> dispose() async {
    _disposed = true;
    try {
      await stop();
    } finally {
      await _frames.close();
    }
  }
}
