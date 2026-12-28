import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:math' as math;
import 'dart:ui' as ui show ImageFilter;
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'lab_input.dart';
import 'trial.dart';
import 'trial_frames.dart';

enum SearchTiming { local, remote, assist, open }

/// Direction is sampled when a new control acquires focus. No timer, ticker
/// or global rebuild is needed while the remote is resting.
abstract final class TvMotion {
  // These three independent switches keep performance comparisons on the
  // same build path, including the same focus durations and key sequences.
  static bool get depth => (_effects & 1) != 0 && const bool.fromEnvironment('TV_DEPTH', defaultValue: true);
  static bool get highlights => (_effects & 2) != 0 && const bool.fromEnvironment('TV_GLINT', defaultValue: true);
  static bool get glass => (_effects & 4) != 0 && const bool.fromEnvironment('TV_GLASS', defaultValue: true);
  static bool get dissolve => (_effects & 8) != 0;
  // DUMP-only diagnostic passes leave hit testing and selection untouched.
  static bool get holdFeature => _effects == 31;
  static bool get holdScene => _effects == 47;
  static int _effects = 15;
  static Timer? _timeout;
  static int _start = 0;

  // Flutter batches timings in release. Match by monotonic timestamps, not by
  // callback receipt. Log only phase lengths, no page, title, key or text.
  static void Function(int)? playbackBenchmark;
  static int diagnosticEpoch = 0;
  static Future<Object?> Function(String)? exploreReview;
  static void bindDiagnostics({required bool Function() allowSelect}) {
    const MethodChannel('living/perf').setMethodCallHandler((call) async {
      if (call.method == 'revoke') {
        diagnosticEpoch++;
        setEffects(-1);
      }
      if (call.method == 'exploreReview' && call.arguments is String) {
        return exploreReview?.call(call.arguments as String);
      }
      if (call.method == 'labKey' && call.arguments is int) {
        final code = call.arguments as int;
        return (code != 23 || allowSelect()) && LabInput.press(code);
      }
      if (call.method == 'playbackBenchmark' && const {63, 79, 95, 111, 127}.contains(call.arguments)) {
        diagnosticEpoch++;
        playbackBenchmark?.call(call.arguments as int);
      }
      if (call.method == 'effects' && call.arguments is int) setEffects(call.arguments as int);
    });
  }

  static void setEffects(int mask) {
    if (mask < -1 || (mask > 15 && mask != 31 && mask != 47)) return;
    if (_timeout != null) {
      WidgetsBinding.instance.removeTimingsCallback(_timings);
      _timeout!.cancel();
      _timeout = null;
    }
    _effects = mask < 0 ? 15 : mask;
    if (mask < 0) return;
    _start = Timeline.now;
    _timeout = Timer(const Duration(minutes: 8), () => setEffects(-1));
    WidgetsBinding.instance.addTimingsCallback(_timings);
    debugPrintSynchronously('TVPERF effects=$mask');
  }

  static void _timings(List<FrameTiming> frames) {
    for (final f in frames) {
      final start = f.timestampInMicroseconds(FramePhase.buildStart);
      if (start < _start) continue;
      debugPrintSynchronously(
        'TVPERF frame=$start build=${f.buildDuration.inMicroseconds} raster=${f.rasterDuration.inMicroseconds} end=${f.timestampInMicroseconds(FramePhase.rasterFinish)}',
      );
    }
  }

  /// Numeric latency only, available during an authorized QA sample.
  static void searchTiming(SearchTiming phase, int start, {String status = 'ok', int? count, String? trace}) {
    if (start != 0) {
      Trial.event(
        'search',
        phase.name,
        ms: ((Timeline.now - start) ~/ 1000).clamp(0, 604800000),
        status: status,
        trace: trace,
        metrics: count == null ? null : {'count': count},
      );
    }
    if (status != 'ok') return;
    if (_timeout == null || start == 0 || start < _start) return;
    debugPrintSynchronously('TVPERF search=${phase.index} micros=${Timeline.now - start}');
  }

  static int beginImage() => _timeout == null && !TrialFrames.active ? 0 : Timeline.now;
  static void readyImage(int start) {
    TrialFrames.image(start);
    if (_timeout != null && start >= _start && start > 0) {
      debugPrintSynchronously('TVPERF image=$start ready=${Timeline.now}');
    }
  }

