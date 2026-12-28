part of 'music_room.dart';

typedef _Tones = ({Color a, Color b, Color c, Color d});
_Tones _swatches(int a, int b, int c, int d) => (a: Color(a), b: Color(b), c: Color(c), d: Color(d));

_Tones _palette(String title, String id) {
  if (id == 'home') return _swatches(0xff8e474f, 0xff5b518a, 0xff1e5160, 0xff794638);
  if (id == 'browse') return _swatches(0xff48414c, 0xff2b303a, 0xff25242a, 0xff30363d);
  if (id == 'likes' || id == 'connect' || id == 'renew') {
    return _swatches(0xffbd344d, 0xff89214c, 0xff5a1b39, 0xffed7856);
  }
  if (id == 'fm') return _swatches(0xff229990, 0xff117fa3, 0xff14286d, 0xff58bbaf);
  if (id == 'daily') return _swatches(0xff5248be, 0xff52307a, 0xffa23978, 0xffee8e56);
  return switch (title) {
    '晨雾' => _swatches(0xffe99775, 0xffae6452, 0xff27404e, 0xffefd498),
    '环行' => _swatches(0xff59309b, 0xff393f93, 0xff2b233c, 0xffce617d),
    '雨后' => _swatches(0xff257d79, 0xff21465e, 0xff142c34, 0xff7cbfbc),
    _ => switch (_edition(title)) {
      0 || 3 => _swatches(0xff659c90, 0xff1a5359, 0xff1f3445, 0xffdbac7e),
      1 => _swatches(0xff64929c, 0xffdb7e54, 0xff193b48, 0xffddb487),
      2 || 4 => _swatches(0xff5762c5, 0xff813478, 0xff282456, 0xfff4979d),
      _ => _swatches(0xfff8744a, 0xffb93135, 0xff521332, 0xfff8ab68),
    },
  };
}

// Sample the same resized network entry as the visible artwork.
String? _coverResource(String? uri, {required bool large}) =>
    large && uri != null ? uri.replaceFirst('?param=480y480', '?param=720y720') : uri;

extension _MusicAtmosphere on MusicRoomState {
  Widget _wash(List<_ShelfRow>? rows) {
    var title = '', id = 'browse';
    String? uri;
    if (_player && _deck.current != null) {
      final song = _page == _Page.queue ? _deck.songs.elementAtOrNull(_cursor) ?? _deck.current! : _deck.current!;
      title = song.local?.title ?? (song.album.isEmpty ? song.title : song.album);
      uri = song.cover;
      id = '';
    } else if (_page == _Page.album && _album != null) {
      title = _album!.title;
      uri = _album!.cover;
      id = _album!.id;
    } else if (_live && !_rail) {
      final item = rows?.elementAtOrNull(_row)?.cards.elementAtOrNull(_col);
      if (item != null) {
        title = item.title;
        id = item.id;
        uri = item.cover;
      }
    } else if (_section == 2) {
      id = 'home';
    }
    uri = _coverResource(uri, large: rows == null && _page != _Page.queue);
    if (id == 'local' && _locals.isNotEmpty) title = _locals.first.title;
    return _ToneWash(
      key: ValueKey(('ambient', _accounts.generation)),
      image: _live ? uri : null,
      base: _palette(title, id),
      level:
          _player
              ? 2
              : _page == _Page.album
              ? 1
              : 0,
      clock: _deck.position,
      motion: _motion && _live,
      flowing: _live && _deck.playing && _player && _sheet == _Sheet.none && !_listening && _page != _Page.queue,
    );
  }
}

/// Four spatially distinct colours sampled from the existing resized image.
/// All gradient work happens only when the artwork or screen changes. A
/// presentation frame draws at most two 120 x 72 textures.
class _ToneWash extends StatefulWidget {
  const _ToneWash({
    super.key,
    required this.image,
    required this.base,
    required this.level,
    required this.clock,
    required this.motion,
    required this.flowing,
  });
  final String? image;
  final _Tones base;
  final int level;
  final ValueNotifier<Duration> clock;
  final bool motion, flowing;
  @override
  State<_ToneWash> createState() => _ToneWashState();
}

