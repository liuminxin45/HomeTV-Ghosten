import 'dart:math' as math;

import 'package:flutter/material.dart';

/// All artwork is drawn offline. No track URL or private title is sent to a
/// cover service. A shared square coordinate space also fits widescreen tiles.
class AlbumArt extends StatelessWidget {
  const AlbumArt({super.key, required this.title});
  final String title;

  /// One 640 px decode per album, shared between every surface. The artwork
  /// fits the largest 604 px player cover at this TV's 1080p Flutter resolution.
  static AssetImage? assetFor(String title) => switch (title) {
    '晨雾' => const AssetImage('assets/living/album-dawn.webp'),
    '环行' => const AssetImage('assets/living/album-orbit.webp'),
    '雨后' => const AssetImage('assets/living/album-rain.webp'),
    _ => null,
  };

  static Color tint(String title) => switch (title) {
    '晨雾' => const Color(0xff754f3d),
    '环行' => const Color(0xff393773),
    '雨后' => const Color(0xff185659),
    _ => HSLColor.fromAHSL(1, (title.codeUnits.fold(0, (a, b) => a + b) % 360).toDouble(), .40, .29).toColor(),
  };

  @override
  Widget build(BuildContext context) {
    final asset = assetFor(title);
    Widget drawCover() => CustomPaint(painter: _Cover(title), isComplex: true, child: const SizedBox.expand());
    return RepaintBoundary(
      child:
          asset == null || const bool.fromEnvironment('EXPORT_ALBUM_ART')
              ? drawCover()
              : Image(
                image: asset,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.low,
                errorBuilder: (_, _, _) => drawCover(),
              ),
    );
  }
}

class _Cover extends CustomPainter {
  const _Cover(this.title);
  final String title;

  @override
  bool shouldRepaint(_Cover oldDelegate) => oldDelegate.title != title;

  @override
  void paint(Canvas canvas, Size size) {
    final side = size.longestSide;
    if (size.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate((size.width - side) / 2, (size.height - side) / 2);
    canvas.scale(side / 480);
    final random = math.Random(450);
    switch (title) {
      case '晨雾':
        _mist(canvas, random);
      case '环行':
        _orbit(canvas, random);
      case '雨后':
        _rain(canvas, random);
      default:
        _disc(canvas);
    }
    canvas.restore();
  }

  Paint _sky(List<Color> colors, [double top = 0, double bottom = 480]) =>
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors,
        ).createShader(Rect.fromLTRB(0, top, 480, bottom));

  Paint _light(Offset center, double radius, List<Color> colors) =>
      Paint()..shader = RadialGradient(colors: colors).createShader(Rect.fromCircle(center: center, radius: radius));

  void _mist(Canvas c, math.Random random) {
    const sun = Offset(282, 175);
    const sand = Color(0xffffdfb7);
    c.drawPaint(_sky([const Color(0xffec8f77), sand, const Color(0xfffac496)]));
    c.drawPaint(_light(sun, 210, const [Color(0xfffff1cc), Color(0x00fff4cb)]));
    c.drawCircle(sun, 52, Paint()..color = const Color(0xfffffbe4));
    // Eroded ridgelines and a bank of fog between each pair of hills.
    const slopes = [Color(0xffe29777), Color(0xffb76d61), Color(0xff795867), Color(0xff3f465a), Color(0xff19293b)];
    for (final (layer, color) in slopes.indexed) {
      final ridge = Path()..moveTo(-2, 480);
      final base = 213.0 + layer * 53;
      for (var x = -2.0; x <= 482; x += 2) {
        final crest = (x / 86) + layer * 2.6;
        final y =
            base +
            44 * math.sin(crest - 1.3) +
            12 * math.cos(crest * 2.9) +
            4 * math.cos(crest * 7) +
            math.sin(x / 3) * 2 -
            random.nextDouble() * 4;
        ridge.lineTo(x, y);
        if (layer >= 3 && random.nextDouble() < .45) {
          final h = random.nextDouble() * (layer == 4 ? 41 : 15);
          ridge
            ..lineTo(x - h * .13, y + 1)
            ..lineTo(x, y - h)
            ..lineTo(x + h * .14, y + 2);
        }
      }
      ridge
        ..lineTo(482, 480)
        ..close();
      c.drawPath(ridge, _sky([color, if (layer == 4) const Color(0xff112331) else sand], base - 32, base + 78));
    }
    final wings =
        Paint()
          ..style = PaintingStyle.stroke
          ..color = const Color(0xff724738)
          ..strokeWidth = 2;
    for (final pt in const [Offset(98, 174), Offset(125, 164), Offset(147, 181)]) {
      final x = pt.dx;
      final y = pt.dy;
      c.drawPath(
        Path()
          ..moveTo(x - 9, y - 3)
          ..quadraticBezierTo(x - 3, y - 4, x, y + 2)
          ..quadraticBezierTo(x + 3, y - 3, x + 9, y - 5),
        wings,
      );
    }
  }