  static Duration? _lastArrow;
  static final _clock = Stopwatch()..start();
  static int _fastUntil = 0;
  static bool get fast => _fastUntil > _clock.elapsedMilliseconds;
  static Offset _direction = Offset.zero;
  static Offset get direction => _direction;

  static void input(KeyEvent event) {
    if (event is KeyUpEvent) return;
    TrialFrames.input(diagnostic: _timeout != null);
    if (_timeout != null) debugPrintSynchronously('TVPERF input=${Timeline.now}');
    _direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => const Offset(0, -1),
      LogicalKeyboardKey.arrowDown => const Offset(0, 1),
      LogicalKeyboardKey.arrowLeft => const Offset(-1, 0),
      LogicalKeyboardKey.arrowRight => const Offset(1, 0),
      _ => Offset.zero,
    };
    final last = _lastArrow;
    if (_direction == Offset.zero) {
      _fastUntil = 0;
      _lastArrow = null;
    } else {
      final gap = last == null ? null : (event.timeStamp - last).inMilliseconds;
      _fastUntil =
          (event is KeyRepeatEvent || (gap != null && gap > 0 && gap < 205)) ? _clock.elapsedMilliseconds + 156 : 0;
      _lastArrow = event.timeStamp;
    }
  }

  /// Preserve deliberate linear timelines (lyrics and media clocks).
  /// All other interrupted motion starts from the presented position and
  /// carries its velocity into a bounded glide. Never enqueue another move.
  static TickerFuture glide(
    AnimationController controller,
    double target, {
    required Duration duration,
    required double previous,
    Curve curve = Curves.easeOutCubic,
  }) {
    if (!controller.isAnimating || curve == Curves.linear || duration == Duration.zero || controller.value == target) {
      return controller.animateTo(target, duration: duration, curve: curve);
    }
    return controller.animateWith(
      _Glide(
        controller.value,
        target,
        controller.velocity,
        previous,
        duration.inMicroseconds / Duration.microsecondsPerSecond,
      ),
    );
  }
}

/// Cubic Hermite with a zero terminal slope. A reversing key first brakes
/// for at most 18 ms. Keep the turning point within the previous path, even
/// near the ends of a rail or a [0,1] opacity range.
class _Glide extends Simulation {
  _Glide(this.from, this.to, this.speed, double previous, this.seconds) {
    final delta = to - from;
    final reverse = speed * delta < 0;
    final room = math.min((previous - from).abs(), delta.abs() * .06);
    brake =
        reverse && (previous - from) * speed > 0 ? math.min(math.min(.018, seconds * .2), 2 * room / speed.abs()) : 0;
    turn = from + speed * brake * .5;
    span = seconds - brake;
    // Slopes in [0,3] guarantee monotonic travel after the turn.
    slope = reverse ? 0 : (speed * span / delta).clamp(0.0, 3.0);
  }

  final double from, to, speed, seconds;
  late final double brake, turn, span, slope;

  @override
  double x(double time) {
    if (time >= seconds) return to;
    if (time < brake) return from + speed * time * (1 - .5 * time / brake);
    final t = (time - brake) / span;
    final y = t * (t * (3 - 2 * t) + slope * (1 - t) * (1 - t));
    return turn + (to - turn) * y.clamp(0.0, 1.0);
  }

  @override
  double dx(double time) {
    if (time >= seconds) return 0;
    if (time < brake) return speed * (1 - time / brake);
    final t = (time - brake) / span;
    return (to - turn) * (1 - t) * (6 * t + slope * (1 - 3 * t)) / span;
  }

  @override
  bool isDone(double time) => time >= seconds;
}

/// Focus travel and scrolling follow the display clock even when the OEM
/// disables Android activity transitions. The living app's Reduce Motion
/// switch still takes effect immediately, including during ongoing motion.
class TvTween extends StatefulWidget {
  const TvTween({
    super.key,
    required this.value,
    required this.builder,
    this.begin,
    this.child,
    this.duration = const Duration(milliseconds: 180),
    this.curve = Curves.easeOutCubic,
  });
  final double value;
  final double? begin;
  final Duration duration;
  final Curve curve;
  final Widget? child;
  final ValueWidgetBuilder<double> builder;

