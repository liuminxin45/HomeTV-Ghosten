part of 'music_room.dart';

// Fallback artwork uses only stable in-memory metadata. These illustrations
// have no dependency on an image service or on the current account.
int _edition(String seed) {
  const editions = {'细雨时分': 0, '远山': 1, '夜航': 2, '海湾': 3, '玻璃塔': 4, '白帆': 5};
  return editions[seed] ?? seed.codeUnits.fold<int>(13, (a, b) => (a * 31 + b) & 0xffff) % 6;
}

class _PrintArt extends StatelessWidget {
  const _PrintArt(this.title, this.id);
  final String title, id;
  @override
  Widget build(BuildContext context) {
    if (AlbumArt.assetFor(title) != null && (id == 'local' || id.startsWith('t') || id.isEmpty)) {
      return AlbumArt(title: title);
    }
    final icon = switch (id) {
      'manager' => _Mark.manage,
      'renew' || 'connect' => _Mark.addUser,
      'search' || 'query' => _Mark.search,
      'retry' => _Mark.refresh,
      _ => null,
    };
    return CustomPaint(
      painter: _PrintPainter(id, _edition(title)),
      isComplex: true,
      child: Center(
        child: LayoutBuilder(
          builder: (_, box) {
            final s = box.biggest.shortestSide;
            if (icon != null) return _Symbol(icon, size: s * .395);
            if (id == 'fm' || id == 'daily') {
              final day = id == 'daily';
              return Text(
                day ? DateTime.now().day.toString() : 'FM',
                style: _musicType(s * (day ? .485 : .236), bold: true, height: 1.04).copyWith(
                  letterSpacing: -s * (day ? .032 : .014),
                  shadows: [
                    Shadow(color: Colors.black.withValues(alpha: .1), offset: Offset(0, s * .011), blurRadius: s * .06),
                  ],
                ),
              );
            }
            return const SizedBox.expand();
          },
        ),
      ),
    );
  }
}

class _PrintPainter extends CustomPainter {
  const _PrintPainter(this.id, this.variant);
  final String id;
  final int variant;
  static const full = Rect.fromLTWH(0, 0, 400, 400);
  @override
  bool shouldRepaint(_PrintPainter old) => id != old.id || variant != old.variant;
  Paint _linear(
    List<int> colors, {
    Alignment from = Alignment.topLeft,
    Alignment to = Alignment.bottomRight,
    Rect rect = full,
  }) =>
      Paint()..shader = LinearGradient(begin: from, end: to, colors: colors.map(Color.new).toList()).createShader(rect);
  void _glow(Canvas c, Offset p, double r, int color) {
    final circle = Rect.fromCircle(center: p, radius: r);
    c.drawCircle(
      p,
      r,
      Paint()..shader = RadialGradient(colors: [Color(color), Color(color).withAlpha(0)]).createShader(circle),
    );
  }

