import 'package:flutter/material.dart';

import 'library.dart';

/// One active poster per route. Keep [child] free of GlobalKeys: it is
/// re-used at its original dimensions while the flight scales around it.
class CinemaHero extends StatelessWidget {
  const CinemaHero({super.key, required this.item, required this.enabled, required this.child, this.detail = false});

  final Work item;
  final bool enabled;
  final Widget child;
  final bool detail;

  // A straight path works for every grid corner and runs in reverse on pop.
  static Tween<Rect?> _rect(Rect? begin, Rect? end) => RectTween(begin: begin, end: end);

  static Widget _flight(
    BuildContext context,
    Animation<double> animation,
    HeroFlightDirection direction,
    BuildContext source,
    BuildContext target,
  ) {
    final poster = direction == HeroFlightDirection.push ? source : target;
    final size = (poster.findRenderObject()! as RenderBox).size;
    // Use the actual cover on both legs, without re-laying out fine text,
    // gradients and progress bars at the changing full-screen dimensions.
    return ExcludeSemantics(
      child: FadeTransition(
        opacity: animation
            .drive(CurveTween(curve: const Interval(.55, .92, curve: Curves.easeOut)))
            .drive(Tween<double>(begin: 1, end: 0)),
        child: FittedBox(
          key: const ValueKey('cinema-art-flight'),
          clipBehavior: Clip.hardEdge,
          child: SizedBox.fromSize(size: size, child: RepaintBoundary(child: (poster.widget as Hero).child)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final animate = enabled && !MediaQuery.disableAnimationsOf(context);
    if (detail && !animate) return child;
    final hero = Hero(
      tag: ('living.cover', item.id),
      createRectTween: _rect,
      flightShuttleBuilder: _flight,
      child: detail ? const SizedBox.expand() : child,
    );
    // Keep the detail texture mounted during the flight. The shuttle fades
    // into that texture, behind the title, as it reaches its destination.
    if (detail) {
      // Fly the source card into the artwork area at the right of the
      // scene. Avoid stretching a portrait or fading an entire TV surface.
      return Stack(
        fit: StackFit.expand,
        children: [
          child,
          Align(
            alignment: const Alignment(.83, -.42),
            child: FractionallySizedBox(widthFactor: .47, heightFactor: .68, child: hero),
          ),
        ],
      );
    }
    return HeroMode(enabled: animate, child: hero);
  }
}
