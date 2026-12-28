part of 'music_room.dart';

extension _MusicVerse on MusicRoomState {
  Widget _words() {
    if (_deck.stamps.isEmpty) {
      if (_deck.plain.isEmpty) return Center(child: _label('暂无歌词', 21, color: _soft));
      return ListView(
        controller: _staticText,
        padding: const EdgeInsets.symmetric(vertical: 27),
        children: [Text(_deck.plain, style: _musicType(24, bold: true, height: 1.64))],
      );
    }
    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (ctx, box) {
          final direction = Directionality.of(ctx), scaler = MediaQuery.textScalerOf(ctx);
          final width = box.maxWidth - (_lyric == null ? 0 : 62);
          final style = _musicType(28, bold: true, height: 1.27);
          return ValueListenableBuilder<int>(
            valueListenable: _deck.lines,
            builder: (_, actual, _) {
              final stamps = _deck.stamps;
              if (stamps.isEmpty) return const SizedBox.shrink();
              final i = (_lyric ?? actual).clamp(0, stamps.length - 1);
              final first = math.max(0, i - 5), last = math.min(stamps.length - 1, i + 6);
              final heights = <int, double>{};
              final tops = <int, double>{};
              final probe = TextPainter(textDirection: direction, textScaler: scaler);
              for (int j = first; j <= last; j++) {
                probe.text = TextSpan(text: _deck.lyrics[stamps[j]], style: style);
                probe.layout(maxWidth: width);
                heights[j] = probe.height;
              }
              probe.dispose();
              tops[i] = math.max(0.0, box.maxHeight * .421 - heights[i]! / 2);
              for (int j = i - 1; j >= first; j--) {
                tops[j] = tops[j + 1]! - heights[j]! - 21;
              }
              for (int j = i + 1; j <= last; j++) {
                tops[j] = tops[j - 1]! + heights[j - 1]! + 21;
              }
              Widget verse(int j) {
                final stamp = stamps[j], distance = (j - i).abs(), text = _deck.lyrics[stamp]!;
                final cues = distance == 0 && _lyric == null ? _deck.cues[stamp] : null;
                final color = switch (distance) {
                  0 => cues == null ? Colors.white : const Color(0x80ffffff),
                  1 => const Color(0x9bffffff),
                  2 => const Color(0x60ffffff),
                  3 => const Color(0x3bffffff),
                  _ => const Color(0x1affffff),
                };
                final line = style.copyWith(
                  foreground:
                      Paint()
                        ..color = color
                        ..maskFilter =
                            distance >= 2 ? MaskFilter.blur(BlurStyle.normal, distance == 2 ? .65 : 1.3) : null,
                );
                return Positioned(
                  key: ValueKey('${_deck.current?.key}:$stamp'),
                  left: 0,
                  top: 0,
                  width: width,
                  height: heights[j],
                  child: TvTween(
                    value: tops[j]!,
                    duration: _ease(_lyric == null ? 315 + math.min(4, distance) * 26 : 175),
                    curve: _settle,
                    builder: (_, v, child) => Transform.translate(offset: Offset(0, v), child: child),
                    child: RepaintBoundary(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          RichText(
                            text: TextSpan(text: text, style: line),
                            textScaler: scaler,
                            textDirection: direction,
                          ),
                          if (cues != null)
                            ClipPath(
                              clipper: _CueClipper(text, cues, _deck.position, style, direction, scaler, width),
                              child: RichText(
                                text: TextSpan(text: text, style: style),
                                textScaler: scaler,
                                textDirection: direction,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              }

              return ClipRect(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    for (int j = first; j <= last; j++) verse(j),
                    if (_lyric != null)
                      Positioned(
                        right: 0,
                        top: tops[i]! + 8,
                        child: _label(_clock(stamps[i] ~/ 1000), 15, color: _soft),
                      ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// Keep shaping, wrapping and BiDi placement identical to the base line.
/// The audio clock repaints this line only. No interpolation on a local
/// wall clock, so pausing, buffering and seeking cannot desynchronise it.
class _CueClipper extends CustomClipper<Path> {
  _CueClipper(this.text, this.cues, this.position, this.style, this.direction, this.scaler, this.width)
    : super(reclip: position) {
    final layout = TextPainter(text: TextSpan(text: text, style: style), textDirection: direction, textScaler: scaler)
      ..layout(maxWidth: width);
    try {
      for (final cue in cues) {
        _boxes.add(layout.getBoxesForSelection(TextSelection(baseOffset: cue.from, extentOffset: cue.to)));
      }
    } finally {
      layout.dispose();
    }
  }
  final String text;
  final List<MusicCue> cues;
  final ValueNotifier<Duration> position;
  final TextStyle style;
  final TextDirection direction;
  final TextScaler scaler;
  final double width;
  final _boxes = <List<ui.TextBox>>[];
  @override
  Path getClip(Size size) {
    final now = position.value.inMilliseconds;
    final path = Path();
    for (final (i, cue) in cues.indexed) {
      if (now < cue.start) break;
      final boxes = _boxes[i];
      final fraction = now >= cue.end ? 1.0 : (now - cue.start) / (cue.end - cue.start);
      var remaining = boxes.fold<double>(0, (w, b) => w + b.right - b.left) * fraction;
      for (final box in boxes) {
        if (remaining <= 0) break;
        final amount = math.min(remaining, box.right - box.left);
        path.addRect(
          Rect.fromLTWH(
            box.direction == TextDirection.ltr ? box.left : box.right - amount,
            box.top - 1,
            amount,
            box.bottom - box.top + 2,
          ),
        );
        remaining -= amount;
      }
    }
    return path;
  }

  @override
  bool shouldReclip(_CueClipper old) =>
      text != old.text ||
      cues != old.cues ||
      position != old.position ||
      style != old.style ||
      direction != old.direction ||
      scaler != old.scaler ||
      width != old.width;
}
