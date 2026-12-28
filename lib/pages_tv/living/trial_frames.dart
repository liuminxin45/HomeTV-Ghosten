import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:math' as math;
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/widgets.dart';

import 'trial.dart';

/// IDs are persisted. Append only. Never store a title, route name, or key.
enum TrialScene { home, library, live, music, mine, search, settings, detail, player, panel, voice, video }

// Keep key windows alive across the release engine's deferred callback batches.
// Count only intervals inside a single motion. Static screens are not 0 fps.
class InteractionWindow {
  InteractionWindow(this.start, this.scene, {this.diagnostic = false}) : lastInput = start;
  final int start;
  int lastInput;
  int inputs = 1;
  TrialScene scene;
  final bool diagnostic;
  final _build = <int>[], _raster = <int>[];
  int _first = 0, _previous = 0, _input = 0, _maxGap = 0, _over = 0, _long = 0, _slowBuild = 0, _slowRaster = 0;
  int get until => lastInput + 360000;
  bool accepts(int t) => t >= start && t <= until;
  void sample(int vsync, int build, int raster, int end) {
    if (!accepts(vsync) || vsync <= _previous || build < 0 || raster < 0 || end < vsync || _build.length >= 512) return;
    if (_build.isEmpty) {
      _first = vsync;
      _input = end - start;
    } else {
      final gap = vsync - _previous;
      if (gap > 16670) _over++;
      if (gap > 33334) _long++;
      _maxGap = math.max(_maxGap, gap);
    }
    _previous = vsync;
    if (build > 16670) _slowBuild++;
    if (raster > 16670) _slowRaster++;
    _build.add(build);
    _raster.add(raster);
  }

  int _p95(List<int> values) {
    if (values.isEmpty) return 0;
    values.sort();
    return values[(values.length * .95).ceil() - 1];
  }

  void emit({bool partial = false}) {
    final frames = _build.length;
    final intervals = math.max(0, frames - 1);
    final duration = _previous - _first;
    Trial.event(
      'ui',
      frames == 0 ? 'no_frames' : 'interaction',
      status:
          frames == 0
              ? 'skip'
              : _long > 0 || _slowBuild > 0 || _slowRaster > 0
              ? 'warn'
              : 'ok',
      ms: duration ~/ 1000,
      metrics: {
        'scene': scene.index,
        'inputs': inputs,
        'frames': frames,
        'intervals': intervals,
        'partial': partial ? 1 : 0,
        'diagnostic': diagnostic ? 1 : 0,
        if (frames > 0) 'input_us': _input,
        if (duration > 0) 'fps': (intervals * 100000000 / duration).round() / 100,
        'build_p95_us': _p95(_build),
        'raster_p95_us': _p95(_raster),
        'max_gap_us': _maxGap,
        'over_budget': _over,
        'over_33ms': _long,
        'slow_build': _slowBuild,
        'slow_raster': _slowRaster,
      },
    );
  }
}

class TrialFrames with WidgetsBindingObserver {
  static final _instance = TrialFrames();
  static bool _on = false;
  static TrialScene scene = TrialScene.home;
  static final _pending = <InteractionWindow>[];
  static Timer? _timer;
  static final _art = <int>[];
  static int _artStart = 0;
  static bool get active => _on;

  static void bind() {
    if (_on || !Trial.enabled) return;
    _on = true;
    WidgetsBinding.instance.addObserver(_instance);
    WidgetsBinding.instance.addTimingsCallback(_receive);
  }

  static void input({bool diagnostic = false}) {
    if (!_on) return;
    final now = Timeline.now;
    final last = _pending.lastOrNull;
    if (last != null &&
        last.diagnostic == diagnostic &&
        last.scene == scene &&
        now - last.lastInput < 300000 &&
        now - last.start < 3000000) {
      last.lastInput = now;
      last.inputs++;
    } else {
      if (_pending.length >= 32) _pending.removeAt(0).emit(partial: true);
      _pending.add(InteractionWindow(now, scene, diagnostic: diagnostic));
    }
    _arm();
  }

  static TrialScene enter(TrialScene target) {
    final previous = scene;
    if (!_on) return previous;
    scene = target;
    final last = _pending.lastOrNull;
    final now = Timeline.now;
    if (last != null && now - last.lastInput < 90000) last.scene = target;
    return previous;
  }

  static void _receive(List<FrameTiming> frames) {
    if (_pending.isEmpty) return;
    for (final timing in frames) {
      final vsync = timing.timestampInMicroseconds(FramePhase.vsyncStart);
      for (int i = _pending.length - 1; i >= 0; i--) {
        final window = _pending[i];
        if (vsync < window.start) continue;
        if (window.accepts(vsync)) {
          window.sample(
            vsync,
            timing.buildDuration.inMicroseconds,
            timing.rasterDuration.inMicroseconds,
            timing.timestampInMicroseconds(FramePhase.rasterFinish),
          );
        }
        break;
      }
    }
  }

  static void image(int start) {
    if (!_on || start == 0) return;
    final now = Timeline.now;
    if (_art.isEmpty) _artStart = now;
    if (_art.length < 256) _art.add((now - start).clamp(0, 604800000000) ~/ 1000);
    _arm();
  }

  static void _arm() {
    _timer ??= Timer(const Duration(seconds: 2), () {
      _timer = null;
      _drain();
      if (_pending.isNotEmpty || _art.isNotEmpty) _arm();
    });
  }

  static void _drain({bool force = false}) {
    final now = Timeline.now;
    while (_pending.isNotEmpty && (force || now - _pending.first.until >= 1600000)) {
      _pending.removeAt(0).emit(partial: force);
    }
    if (_art.isNotEmpty && (force || now - _artStart >= 8000000)) {
      final sum = _art.fold<int>(0, (n, t) => n + t);
      Trial.event(
        'art',
        'load',
        ms: sum ~/ _art.length,
        metrics: {'count': _art.length, 'slowest_ms': _art.reduce(math.max), 'total_ms': sum},
      );
      _art.clear();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      _timer?.cancel();
      _timer = null;
      _drain(force: true);
      unawaited(Trial.flush());
    }
  }
}