  @override
  State<TvTween> createState() => _TvTweenState();
}

class _TvTweenState extends State<TvTween> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController.unbounded(vsync: this, value: widget.begin ?? widget.value);
  bool _reduce = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_reduce || !_controller.isAnimating) _move();
  }

  @override
  void didUpdateWidget(TvTween oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value || oldWidget.duration != widget.duration) _move(oldWidget.value);
  }

  void _move([double? previous]) {
    if (_reduce || widget.duration == Duration.zero || _controller.value == widget.value) {
      if (_controller.isAnimating || _controller.value != widget.value) _controller.value = widget.value;
    } else {
      TvMotion.glide(
        _controller,
        widget.value,
        duration: widget.duration,
        curve: widget.curve,
        previous: previous ?? _controller.value,
      );
    }
  }

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<double>(valueListenable: _controller, builder: widget.builder, child: widget.child);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
}

/// Android TV can shorten the default route transition to a single vsync.
/// Match the clock used for the other TV controls. A zero duration passed
/// by the in-app Reduce Motion preference still skips the transition.
class TvPageRoute<T> extends PageRouteBuilder<T> {
  TvPageRoute({
    required super.pageBuilder,
    required super.transitionsBuilder,
    required super.transitionDuration,
    required super.reverseTransitionDuration,
  });

  @override
  AnimationController createAnimationController() => AnimationController(
    duration: transitionDuration,
    reverseDuration: reverseTransitionDuration,
    vsync: navigator!,
    debugLabel: debugLabel,
    animationBehavior: AnimationBehavior.preserve,
  );
}

/// One focus response for poster artwork, keycaps and action buttons.
/// The rasterised content stays outside the animation builder.
class TvLift extends StatefulWidget {
  const TvLift({
    super.key,
    required this.focused,
    required this.child,
    this.scale = 1.066,
    this.radius = 8.5,
    this.rim = true,
    this.shadow = true,
    this.pressed = false,
    this.motion = true,
  });

  final bool focused, rim, shadow, pressed, motion;
  final double scale, radius;
  final Widget child;
  static const enter = Duration(milliseconds: 158);
  static const leave = Duration(milliseconds: 184);
  static const easing = Cubic(.19, .8, .25, 1);
  static const press = Duration(milliseconds: 86);

  @override
  State<TvLift> createState() => _TvLiftState();
}

class _TvLiftState extends State<TvLift> with TickerProviderStateMixin {
  late final _lift = AnimationController.unbounded(vsync: this, value: widget.focused ? 1 : 0);
  AnimationController? _pressure;
  late Listenable _frames = _lift;
  Offset _direction = Offset.zero;
  bool _reduce = false;

  @override
  void initState() {
    super.initState();
    if (widget.focused) _direction = TvMotion.direction;
    if (widget.focused && widget.pressed) _addPress(1);
  }

