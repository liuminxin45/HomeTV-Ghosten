part of 'music_room.dart';

const _soft = Color(0xb5ffffff), _dim = Color(0x94ffffff), _glass = Color(0x21ffffff), _ink = Color(0xff131319);
const _rose = Color(0xffff5468);
const _settle = Cubic(.19, .84, .25, 1);

/// The music hierarchy needs the intermediate stops between caption and
/// section title. Keep the TV font fallback chain and tabular numerals.
TextStyle _musicType(double size, {Color color = Colors.white, bool bold = false, double height = 1.22}) {
  return type(size, color: color, bold: bold).copyWith(
    fontSize: size,
    fontWeight: bold ? (size >= 20 ? FontWeight.w700 : FontWeight.w600) : FontWeight.w400,
    height: height,
    letterSpacing:
        size >= 24
            ? -.72
            : size >= 16
            ? -.23
            : 0,
  );
}

Widget _label(
  String s,
  double size, {
  bool bold = false,
  Color color = Colors.white,
  int lines = 1,
  TextAlign align = TextAlign.left,
}) => Text(
  s,
  maxLines: lines,
  overflow: TextOverflow.ellipsis,
  textAlign: align,
  style: _musicType(size, bold: bold, color: color),
);

enum _Mark {
  search,
  home,
  grid,
  library,
  wave,
  play,
  pause,
  more,
  heart,
  liked,
  lyrics,
  queue,
  info,
  shuffle,
  repeat,
  once,
  plus,
  addUser,
  note,
  manage,
  refresh,
  check,
  chevron,
  scan,
  confirmed,
}

class _Symbol extends StatelessWidget {
  const _Symbol(this.kind, {this.size = 21, this.color = Colors.white});
  final _Mark kind;
  final Color color;
  final double size;
  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: _SymbolPainter(kind, color));
}

Path _heartPath() =>
    Path()
      ..moveTo(12, 21.25)
      ..cubicTo(10.7, 20.6, 2.1, 14.7, 2.1, 8.5)
      ..cubicTo(2.1, 2.4, 9.2, 1.3, 12, 5.9)
      ..cubicTo(14.8, 1.3, 21.9, 2.4, 21.9, 8.5)
      ..cubicTo(21.9, 14.7, 13.3, 20.6, 12, 21.25)
      ..close();

