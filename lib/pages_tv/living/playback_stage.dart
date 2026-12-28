import 'dart:async';
import 'package:flutter/material.dart';

import 'activity.dart';
import 'art.dart';
import 'motion.dart';

/// A single opaque cover stays above the platform view from resolution through
/// decoder handoff. It never fetches or decodes extra artwork during startup.
class PlaybackStage extends StatefulWidget {
  const PlaybackStage({
    super.key,
    required this.title,
    this.episode = '',
    this.art = '',
    this.failure,
    this.actions = const [],
    this.selected = 0,
    this.notice,
    this.switching = false,
    this.elapsed = Duration.zero,
  });
  final String title, episode, art;
  final String? failure, notice;
  final List<({String label, VoidCallback run})> actions;
  final int selected;
  final bool switching;
  final Duration elapsed;

  @override
  State<PlaybackStage> createState() => _PlaybackStageState();
}

class _PlaybackStageState extends State<PlaybackStage> {
  ImageProvider<Object>? _resident;
  Timer? _delay, _longDelay;
  bool _long = false;
  bool _waiting = false;
  @override
  void initState() {
    super.initState();
    _arm();
  }

  void _arm() {
    _delay?.cancel();
    _longDelay?.cancel();
    final delay = Duration(seconds: widget.switching ? 2 : 5);
    _long = widget.elapsed >= delay;
    if (!_long && widget.failure == null) {
      _longDelay = Timer(delay - widget.elapsed, () {
        if (mounted) setState(() => _long = true);
      });
    }
    _waiting = widget.elapsed >= const Duration(milliseconds: 400);
    if (widget.failure == null && !_waiting) {
      _delay = Timer(const Duration(milliseconds: 400) - widget.elapsed, () {
        if (mounted) setState(() => _waiting = true);
      });
    }
  }

  @override
  void didUpdateWidget(PlaybackStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.failure != widget.failure ||
        oldWidget.episode != widget.episode ||
        oldWidget.switching != widget.switching) {
      _arm();
    }
    if (oldWidget.art != widget.art) {
      _resident = null;
      if (widget.art.isNotEmpty) unawaited(_reuse(widget.art));
    }
  }

  @override
  void dispose() {
    _delay?.cancel();
    _longDelay?.cancel();
    super.dispose();
  }

  Widget _button(int i) {
    final action = widget.actions[i];
    final active = i == widget.selected;
    return Semantics(
      button: true,
      focused: active,
      child: GestureDetector(
        onTap: action.run,
        child: TvGlass(
          bright: active,
          tint: active ? const Color(0xfff7f8fa) : const Color(0xa4393b42),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
          child: Text(action.label, style: type(TvType.action, bold: true, color: active ? ink : Colors.white)),
        ),
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_resident == null && widget.art.isNotEmpty) {
      unawaited(_reuse(widget.art));
    }
  }

  Future<void> _reuse(String path) async {
    final provider = visualProvider(path, width: 1920);
    try {
      final status = await provider.obtainCacheStatus(configuration: createLocalImageConfiguration(context));
      if (!mounted || path != widget.art || !(status?.keepAlive ?? false) || (status?.pending ?? false)) return;
      setState(() => _resident = provider);
    } on Object {
      // An unavailable image cannot delay or abort playback.
    }
  }

  @override
  Widget build(BuildContext context) {
    final failed = widget.failure != null;
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final label = widget.switching ? '正在恢复播放' : '正在准备播放';
    final episode = widget.episode.trim();
    return ColoredBox(
      color: const Color(0xff07090d),
      child: DefaultTextStyle(
        style: type(15).copyWith(decoration: TextDecoration.none),
        child: Stack(
          fit: StackFit.expand,
          children: [
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: Alignment(0, -.34),
                  radius: .87,
                  colors: [Color(0xff232d3a), Color(0xff10151e), Color(0xff07090d)],
                ),
              ),
            ),
            if (_resident case final image?)
              RepaintBoundary(
                child: Image(
                  image: image,
                  excludeFromSemantics: true,
                  fit: BoxFit.cover,
                  color: const Color(0xcf030509),
                  colorBlendMode: BlendMode.srcOver,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 86),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.title.isNotEmpty)
                      Text(
                        widget.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: type(30, bold: true),
                      ),
                    if (episode.isNotEmpty && episode != widget.title && episode != '正片') ...[
                      const SizedBox(height: 7),
                      Text(episode, maxLines: 1, overflow: TextOverflow.ellipsis, style: type(16, color: muted)),
                    ],
                    const SizedBox(height: 24),
                    if (failed) ...[
                      Text(
                        widget.failure!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: type(18, bold: true),
                      ),
                      if (widget.actions.isNotEmpty) ...[
                        const SizedBox(height: 22),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < widget.actions.length; i++) ...[
                              if (i > 0) const SizedBox(width: 12),
                              _button(i),
                            ],
                          ],
                        ),
                      ],
                    ] else
                      SizedBox(
                        height: 30,
                        child: Center(
                          child:
                              reduced || _long
                                  ? Text(label, style: type(15, color: muted))
                                  : _waiting
                                  ? TvActivity(label: label, size: 27)
                                  : null,
                        ),
                      ),
                    if (widget.notice case final notice?) ...[
                      const SizedBox(height: 16),
                      Text(
                        notice,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: type(14, color: muted),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Don't turn a brief decoder hiccup into an on-screen flash. Keep the
/// last decoded picture visible, even if the stream needs a longer refill.
class PlaybackBuffer extends StatefulWidget {
  const PlaybackBuffer({super.key, this.hint});
  final String? hint;
  @override
  State<PlaybackBuffer> createState() => _PlaybackBufferState();
}

class _PlaybackBufferState extends State<PlaybackBuffer> {
  Timer? _delay;
  bool _visible = false;
  @override
  void initState() {
    super.initState();
    _delay = Timer(const Duration(milliseconds: 420), () {
      if (mounted) setState(() => _visible = true);
    });
  }

  @override
  void dispose() {
    _delay?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    final hint = widget.hint?.trim();
    return IgnorePointer(
      child: Center(
        child: TvGlass(
          radius: 28,
          tint: const Color(0xb2101115),
          padding: const EdgeInsets.all(13),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const TvActivity(label: '正在缓冲'),
              if (hint != null && hint.isNotEmpty) ...[
                const SizedBox(width: 10),
                Flexible(child: Text(hint, maxLines: 1, overflow: TextOverflow.ellipsis, style: type(15))),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
