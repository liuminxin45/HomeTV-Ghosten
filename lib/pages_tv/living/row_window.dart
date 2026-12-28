import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'motion.dart';

/// A D-pad-controlled viewport for uniformly spaced rows. The caller owns
/// selection, so another key can immediately retarget an in-flight scroll.
class RowWindow extends StatefulWidget {
  const RowWindow({
    super.key,
    required this.first,
    required this.total,
    required this.visible,
    required this.stride,
    required this.rowBuilder,
    this.spacing = 0,
    this.bleed = 0,
    this.motion = true,
    this.axis = Axis.vertical,
  }) : assert(visible > 0 && total >= 0 && first >= 0),
       assert(stride > spacing && spacing >= 0);

  final int first;
  final int total;
  final int visible;
  final double stride;
  final double spacing;
  final double bleed;
  final bool motion;
  final Axis axis;
  final Widget Function(int row) rowBuilder;

  @override
  State<RowWindow> createState() => _RowWindowState();
}

class _RowWindowState extends State<RowWindow> with SingleTickerProviderStateMixin {
  static int _first(RowWindow w) => w.first.clamp(0, math.max(0, w.total - w.visible));
  int get _target => _first(widget);
  // unbounded defaults to AnimationBehavior.preserve, including on TV
  // firmware that has the Android window animation scale set to zero.
  late final _offset = AnimationController.unbounded(vsync: this, value: _target.toDouble());
  bool _reduced = false;
  int _turnMargin = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    if (_reduced && _offset.isAnimating) _offset.value = _target.toDouble();
  }

  @override
  void didUpdateWidget(RowWindow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final target = _target.toDouble();
    final distance = (target - _offset.value).abs();
    // Jump only for distant bookmarks / dataset replacement. Grouped keys
    // within a viewport continue from the current motion without a teleport.
    final previous = _first(oldWidget);
    final limit = (widget.visible + 1).clamp(3, 5);
    if (!widget.motion ||
        _reduced ||
        distance > limit ||
        oldWidget.axis != widget.axis ||
        _offset.value > math.max(0, widget.total - widget.visible)) {
      if (_offset.isAnimating || distance != 0) _offset.value = target;
      return;
    }
    if (previous == _target) return;
    if (distance == 0) {
      _offset.stop();
      return;
    }
    final repeat = _offset.isAnimating;
    // An interrupted scroll can coast across a stride boundary for its
    // braking frame. Keep at most one extra row on that leading edge.
    final velocity = _offset.velocity;
    _turnMargin = repeat && velocity * (target - _offset.value) < 0 ? velocity.sign.toInt() : 0;
    unawaited(
      TvMotion.glide(
        _offset,
        target,
        previous: previous.toDouble(),
        duration: Duration(milliseconds: repeat ? 112 : 158),
      ).then((_) {
        // Release the exiting rows. Cancelled animations skip this callback.
        if (mounted && !_offset.isAnimating) setState(() {});
      }),
    );
  }

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final margin = _offset.isAnimating ? _turnMargin : 0;
    final start = math.max<int>(0, math.min<int>(_target, _offset.value.floor() + (margin < 0 ? -1 : 0)));
    final end = math.min<int>(
      widget.total,
      math.max<int>(_target, _offset.value.ceil() + (margin > 0 ? 1 : 0)) + widget.visible,
    );
    final extent = widget.visible * widget.stride - widget.spacing;
    return SizedBox(
      width: widget.axis == Axis.vertical ? double.infinity : extent,
      height: widget.axis == Axis.vertical ? extent : double.infinity,
      child: ClipRect(
        clipper: _FocusClip(widget.bleed),
        child: Flow.unwrapped(
          clipBehavior: Clip.none,
          delegate: _Rows(_offset, start, widget.stride, widget.spacing, widget.axis),
          children: [for (var i = start; i < end; i++) RepaintBoundary(key: ValueKey(i), child: widget.rowBuilder(i))],
        ),
      ),
    );
  }
}

class _FocusClip extends CustomClipper<Rect> {
  const _FocusClip(this.bleed);
  final double bleed;
  @override
  Rect getClip(Size size) => (Offset.zero & size).inflate(bleed);
  @override
  bool shouldReclip(_FocusClip oldClipper) => oldClipper.bleed != bleed;
}

/// Only paint transforms tick. No row layout, image decoding or widget
/// rebuilds are triggered by the animation between remote key events.
class _Rows extends FlowDelegate {
  _Rows(this.offset, this.start, this.stride, this.spacing, this.axis) : super(repaint: offset);
  final Axis axis;
  final Animation<double> offset;
  final int start;
  final double stride;
  final double spacing;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      axis == Axis.vertical
          ? BoxConstraints.tightFor(width: constraints.maxWidth, height: stride - spacing)
          : BoxConstraints.tightFor(height: constraints.maxHeight, width: stride - spacing);

  @override
  void paintChildren(FlowPaintingContext context) {
    for (var i = 0; i < context.childCount; i++) {
      final d = (start + i - offset.value) * stride;
      context.paintChild(
        i,
        transform: Matrix4.translationValues(axis == Axis.horizontal ? d : 0, axis == Axis.vertical ? d : 0, 0),
      );
    }
  }

  @override
  bool shouldRelayout(_Rows oldDelegate) =>
      oldDelegate.stride != stride || oldDelegate.spacing != spacing || oldDelegate.axis != axis;
  @override
  bool shouldRepaint(_Rows oldDelegate) =>
      shouldRelayout(oldDelegate) || oldDelegate.start != start || oldDelegate.offset != offset;
}