  @override
  void paint(Canvas c, Size size) {
    if (size.isEmpty) return;
    c.save();
    c.scale(size.width / 400);
    c.clipRect(full);
    switch (id) {
      case 'likes':
        c.drawRect(
          full,
          _linear(
            [0xffff8f72, 0xffff3a56, 0xfff81b58, 0xffb51348],
            from: const Alignment(-.6, -1),
            to: const Alignment(.35, 1),
          ),
        );
        _glow(c, const Offset(30, 135), 310, 0xaaff9959);
        _glow(c, const Offset(376, 290), 270, 0x70ff1a91);
        c.translate(200, 197);
        c.scale(12.25);
        c.translate(-12, -12);
        final heart = _heartPath();
        for (int i = 13; i >= 1; i--) {
          c.save();
          c.translate(0, i * .31);
          c.translate(12, 12);
          c.scale(1 - i * .011);
          c.translate(-12, -12);
          c.drawPath(heart, Paint()..color = Color.lerp(const Color(0xffffc9c8), const Color(0x00ffabc5), i / 13)!);
          c.restore();
        }
        c.drawPath(heart, _linear([0xfffffcf4, 0xffffeee8], rect: const Rect.fromLTWH(0, 0, 24, 24)));
      case 'daily':
      case 'fm':
        final radio = id == 'fm';
        c.drawRect(
          full,
          _linear(
            radio
                ? [0xff85edbb, 0xff10aaa4, 0xff086bb3, 0xff16256e]
                : [0xfff99262, 0xfff2608f, 0xff9a45d5, 0xff513ad4, 0xff3960e4],
            from: radio ? Alignment.topLeft : Alignment.bottomLeft,
            to: radio ? Alignment.bottomRight : Alignment.topRight,
          ),
        );
        _glow(c, radio ? const Offset(100, 55) : const Offset(80, 40), 280, radio ? 0x8035ede0 : 0x77c095ff);
        c.translate(200, 200);
        if (radio) {
          c.rotate(-.61);
          final path =
              Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 1.14
                ..color = const Color(0x80efffff);
          for (int i = 0; i < 42; i++) {
            c.save();
            c.rotate(-.63 + i * .029);
            c.drawOval(Rect.fromCenter(center: Offset.zero, width: 362 - 1.1 * i, height: 113 + i * 2.7), path);
            c.restore();
          }
        } else {
          for (int i = 0; i < 39; i++) {
            final k = i / 38;
            c.drawPath(
              Path()
                ..moveTo(-215, 118 + 39 * k)
                ..cubicTo(-55, 15 + 151 * k, 88, 212 - 157 * k, 216, 23 + 108 * k),
              Paint()
                ..color = Color.lerp(const Color(0xdfffc995), const Color(0x55fff3c1), k)!
                ..style = PaintingStyle.stroke
                ..strokeWidth = 1.2,
            );
          }
        }
      case 'manager':
      case 'renew':
      case 'connect':
      case 'search':
      case 'query':
      case 'retry':
        c.drawRect(
          full,
          _linear(switch (id) {
            'renew' || 'connect' => [0xffed9565, 0xfffc4460, 0xffad194e],
            'manager' => [0xff76a0c8, 0xff445786, 0xff28275b],
            _ => [0xff7ee3cf, 0xff1e85ac, 0xff44347f],
          }),
        );
        _glow(c, const Offset(150, 35), 298, 0x54ffffff);
        for (int i = 0; i < 16; i++) {
          c.drawCircle(
            Offset(355 - i * 5, 411 - i * 2),
            212 + i * 7,
            Paint()
              ..color = const Color(0x30ffffff)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.2,
          );
        }
      default:
        switch (variant) {
          case 0:
            _shore(c, false);
          case 1:
            _ridge(c);
          case 2:
            _shore(c, true);
          case 3:
            _sea(c);
          case 4:
            _prism(c);
          default:
            _petals(c);
        }
    }
    c.restore();
  }