  void _orbit(Canvas c, math.Random r) {
    const center = Offset(240, 240);
    c.drawPaint(_light(center, 380, const [Color(0xffa784e6), Color(0xff39367c), Color(0xff0b1033)]));
    final dot = Paint();
    for (var i = 0; i < 240; i++) {
      c.drawCircle(
        Offset(r.nextDouble() * 480, r.nextDouble() * 480),
        .4 + r.nextDouble(),
        dot..color = Colors.white.withValues(alpha: r.nextDouble() * .83),
      );
    }
    c.translate(240, 240);
    c.rotate(-.48);
    final ring = Paint()..style = PaintingStyle.stroke;
    void rings(double start) {
      for (var i = 0; i < 26; i++) {
        final dist = 173 + i * 3.9;
        ring
          ..strokeWidth = i == 9 ? 3.4 : 1.4
          ..color =
              i == 9
                  ? const Color(0xffffeabc)
                  : const Color(0xffe8bbff).withValues(alpha: .15 + .5 * math.sin(math.pi * i / 26));
        c.drawArc(
          Rect.fromCenter(center: Offset.zero, width: dist * 2, height: dist * .48),
          start,
          math.pi,
          false,
          ring,
        );
      }
    }

    rings(math.pi);
    c.drawCircle(
      Offset.zero,
      127,
      _light(const Offset(-55, -103), 219, const [
        Color(0xffffe8cc),
        Color(0xffff998d),
        Color(0xffa965b9),
        Color(0xff393074),
        Color(0xff171643),
      ]),
    );
    rings(0);
    c.drawCircle(const Offset(153, -85), 14, dot..color = const Color(0xffffdc9e));
  }

  void _rain(Canvas c, math.Random r) {
    c.drawPaint(_sky(const [Color(0xff173448), Color(0xff83c8bc), Color(0xff214860), Color(0xff071921)]));
    c.drawPaint(_light(const Offset(150, 178), 189, const [Color(0xc5fff9bc), Color(0x00d7e584)]));
    final stroke = Paint()..style = PaintingStyle.stroke;
    for (var i = 0; i < 360; i++) {
      final y = 132 + r.nextDouble() * 360;
      final x = 137 + (r.nextDouble() - .5) * y * .5;
      stroke
        ..strokeWidth = 1 + r.nextDouble() * 2
        ..color = const Color(0xfffff8bc).withValues(alpha: r.nextDouble() * .5);
      c.drawLine(Offset(x, y), Offset(x + r.nextDouble() * 32, y), stroke);
    }
    for (final center in const [Offset(92, 170), Offset(385, 404), Offset(303, 269)]) {
      for (var i = 0; i < 5; i++) {
        final radius = (i + 1) * (center.dx == 303 ? 24.0 : 11.0);
        c.drawOval(
          Rect.fromCenter(center: center, width: radius * 2, height: radius * .61),
          stroke
            ..strokeWidth = 2
            ..color = Colors.white.withValues(alpha: .78 - i * .13),
        );
      }
      c.drawCircle(center.translate(1, -24), 6, Paint()..color = const Color(0xffdafbfc));
    }
    for (var i = 0; i < 130; i++) {
      final pt = Offset(r.nextDouble() * 480, r.nextDouble() * 420);
      c.drawLine(
        pt,
        pt.translate(-3, 20),
        stroke
          ..strokeWidth = 1
          ..color = const Color(0x46ffffff),
      );
    }
  }

  void _disc(Canvas c) {
    final tone = AlbumArt.tint(title);
    c.drawPaint(_sky([Color.lerp(tone, Colors.white, .5)!, tone, const Color(0xff0e1017)]));
    const center = Offset(240, 240);
    c.drawCircle(center, 183, Paint()..color = const Color(0xff151620));
    final grooves =
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..shader = const SweepGradient(
            colors: [Colors.white10, Colors.white54, Colors.white10, Colors.white10, Colors.white54, Colors.white10],
          ).createShader(const Rect.fromLTRB(0, 0, 480, 480));
    for (var r = 77.0; r < 180; r += 5) {
      c.drawCircle(center, r, grooves);
    }
    c.drawCircle(center, 71, Paint()..color = Color.lerp(tone, Colors.white, .22)!);
    c.drawCircle(center, 7, Paint()..color = const Color(0xff131522));
  }
}