class _SymbolPainter extends CustomPainter {
  const _SymbolPainter(this.kind, this.color);
  final _Mark kind;
  final Color color;
  @override
  void paint(Canvas c, Size size) {
    c.save();
    c.scale(size.width / 24);
    final fill = Paint()..color = color;
    final line =
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = 1.85;
    void stroke(Path path) => c.drawPath(path, line);
    void segment(double x, double y, double u, double v) => c.drawLine(Offset(x, y), Offset(u, v), line);
    void bar(double x, double y, double w, double h, [double r = 1.2]) =>
        c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(r)), fill);
    void head(double x, double y) {
      stroke(
        Path()
          ..moveTo(x - 3, y - 3)
          ..lineTo(x, y)
          ..lineTo(x - 3, y + 3),
      );
    }

    switch (kind) {
      case _Mark.home:
        stroke(
          Path()
            ..moveTo(1.7, 10.6)
            ..lineTo(10.8, 2.95)
            ..quadraticBezierTo(12, 2, 13.2, 2.95)
            ..lineTo(22.3, 10.6)
            ..moveTo(4, 8.8)
            ..lineTo(4, 19)
            ..quadraticBezierTo(4, 21, 6, 21)
            ..lineTo(10, 21)
            ..lineTo(10, 14.5)
            ..lineTo(14, 14.5)
            ..lineTo(14, 21)
            ..lineTo(18, 21)
            ..quadraticBezierTo(20, 21, 20, 19)
            ..lineTo(20, 8.8),
        );
      case _Mark.search:
        c.drawCircle(const Offset(10.3, 10.2), 7.2, line);
        segment(15.6, 15.5, 21.4, 21.3);
      case _Mark.grid:
        for (final x in [2.8, 13.8]) {
          for (final y in [2.8, 13.8]) {
            c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y, 7.4, 7.4), const Radius.circular(2)), line);
          }
        }
      case _Mark.library:
        segment(7.8, 2.4, 16.2, 2.4);
        segment(5.1, 5.8, 18.9, 5.8);
        c.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(2.3, 9, 19.4, 12.6), const Radius.circular(3)), line);
        c.drawOval(const Rect.fromLTWH(9, 15.3, 5, 3.6), fill);
        bar(12.4, 11.6, 1.6, 5.4);
        bar(12.7, 11.5, 3.5, 2);
      case _Mark.wave:
        for (final (i, h) in const [5.0, 12.0, 19.0, 10.5, 15.0, 6.0].indexed) {
          bar(1.2 + 3.85 * i, 12 - h / 2, 2.25, h);
        }
      case _Mark.play:
        c.drawPath(
          Path()
            ..moveTo(5, 4.3)
            ..quadraticBezierTo(5, 1.7, 7.4, 3.1)
            ..lineTo(20, 10.5)
            ..quadraticBezierTo(22.2, 12, 20, 13.5)
            ..lineTo(7.4, 20.9)
            ..quadraticBezierTo(5, 22.3, 5, 19.7)
            ..close(),
          fill,
        );
      case _Mark.pause:
        bar(5, 3.2, 5, 17.6);
        bar(14, 3.2, 5, 17.6);
      case _Mark.more:
        for (final x in [5.0, 12.0, 19.0]) {
          c.drawCircle(Offset(x, 12), 1.95, fill);
        }
      case _Mark.heart:
      case _Mark.liked:
        c.drawPath(_heartPath(), kind == _Mark.heart ? line : fill);
      case _Mark.lyrics:
        stroke(
          Path()
            ..moveTo(6, 3)
            ..lineTo(18, 3)
            ..quadraticBezierTo(22, 3, 22, 7)
            ..lineTo(22, 14)
            ..quadraticBezierTo(22, 18, 18, 18)
            ..lineTo(12, 18)
            ..lineTo(7, 22)
            ..lineTo(7, 18)
            ..lineTo(6, 18)
            ..quadraticBezierTo(2, 18, 2, 14)
            ..lineTo(2, 7)
            ..quadraticBezierTo(2, 3, 6, 3)
            ..close(),
        );
        for (final x in [7.0, 13.0]) {
          bar(x, 7.4, 4, 4);
          stroke(
            Path()
              ..moveTo(x + 3, 10)
              ..quadraticBezierTo(x + 3, 12.6, x + .6, 13.7),
          );
        }
      case _Mark.queue:
        for (final y in [5.0, 12.0, 19.0]) {
          segment(9.1, y, 21.3, y);
          c.drawCircle(Offset(3.7, y), 1.49, fill);
        }
      case _Mark.info:
        c.drawCircle(const Offset(12, 12), 9.3, line);
        c.drawCircle(const Offset(12, 7.35), 1.32, fill);
        segment(10.8, 11.1, 12.1, 11.1);
        segment(12.1, 11.1, 12.1, 16.7);
        segment(10.6, 16.7, 13.4, 16.7);
      case _Mark.shuffle:
        stroke(
          Path()
            ..moveTo(2.2, 6)
            ..cubicTo(11, 5, 11, 19, 18, 18)
            ..lineTo(21, 18)
            ..moveTo(2.2, 18)
            ..cubicTo(6.1, 18, 7, 16, 9, 13.8)
            ..moveTo(13.8, 9.4)
            ..cubicTo(16, 6, 17, 6, 21, 6),
        );
        head(21.3, 6);
        head(21.3, 18);
      case _Mark.repeat:
      case _Mark.once:
        for (int i = 0; i < 2; i++) {
          stroke(
            Path()
              ..moveTo(3, 13)
              ..lineTo(3, 10)
              ..quadraticBezierTo(3, 5.6, 7.5, 5.6)
              ..lineTo(18.2, 5.6),
          );
          head(18.2, 5.6);
          c.translate(24, 24);
          c.rotate(math.pi);
        }
        if (kind == _Mark.once) {
          segment(10.6, 10.3, 12.3, 9);
          segment(12.3, 9, 12.3, 15);
        }
      case _Mark.plus:
        segment(12, 3, 12, 21);
        segment(3, 12, 21, 12);
      case _Mark.addUser:
        c.drawCircle(const Offset(10.5, 7), 4.1, line);
        stroke(
          Path()
            ..moveTo(1.9, 20.1)
            ..cubicTo(2.2, 12.6, 13.5, 12.9, 15.1, 15.2)
            ..moveTo(2, 20.1)
            ..lineTo(13, 20.1),
        );
        segment(19.2, 13.5, 19.2, 20.5);
        segment(15.7, 17, 22.7, 17);
      case _Mark.note:
        c.drawPath(
          Path()
            ..moveTo(8, 5)
            ..lineTo(20, 2.5)
            ..lineTo(20, 15.5)
            ..lineTo(18, 15.5)
            ..lineTo(18, 7.1)
            ..lineTo(10, 8.8)
            ..lineTo(10, 18.1)
            ..lineTo(8, 18.1)
            ..close(),
          fill,
        );
        c.drawOval(const Rect.fromLTWH(3, 15.5, 7, 5.7), fill);
        c.drawOval(const Rect.fromLTWH(13, 13, 7, 5.7), fill);
      case _Mark.manage:
        for (final (i, y) in [5.0, 12.0, 19.0].indexed) {
          final x = i == 1 ? 16.0 : 8.0;
          segment(2.5, y, x - 2.1, y);
          segment(x + 2.1, y, 21.5, y);
          c.drawCircle(Offset(x, y), 2.1, line);
        }
      case _Mark.refresh:
        c.drawArc(const Rect.fromLTWH(3.7, 3.7, 16.6, 16.6), -.45, math.pi * 1.84, false, line);
        stroke(
          Path()
            ..moveTo(13.8, 8.4)
            ..lineTo(20, 8.4)
            ..lineTo(20, 2.2),
        );
      case _Mark.scan:
        for (final (x, y) in const [(3.0, 3.0), (14.0, 3.0), (3.0, 14.0)]) {
          c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y, 7, 7), const Radius.circular(1.6)), line);
          bar(x + 2.45, y + 2.45, 2.1, 2.1, .35);
        }
        bar(13, 13, 3, 3, .4);
        bar(18, 13, 3, 6, .4);
        bar(13, 18, 5, 3, .4);
      case _Mark.confirmed:
        c.drawCircle(const Offset(12, 12), 9.6, line);
        stroke(
          Path()
            ..moveTo(7.6, 12.5)
            ..lineTo(10.8, 15.5)
            ..lineTo(16.7, 8.9),
        );
      case _Mark.check:
        stroke(
          Path()
            ..moveTo(3.5, 12.3)
            ..lineTo(9.4, 18.1)
            ..lineTo(20.6, 5.9),
        );
      case _Mark.chevron:
        stroke(
          Path()
            ..moveTo(9, 5)
            ..lineTo(15.5, 12)
            ..lineTo(9, 19),
        );
    }
    c.restore();
  }

  @override
  bool shouldRepaint(_SymbolPainter old) => kind != old.kind || color != old.color;
}