  void _addPress(double initial) {
    final press = _pressure = AnimationController.unbounded(vsync: this, value: initial);
    _frames = Listenable.merge([_lift, press]);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_reduce) _finish();
  }

  void _finish() {
    final light = widget.focused ? 1.0 : 0.0;
    final down = widget.focused && widget.pressed ? 1.0 : 0.0;
    if (_lift.isAnimating || _lift.value != light) _lift.value = light;
    final p = _pressure;
    if (p != null && (p.isAnimating || p.value != down)) p.value = down;
  }

  @override
  void didUpdateWidget(TvLift oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focused && !oldWidget.focused) _direction = TvMotion.direction;
    final down = widget.pressed && widget.focused;
    final wasDown = oldWidget.pressed && oldWidget.focused;
    if (down && _pressure == null) _addPress(0);
    if (_reduce || !widget.motion) {
      _finish();
      return;
    }
    if (oldWidget.focused != widget.focused) {
      TvMotion.glide(
        _lift,
        widget.focused ? 1 : 0,
        previous: oldWidget.focused ? 1 : 0,
        duration:
            TvMotion.fast
                ? const Duration(milliseconds: 104)
                : widget.focused
                ? TvLift.enter
                : TvLift.leave,
        curve: TvLift.easing,
      );
    }
    if (down != wasDown) {
      TvMotion.glide(
        _pressure!,
        down ? 1 : 0,
        previous: wasDown ? 1 : 0,
        duration: down ? TvLift.press : TvLift.enter,
        curve: down ? TvLift.easing : Curves.easeOutBack,
      );
    }
  }

  @override
  void dispose() {
    _lift.dispose();
    _pressure?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _frames,
    child: RepaintBoundary(child: widget.child),
    builder: (_, child) {
      final motion = widget.motion && !_reduce;
      final light = _lift.value.clamp(0.0, 1.0);
      final pressure = _pressure?.value ?? 0;
      final direction = motion ? _direction : Offset.zero;
      // Scale can crest slightly as the card settles. Opacity and geometry
      // for siblings remain bounded; a button press never dims the rim to zero.
      final elevation = light * (1 + 2 * light * (1 - light));
      final lift = elevation * (1 - pressure) - .25 * pressure;
      final scale = motion ? 1 + (widget.scale - 1) * lift : 1.0;
      final tilt = TvMotion.depth && widget.rim && direction != Offset.zero ? 4 * light * (1 - light) : 0.0;
      // Project only the short foreshortening and the change of centre.
      // Perspective on a clipped child forced both full-resolution posters
      // through an extra pass for every vsync of a move on the TCL GPU.
      final matrix = Matrix4.diagonal3Values(
        scale - .012 * tilt * direction.dx.abs(),
        scale - .012 * tilt * direction.dy.abs(),
        1,
      )..setTranslationRaw(direction.dx * tilt * 2.2, direction.dy * tilt * 1.6, 0);
      return Transform(
        alignment: Alignment.center,
        transform: matrix,
        child: CustomPaint(
          foregroundPainter:
              light == 0 || (!widget.shadow && !widget.rim)
                  ? null
                  : _LiftEdge(light, direction, widget.radius, widget.shadow, widget.rim, pressure.clamp(0.0, 1.0)),
          child: child,
        ),
      );
    },
  );
}

/// Only the incoming and outgoing controls animate. A fine outer contour
/// adds contrast without readback or a per-tile blur.
class _LiftEdge extends CustomPainter {
  const _LiftEdge(this.light, this.direction, this.radius, this.shadow, this.rim, this.pressure);
  final double light, radius, pressure;
  final Offset direction;
  final bool shadow, rim;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final bounds = Offset.zero & size;
    final edge = RRect.fromRectAndRadius(bounds, Radius.circular(radius));
    final paint = Paint()..style = PaintingStyle.stroke;
    if (shadow) {
      final alpha = light * (1 - .68 * pressure);
      paint
        ..color = const Color(0xff030409).withValues(alpha: .16 * alpha)
        ..strokeWidth = 3.5;
      canvas.drawRRect(edge.inflate(2.5).shift(const Offset(0, 1.2)), paint);
    }
    if (!rim) return;
    // Keep the travelling rim. Avoid painting a second translucent
    // gradient over every pixel of the lifted image at each refresh.
    final travel = (1 - light) * 1.7;
    final glare = Alignment(
      (direction.dx * travel - .68).clamp(-1.0, 1.0),
      (direction.dy * travel - .93).clamp(-1.0, 1.0),
    );
    paint
      ..shader =
          TvMotion.highlights
              ? LinearGradient(
                begin: glare,
                end: const Alignment(.85, .83),
                colors: [
                  const Color(0xffffffff).withValues(alpha: light),
                  const Color(0xffffffff).withValues(alpha: light * .52),
                  const Color(0xffffffff).withValues(alpha: light * .82),
                ],
              ).createShader(bounds)
              : null
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..color = const Color(0xffffffff).withValues(alpha: light * .92);
    canvas.drawRRect(edge.inflate(.55), paint);
  }

  @override
  bool shouldRepaint(_LiftEdge old) =>
      light != old.light ||
      direction != old.direction ||
      shadow != old.shadow ||
      rim != old.rim ||
      radius != old.radius ||
      pressure != old.pressure;
}

/// A single static inner reflection on the perimeter only. No texture
/// readback, blur or ticker on buttons, sidebars or moving controls.
class GlassEdge extends CustomPainter {
  const GlassEdge(this.radius);
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.shortestSide < 2) return;
    final rect = (Offset.zero & size).deflate(.45);
    final paint =
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = .85
          ..shader = const LinearGradient(
            begin: Alignment(-.75, -1),
            end: Alignment(.8, 1),
            stops: [0, .29, .62, 1],
            colors: [Color(0x83ffffff), Color(0x18f6faff), Color(0x03ffffff), Color(0x55dae7ff)],
          ).createShader(rect);
    canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)), paint);
  }

  @override
  bool shouldRepaint(GlassEdge oldDelegate) => oldDelegate.radius != radius;
}

