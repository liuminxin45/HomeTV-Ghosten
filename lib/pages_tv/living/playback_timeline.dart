part of 'clip_player.dart';

String _playTime(Duration time) {
  final seconds = time.isNegative ? 0 : time.inSeconds;
  final hours = seconds ~/ 3600;
  String pair(int n) => n.toString().padLeft(2, '0');
  return '${hours == 0 ? '' : '$hours:'}${pair(seconds ~/ 60 % 60)}:${pair(seconds % 60)}';
}

/// One outstanding native read per player. Continuous key repeats replace
/// just the pending target. Only display an image for the current time.
class _Preview extends StatefulWidget {
  const _Preview(this.source, this.position);
  final Uri? source;
  final Duration position;

  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  static const _channel = MethodChannel('living/preview');
  static int _sequence = 0;
  final int _token = ++_sequence;
  MemoryImage? _frame;
  Timer? _timer, _deadline;
  bool _fetching = false;
  bool _unsupported = false;

  @override
  void initState() {
    super.initState();
    _request();
  }

  @override
  void didUpdateWidget(_Preview previous) {
    super.didUpdateWidget(previous);
    if (previous.source != widget.source || previous.position != widget.position) {
      _drop();
      _request();
    }
  }

  void _drop() {
    final image = _frame;
    _frame = null;
    if (image != null) unawaited(image.evict());
  }

  void _request() {
    final url = widget.source;
    if (url == null || _unsupported || _fetching || _timer != null) return;
    // Bound decoder work even when touch input arrives at the display rate.
    _timer = Timer(const Duration(milliseconds: 95), () async {
      _timer = null;
      final at = widget.position;
      _fetching = true;
      _deadline = Timer(const Duration(milliseconds: 2600), () {
        _unsupported = true;
        unawaited(_cancel());
      });
      try {
        final data = await _channel.invokeMethod<Uint8List>('frame', {
          'source': url.toString(),
          'ms': at.inMilliseconds,
          'token': _token,
        });
        if (!mounted || _unsupported) return;
        if (data != null &&
            data.isNotEmpty &&
            data.length <= 256 * 1024 &&
            at == widget.position &&
            url == widget.source) {
          setState(() => _frame = MemoryImage(data));
        }
      } on Exception {
        // No native decoder, a timeout or an unsupported media container.
        // Time-only seeking must remain available.
        _unsupported = true;
        if (mounted) unawaited(_cancel());
      } finally {
        _deadline?.cancel();
        _fetching = false;
        if (mounted && (at != widget.position || url != widget.source)) _request();
      }
    });
  }

  Future<void> _cancel() async {
    try {
      await _channel.invokeMethod<void>('cancel', {'token': _token});
    } on Exception {
      // Method may not be registered on non-Android test hosts.
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _deadline?.cancel();
    if (_fetching) unawaited(_cancel());
    _drop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: TvGlass(
      radius: 11,
      tint: const Color(0xe7101219),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_frame case final image?)
              ClipRRect(
                borderRadius: BorderRadius.circular(7),
                child: Image(
                  image: image,
                  width: 152,
                  height: 85.5,
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.low,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
              child: Text(_playTime(widget.position), style: type(14, bold: true)),
            ),
          ],
        ),
      ),
    ),
  );
}

class _Timeline extends StatelessWidget {
  const _Timeline({
    required this.player,
    required this.source,
    required this.preview,
    required this.drag,
    required this.commit,
    required this.cancel,
  });
  final PlayerController<String> player;
  final Uri? source;
  final ValueNotifier<Duration?> preview;
  final ValueChanged<Duration> drag;
  final VoidCallback commit, cancel;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: ListenableBuilder(
      listenable: Listenable.merge([player.duration, player.position, player.bufferedPosition, preview]),
      builder: (context, _) {
        final total = player.duration.value;
        final length = total.inMilliseconds;
        final target = preview.value;
        final at = target ?? player.position.value;
        double fraction(Duration value) => length <= 0 ? 0 : (value.inMilliseconds / length).clamp(0, 1);
        final percent = fraction(at);
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: LayoutBuilder(
            builder: (context, box) {
              void update(double x) {
                if (length > 0 && box.maxWidth > 0) {
                  drag(Duration(milliseconds: (length * (x / box.maxWidth).clamp(0, 1)).round()));
                }
              }

              return Stack(
                clipBehavior: Clip.none,
                children: [
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (event) {
                          update(event.localPosition.dx);
                          commit();
                        },
                        onHorizontalDragStart: (event) => update(event.localPosition.dx),
                        onHorizontalDragUpdate: (event) => update(event.localPosition.dx),
                        onHorizontalDragEnd: (_) => commit(),
                        onHorizontalDragCancel: cancel,
                        child: SizedBox(
                          height: 26,
                          width: double.infinity,
                          child: Stack(
                            alignment: Alignment.centerLeft,
                            children: [
                              for (final (w, color) in [
                                (1.0, const Color(0x45ffffff)),
                                (fraction(player.bufferedPosition.value), const Color(0x55ffffff)),
                                (percent, Colors.white),
                              ])
                                FractionallySizedBox(
                                  widthFactor: w,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(4)),
                                    child: SizedBox(height: target == null ? 4 : 6),
                                  ),
                                ),
                              if (target != null)
                                Positioned(
                                  left: percent * (box.maxWidth - 12),
                                  child: const DecoratedBox(
                                    decoration: BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                                    child: SizedBox.square(dimension: 12),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(_playTime(at), style: type(13)),
                          Text(length > 0 ? '−${_playTime(total - at)}' : '—', style: type(13, color: muted)),
                        ],
                      ),
                    ],
                  ),
                  if (target != null)
                    Positioned(
                      bottom: 100,
                      left: (percent * box.maxWidth - 80).clamp(0.0, box.maxWidth - 160),
                      width: 160,
                      child: _Preview(source, target),
                    ),
                ],
              );
            },
          ),
        );
      },
    ),
  );
}