class _ToneWashState extends State<_ToneWash> with TickerProviderStateMixin {
  final _tones = <String, _Tones>{};
  Timer? _wait;
  ImageStream? _stream;
  ImageStreamListener? _listener;
  int _ticket = 0;
  late final _fade = AnimationController(vsync: this, duration: const Duration(milliseconds: 560), value: 1);
  late final _flow = AnimationController.unbounded(vsync: this);
  late final _art = _FieldPainter(_fade, _flow);
  @override
  void initState() {
    super.initState();
    widget.clock.addListener(_tick);
    _watch(first: true);
  }

  @override
  void didUpdateWidget(_ToneWash old) {
    super.didUpdateWidget(old);
    if (old.clock != widget.clock) {
      old.clock.removeListener(_tick);
      widget.clock.addListener(_tick);
    }
    if (old.image != widget.image ||
        old.base != widget.base ||
        old.level != widget.level ||
        old.motion != widget.motion) {
      _watch();
    }
    if (!widget.motion) {
      _fade.value = 1;
      _flow.value = 0;
    }
    if (!widget.flowing) _flow.stop();
  }

  int _last = -1;
  void _tick() {
    if (!widget.motion || !widget.flowing) return;
    final s = widget.clock.value.inSeconds;
    if (s == _last) return;
    _last = s;
    // Bound the shift after seeks. There is no motion timer at rest.
    _flow.animateTo(_flow.value + .175, duration: const Duration(milliseconds: 1150));
  }

  void _release() {
    _wait?.cancel();
    final listener = _listener;
    if (listener != null) _stream?.removeListener(listener);
    _listener = null;
    _stream = null;
  }

  void _apply(_Tones tones, {bool first = false}) {
    if (_art.install(tones, widget.level, _fade.value)) {
      if (!widget.motion || first) {
        _fade.value = 1;
      } else {
        _fade.forward(from: 0);
      }
    }
  }

  void _watch({bool first = false}) {
    _release();
    final ticket = ++_ticket, uri = widget.image;
    if (first || widget.level > 0 || !widget.motion) _apply(_tones[uri] ?? widget.base, first: first);
    if (uri == null && (first || widget.level > 0 || !widget.motion)) return;
    _wait = Timer(widget.level == 0 ? const Duration(milliseconds: 174) : Duration.zero, () {
      if (!mounted || _ticket != ticket) return;
      if (uri == null) {
        _apply(widget.base);
        return;
      }
      if (_tones[uri] case final tone?) {
        _apply(tone);
        return;
      }
      final stream =
          _stream = ResizeImage.resizeIfNeeded(
            uri.contains('?param=720y720') ? 720 : 480,
            null,
            NetworkImage(uri),
          ).resolve(createLocalImageConfiguration(context));
      stream.addListener(
        _listener = ImageStreamListener(
          (frame, _) {
            _release();
            unawaited(_sample(frame, uri, ticket));
          },
          onError: (Object _, StackTrace? _) {
            _release();
            if (mounted && ticket == _ticket) _apply(widget.base);
          },
        ),
      );
    });
  }

  Future<void> _sample(ImageInfo info, String uri, int ticket) async {
    ui.Picture? picture;
    ui.Image? tile;
    try {
      final image = info.image, record = ui.PictureRecorder();
      Canvas(record).drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        const Rect.fromLTWH(0, 0, 10, 10),
        Paint()..filterQuality = FilterQuality.medium,
      );
      picture = record.endRecording();
      tile = await picture.toImage(10, 10);
      final pixels = await tile.toByteData();
      if (!mounted || ticket != _ticket || pixels == null) return;
      Color region(int x, int y) {
        double r = 0, g = 0, b = 0, total = 0;
        for (int j = y; j < y + 5; j++) {
          for (int i = x; i < x + 5; i++) {
            final off = (j * 10 + i) * 4,
                red = pixels.getUint8(off),
                green = pixels.getUint8(off + 1),
                blue = pixels.getUint8(off + 2);
            final k = (8 + math.max(red, math.max(green, blue)) - math.min(red, math.min(green, blue))).toDouble();
            r += k * red;
            g += k * green;
            b += k * blue;
            total += k;
          }
        }
        final h = HSLColor.fromColor(
          Color.fromARGB(255, (r / total).round(), (g / total).round(), (b / total).round()),
        );
        return h
            .withLightness(h.lightness.clamp(.16, .69))
            .withSaturation((h.saturation * 1.12).clamp(.0, .85))
            .toColor();
      }

      final result = (a: region(0, 0), b: region(5, 0), c: region(5, 5), d: region(0, 5));
      if (_tones.length >= 24) _tones.remove(_tones.keys.first);
      _tones[uri] = result;
      _apply(result);
    } on Object {
      /* Keep the last usable artwork when a decode fails. */
    } finally {
      tile?.dispose();
      picture?.dispose();
      info.dispose();
    }
  }

  @override
  void dispose() {
    widget.clock.removeListener(_tick);
    _release();
    _art.release();
    _fade.dispose();
    _flow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RepaintBoundary(child: CustomPaint(painter: _art, willChange: widget.flowing && widget.motion));
}