/// TV navigation and transient controls share this inexpensive layered
/// material. The dark body keeps labels readable over bright photography.
/// The edge is painted inside the requested size without changing layout.
class TvGlass extends StatelessWidget {
  const TvGlass({
    super.key,
    required this.child,
    this.radius = 24,
    this.tint = const Color(0xcf1b1e26),
    this.bright = false,
    this.frost = false,
    this.padding = EdgeInsets.zero,
  });

  final Widget child;
  final double radius;
  final Color tint;
  final bool bright, frost;
  final EdgeInsetsGeometry padding;

  static BoxDecoration surface({required double radius, required Color tint, bool bright = false}) {
    final shape = BorderRadius.circular(radius);
    if (!TvMotion.glass) return BoxDecoration(borderRadius: shape, color: tint);
    return BoxDecoration(
      borderRadius: shape,
      gradient: LinearGradient(
        begin: const Alignment(-.55, -1),
        end: const Alignment(.48, 1),
        stops: const [0, .22, .63, 1],
        colors: [
          Color.alphaBlend(bright ? const Color(0xafffffff) : const Color(0x29e9f3ff), tint),
          Color.alphaBlend(bright ? const Color(0x54ffffff) : const Color(0x10ffffff), tint),
          Color.alphaBlend(bright ? const Color(0x22dfebff) : const Color(0x08030811), tint),
          Color.alphaBlend(bright ? const Color(0x80ffffff) : const Color(0x15dae7fb), tint),
        ],
      ),
      border: Border.all(
        color: bright ? const Color(0x88ffffff) : const Color(0x1affffff),
        width: .6,
        strokeAlign: BorderSide.strokeAlignOutside,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (tint.a == 0 && !frost) return Padding(padding: padding, child: child);
    final blur = frost && TvMotion.glass && !(MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    final layer = DecoratedBox(
      decoration: surface(radius: radius, tint: frost && !blur ? const Color(0xec15171b) : tint, bright: bright),
      child: CustomPaint(
        foregroundPainter: TvMotion.glass && TvMotion.highlights ? GlassEdge(radius) : null,
        child: Padding(padding: padding, child: child),
      ),
    );
    if (!blur) return layer;
    // Apply a local filter once to the bounded, transient surface. List
    // items and backgrounds never allocate their own backdrop textures.
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(filter: ui.ImageFilter.blur(sigmaX: 8, sigmaY: 8), child: layer),
    );
  }
}

/// A separate, small caption plane. Moving the letters against the image
/// avoids perspective transforms and additional full-resolution textures.
class TvDepthCaption extends StatefulWidget {
  const TvDepthCaption({
    super.key,
    required this.title,
    required this.style,
    required this.focused,
    required this.motion,
  });
  final String title;
  final TextStyle style;
  final bool focused, motion;
  @override
  State<TvDepthCaption> createState() => _TvDepthCaptionState();
}

class _TvDepthCaptionState extends State<TvDepthCaption> {
  late Offset _direction = TvMotion.direction;

  @override
  void didUpdateWidget(TvDepthCaption old) {
    super.didUpdateWidget(old);
    // A reversal must not flip the departing caption across its baseline.
    if (widget.focused && !old.focused) _direction = TvMotion.direction;
  }

  @override
  Widget build(BuildContext context) {
    final motion = widget.motion && TvMotion.depth && !MediaQuery.disableAnimationsOf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 13),
      child: Align(
        alignment: Alignment.bottomLeft,
        child: TvTween(
          duration: !motion ? Duration.zero : (widget.focused ? TvLift.enter : TvLift.leave),
          value: motion && widget.focused ? 1 : 0,
          builder: (_, v, child) => Transform.translate(offset: Offset(-_direction.dx * 1.5 * v, -2 * v), child: child),
          child: ExcludeSemantics(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: RichText(maxLines: 1, text: TextSpan(text: widget.title, style: widget.style)),
            ),
          ),
        ),
      ),
    );
  }
}