/// Stationary, cropped edge reflections. Only the modal panel samples
/// pixels underneath it. The rail already sits on defocused artwork.
class _Pane extends StatelessWidget {
  const _Pane({required this.child, this.modal = false, this.radius = 29});
  final Widget child;
  final bool modal;
  final double radius;
  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    final body = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: r,
        gradient: LinearGradient(
          begin: const Alignment(-.7, -1.15),
          end: const Alignment(.55, 1.2),
          stops: const [0, .39, 1],
          colors:
              modal
                  ? const [Color(0xe64b4850), Color(0xf02d2b33), Color(0xf51a1920)]
                  : const [Color(0x426f737a), Color(0x373a3b43), Color(0x65535259)],
        ),
      ),
      child: child,
    );
    return CustomPaint(
      foregroundPainter: GlassEdge(radius),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: r,
          boxShadow: const [BoxShadow(color: Color(0x3c000000), blurRadius: 22, offset: Offset(0, 10))],
        ),
        child: ClipRRect(
          borderRadius: r,
          child:
              modal && TvMotion.glass
                  ? BackdropFilter(filter: ui.ImageFilter.blur(sigmaX: 9, sigmaY: 9), child: body)
                  : body,
        ),
      ),
    );
  }
}

Widget _pill(
  String text,
  bool focus, {
  _Mark? icon,
  Color background = _glass,
  bool selected = false,
  bool pressed = false,
  bool motion = true,
}) {
  final c =
      focus
          ? _ink
          : selected
          ? _rose
          : Colors.white;
  return TvLift(
    focused: focus,
    pressed: pressed,
    scale: 1.045,
    radius: 23,
    rim: false,
    shadow: false,
    motion: motion,
    child: Container(
      height: 39,
      padding: EdgeInsets.symmetric(horizontal: text.isEmpty ? 11 : 17),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        color: focus ? Colors.white : background,
        border: Border.all(color: focus ? Colors.white : const Color(0x17ffffff), width: .65),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (icon != null) _Symbol(icon, size: text.isEmpty ? 17 : 18, color: c),
          if (icon != null && text.isNotEmpty) const SizedBox(width: 6),
          if (text.isNotEmpty) Flexible(child: _label(text, 15.3, bold: true, color: c)),
        ],
      ),
    ),
  );
}
