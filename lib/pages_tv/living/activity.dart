import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Indeterminate work only. Isolate the little arc from labels, video and artwork.
class TvActivity extends StatefulWidget {
  const TvActivity({super.key, this.size = 24, this.label = '正在载入'});
  final double size;
  final String label;

  @override
  State<TvActivity> createState() => _TvActivityState();
}

class _TvActivityState extends State<TvActivity> with SingleTickerProviderStateMixin {
  late final _phase = AnimationController(vsync: this, duration: const Duration(milliseconds: 990));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animate = !(MediaQuery.maybeDisableAnimationsOf(context) ?? false) && TickerMode.of(context);
    if (animate && !_phase.isAnimating) _phase.repeat();
    if (!animate && _phase.isAnimating) _phase.stop();
  }

  @override
  void dispose() {
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: widget.label,
    child: SizedBox.square(
      dimension: widget.size,
      child: RepaintBoundary(
        child: RotationTransition(turns: _phase, child: const RepaintBoundary(child: CustomPaint(painter: _Arc()))),
      ),
    ),
  );
}

class _Arc extends CustomPainter {
  const _Arc();

  @override
  void paint(Canvas canvas, Size size) {
    final area = (Offset.zero & size).deflate(size.shortestSide * .075);
    final paint =
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = (size.shortestSide * .093).clamp(1.5, 3.0)
          ..strokeCap = StrokeCap.round
          ..shader = const SweepGradient(
            stops: [0, .33, .94, 1],
            colors: [Color(0x10ffffff), Color(0x4dffffff), Color(0xffffffff), Color(0xffffffff)],
          ).createShader(area);
    canvas.drawArc(area, .06, 1.9 * math.pi, false, paint);
  }

  @override
  bool shouldRepaint(_Arc oldDelegate) => false;
}