class _FieldPainter extends CustomPainter {
  _FieldPainter(this.fade, this.flow) : super(repaint: Listenable.merge([fade, flow]));
  final Animation<double> fade, flow;
  ui.Image? _front, _back;
  (_Tones, int)? _source;
  bool install(_Tones tones, int level, double blend) {
    if (_source == (tones, level)) return false;
    _source = (tones, level);
    final rec = ui.PictureRecorder(), c = Canvas(rec);
    const rect = Rect.fromLTWH(0, 0, 120, 72);
    c.drawColor(const Color(0xff101013), BlendMode.src);
    void light(double x, double y, double radius, Color color, double amount) {
      final r = Rect.fromCircle(center: Offset(x, y), radius: radius);
      c.drawRect(
        rect,
        Paint()
          ..shader = RadialGradient(
            stops: const [0, .45, 1],
            colors: [color.withValues(alpha: amount), color.withValues(alpha: amount * .59), color.withAlpha(0)],
          ).createShader(r),
      );
    }

    final power =
        level == 2
            ? .93
            : level == 1
            ? .64
            : .32;
    light(28, 16, 72, tones.a, power);
    light(85, 6, 63, tones.b, power * .8);
    light(102, 58, 69, tones.c, power);
    light(4, 44, 62, tones.d, power * .83);
    light(59, 71, 39, tones.c, power * .69);
    light(65, 37, 38, tones.a, power * .34);
    c.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0, .45, 1],
          colors:
              level < 2
                  ? const [Color(0x0a111116), Color(0x41111116), Color(0xce0a0a0d)]
                  : const [Color(0x300e0c0f), Color(0x380f0b0f), Color(0x960a090d)],
        ).createShader(rect),
    );
    final p = rec.endRecording();
    // A second selection can arrive before the first crossfade has
    // finished. Resume from the presented colour, never a hidden target.
    if (blend < 1 && _back != null && _front != null) {
      final mix = ui.PictureRecorder();
      Canvas(mix)
        ..drawImage(_back!, Offset.zero, Paint())
        ..drawImage(
          _front!,
          Offset.zero,
          Paint()..color = Colors.white.withValues(alpha: Curves.easeInOut.transform(blend)),
        );
      final frame = mix.endRecording();
      _front!.dispose();
      _front = frame.toImageSync(120, 72);
      frame.dispose();
    }
    _back?.dispose();
    _back = _front;
    _front = p.toImageSync(120, 72);
    p.dispose();
    return true;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final v = flow.value;
    final from = Rect.fromLTWH(6 + 5 * math.sin(v), 4 + 3 * math.sin(v * .68), 108, 64);
    final to = Offset.zero & size;
    final paint = Paint()..filterQuality = FilterQuality.low;
    if (fade.value < 1 && _back != null) {
      canvas.drawImageRect(_back!, from, to, paint);
      paint.color = Colors.white.withValues(alpha: Curves.easeInOut.transform(fade.value));
    }
    if (_front != null) canvas.drawImageRect(_front!, from, to, paint);
  }

  void release() {
    _front?.dispose();
    _back?.dispose();
  }

  @override
  bool shouldRepaint(_FieldPainter old) => old != this;
}
