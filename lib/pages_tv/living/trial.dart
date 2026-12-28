import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'trial_fields.dart';

/// The only path from Dart to the device's private trial journal. No message
/// or Object/error parameter by design. Never synchronously access storage.
abstract final class Trial {
  static const _channel = MethodChannel('living/trial');
  static const enabled = bool.fromEnvironment('LIVING_TRIAL', defaultValue: true);
  static const limit = 256;
  static const _maxMs = 604800000;
  static final _random = Random.secure();
  static final _tracePattern = RegExp(r'^[a-f0-9]{16}$');
  static final _queue = ListQueue<Map<String, dynamic>>(limit);
  static Timer? _timer;
  static bool _bound = false, _flushing = false;
  static int _lost = 0;
  @visibleForTesting
  static void Function(Map<String, dynamic> row)? testSink;

  static void bind() {
    if (!enabled || _bound) return;
    _bound = true;
  }

  static String trace() => List.generate(4, (_) => _random.nextInt(65536).toRadixString(16).padLeft(4, '0')).join();

  static bool validTrace(String? value) => value != null && value.length == 16 && _tracePattern.hasMatch(value);

  static TrialSpan start(String module, String event, {String? trace}) =>
      TrialSpan._(module, event, validTrace(trace) ? trace! : Trial.trace());

  static String failure(Object error) => error is TimeoutException ? 'timeout' : 'error';

  static void event(
    String module,
    String event, {
    String status = 'ok',
    int? ms,
    Map<String, num>? metrics,
    String? trace,
  }) {
    if (!enabled || !_bound && testSink == null) return;
    if (TrialFields.events[module]?.contains(event) != true ||
        !TrialFields.statuses.contains(status) ||
        trace != null && !validTrace(trace) ||
        ms != null && (ms < 0 || ms > _maxMs) ||
        metrics != null &&
            (metrics.length > 24 ||
                metrics.entries.any(
                  (p) => !TrialFields.metrics.contains(p.key) || !p.value.isFinite || p.value < 0 || p.value > 1e12,
                ))) {
      _lost++;
      return;
    }
    final row = <String, dynamic>{
      'ts': DateTime.now().millisecondsSinceEpoch,
      'module': module,
      'event': event,
      'status': status,
      if (ms != null) 'ms': ms,
      if (trace != null) 'trace': trace,
      if (metrics != null && metrics.isNotEmpty) 'metrics': Map<String, num>.of(metrics),
    };
    final sink = testSink;
    if (sink != null) {
      sink(row);
      return;
    }
    if (_queue.length >= limit) {
      _lost++;
      if (status != 'error' && status != 'timeout') return;
      _queue.removeFirst();
    }
    _queue.add(row);
    if (_queue.length >= 32 || status == 'error' || status == 'timeout') {
      unawaited(flush());
    } else {
      _timer ??= Timer(const Duration(seconds: 2), () => unawaited(flush()));
    }
  }

  static Future<void> flush() async {
    if (!_bound || _flushing) return;
    _timer?.cancel();
    _timer = null;
    if (_queue.isEmpty && _lost == 0) return;
    _flushing = true;
    try {
      while (_queue.isNotEmpty || _lost > 0) {
        final dropped = _lost;
        _lost = 0;
        final batch = <Map<String, dynamic>>[];
        if (dropped > 0) {
          batch.add({
            'ts': DateTime.now().millisecondsSinceEpoch,
            'module': 'log',
            'event': 'dropped',
            'status': 'warn',
            'metrics': {'count': dropped.clamp(1, 1000000000000)},
          });
        }
        while (_queue.isNotEmpty && batch.length < 32) {
          batch.add(_queue.removeFirst());
        }
        try {
          await _channel.invokeMethod<void>('batch', batch).timeout(const Duration(seconds: 3));
        } on Object {
          _lost += dropped + batch.length - (dropped > 0 ? 1 : 0);
          break;
        }
      }
    } finally {
      _flushing = false;
    }
  }

  @visibleForTesting
  static void reset() {
    _timer?.cancel();
    _timer = null;
    _bound = false;
    _lost = 0;
    testSink = null;
    _queue.clear();
  }
}

final class TrialSpan {
  TrialSpan._(this.module, this.name, this.trace);
  final String module, name, trace;
  final _clock = Stopwatch()..start();
  void end({String status = 'ok', Map<String, num>? metrics}) {
    if (!_clock.isRunning) return;
    _clock.stop();
    Trial.event(
      module,
      name,
      status: status,
      ms: _clock.elapsedMilliseconds.clamp(0, Trial._maxMs),
      metrics: metrics,
      trace: trace,
    );
  }
}