  void _ridge(Canvas c) {
    c.drawRect(
      full,
      _linear([0xff2b5c74, 0xffc5dbd2, 0xffffe2b1, 0xffff9165], from: Alignment.topCenter, to: Alignment.bottomCenter),
    );
    _glow(c, const Offset(284, 143), 156, 0xbbffe3a7);
    c.drawCircle(const Offset(284, 143), 42, Paint()..color = const Color(0xfffff5d6));
    final rand = math.Random(7);
    for (int i = 0; i < 6; i++) {
      final p = Path()..moveTo(0, 420);
      var jitter = 0.0;
      for (int x = 0; x <= 402; x += 3) {
        jitter = .84 * jitter + rand.nextDouble() * 5 - 2.5;
        final y = 185 + i * 34 + math.sin(x / 64 + i * 1.64) * 33 + math.sin(x / 18 + i * .8) * 6 + jitter;
        p.lineTo(x.toDouble(), y);
      }
      p.lineTo(402, 420);
      final color = Color.lerp(const Color(0xffda9172), const Color(0xff0b2736), i * .2)!;
      c.drawPath(
        p,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color, Color.lerp(color, const Color(0xffffc097), .48)!],
          ).createShader(Rect.fromLTWH(0, 157 + i * 34, 400, 88)),
      );
    }
    for (int i = 0; i < 4; i++) {
      final x = 48 + i * 24.0, y = 88 + math.sin(i * 3.9) * 11;
      c.drawPath(
        Path()
          ..moveTo(x, y)
          ..quadraticBezierTo(x + 5, y, x + 9, y + 5)
          ..quadraticBezierTo(x + 13, y - 2, x + 20, y - 2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8
          ..color = const Color(0xb7294450),
      );
    }
  }

  void _shore(Canvas c, bool night) {
    final sky =
        night ? [0xff071335, 0xff273278, 0xffa5669b, 0xffffa580] : [0xff1e4555, 0xff6e9e9f, 0xffdfded0, 0xfff4b58b];
    c.drawRect(
      full,
      _linear(sky, from: Alignment.topCenter, to: Alignment.bottomCenter, rect: const Rect.fromLTWH(0, 0, 400, 285)),
    );
    final r = math.Random(night ? 135 : 678);
    if (night) {
      for (int i = 0; i < 86; i++) {
        c.drawCircle(
          Offset(400 * r.nextDouble(), 164 * r.nextDouble()),
          .38 + r.nextDouble(),
          Paint()..color = const Color(0x98ffffff),
        );
      }
    }
    final x = night ? 261.0 : 151.0;
    _glow(c, Offset(x, 150), 145, 0x73ffe6ae);
    c.drawCircle(Offset(x, 150), night ? 39 : 63, Paint()..color = const Color(0xfffff1ca));
    for (int n = 0; n < 3; n++) {
      c.save();
      if (n == 1) {
        c.translate(400, 0);
        c.scale(-1, 1);
      }
      final p =
          Path()
            ..moveTo(-10, 305)
            ..lineTo(-10, 120 + n * 39);
      for (int j = 0; j < 140; j++) {
        final u = j / 140;
        p.lineTo(365 * u, 117 + 103 * math.sqrt(u) + math.sin(8 * u + n) * 18 + 16 * n + r.nextDouble() * 8);
      }
      p.lineTo(365, 281);
      p.lineTo(0, 300);
      c.drawPath(
        p,
        Paint()..color = (night ? const Color(0xff141d44) : const Color(0xff164350)).withValues(alpha: .28 + n * .28),
      );
      c.restore();
    }
    c.drawRect(
      const Rect.fromLTWH(0, 266, 400, 134),
      _linear(
        night ? [0xff9e689d, 0xff172556, 0xff071738] : [0xffa7c4ba, 0xff1c505b, 0xff0c2536],
        from: Alignment.topCenter,
        to: Alignment.bottomCenter,
        rect: const Rect.fromLTWH(0, 260, 400, 145),
      ),
    );
    for (int i = 0; i < 104; i++) {
      final y = 267 + i * 1.29, w = 6 + r.nextDouble() * 55 * (1 - i / 119);
      c.drawLine(
        Offset(x - w, y),
        Offset(x + w, y),
        Paint()
          ..strokeWidth = 1
          ..color = const Color(0x70ffddad),
      );
    }
    final b = night ? 90.0 : 267.0;
    c.drawPath(
      Path()
        ..moveTo(b, 288)
        ..lineTo(b + 34, 288)
        ..lineTo(b + 26, 294)
        ..lineTo(b + 5, 294)
        ..close(),
      Paint()..color = const Color(0xff112533),
    );
    c.drawPath(
      Path()
        ..moveTo(b + 15, 249)
        ..lineTo(b + 15, 285)
        ..lineTo(b, 285)
        ..close()
        ..moveTo(b + 17, 244)
        ..lineTo(b + 17, 285)
        ..lineTo(b + 31, 285)
        ..close(),
      Paint()..color = const Color(0xfff3e4ca),
    );
  }

  void _sea(Canvas c) {
    c.drawRect(
      full,
      _linear([0xfff4bc91, 0xffffde9f, 0xff84c8b9, 0xff008690], from: Alignment.topCenter, to: Alignment.bottomCenter),
    );
    c.drawCircle(const Offset(165, 136), 84, Paint()..color = const Color(0xffffefce));
    for (int i = 0; i < 48; i++) {
      final y = 184 + i * 5.5;
      final p =
          Path()
            ..moveTo(-4, y)
            ..cubicTo(133, y - 31 + i * 1.8, 262, y + 52 - i * 3, 410, y - 26 + i * 1.1);
      c.drawPath(
        p,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = const Color(0xffffe7b6),
      );
      p.lineTo(410, 465);
      p.lineTo(-4, 465);
      c.drawPath(p, Paint()..color = Color.lerp(const Color(0xff56c0b0), const Color(0xff072b44), i / 48)!);
    }
  }

  void _prism(Canvas c) {
    c.drawRect(full, _linear([0xff311c48, 0xff323b78, 0xffe48099]));
    c.translate(195, 215);
    for (int i = 0; i < 28; i++) {
      c.rotate(.082);
      final rect = Rect.fromCenter(center: Offset(i * 1.1, 0), width: 300 - i * 7, height: 300 - i * 6);
      c.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(6)),
        _linear([0xffffa9af, 0xffd95fa6, 0xff3c3779, 0xff13244d], rect: rect),
      );
    }
  }

  void _petals(Canvas c) {
    c.drawRect(full, _linear([0xffdf4636, 0xfffda961, 0xffffd5a4]));
    c.translate(200, 200);
    for (int i = 0; i < 27; i++) {
      c.rotate(.233);
      final rect = Rect.fromCenter(center: const Offset(0, 91), width: 85, height: 185);
      c.drawOval(rect, _linear([0xaaffeed5, 0xbaff8863, 0xefff3840], rect: rect));
    }
    c.drawCircle(Offset.zero, 34, Paint()..color = const Color(0xff771d24));
  }
}
