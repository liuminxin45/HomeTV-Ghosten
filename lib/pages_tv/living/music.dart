import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'album.dart';
import 'art.dart';
import 'clip_player.dart';
import 'hold.dart';
import 'library.dart';
import 'motion.dart';
import 'music_editor.dart';
import 'music_library.dart';
import 'playback_browser.dart';
import 'tv_icons.dart';
import 'voice_surface.dart';

export 'music_library.dart' show loadMusicLyrics;

class MusicPage extends StatefulWidget {
  const MusicPage({
    super.key,
    required this.library,
    this.panelFocus,
    this.onHeader,
    this.active = false,
    this.onSelect,
  });
  final void Function(List<MusicTrack>, int, MusicMode)? onSelect;
  final FocusNode? panelFocus;
  final VoidCallback? onHeader;
  final bool active;
  final LivingLibrary library;

  @override
  State<MusicPage> createState() => _MusicPageState();
}

enum _Tool { all, album, artist, mode, add }

class _MusicPageState extends State<MusicPage> {
  late List<MusicTrack> _songs = [for (final work in widget.library.music) MusicTrack.bundled(work, '')];
  late List<MusicTrack> _queue = _songs;
  bool _loading = true;
  bool _unreadable = false;
  bool _busy = false;
  String? _error;
  MusicMode _mode = MusicMode.ordered;
  _Tool? _tool;
  String? _artist;
  String? _album;
  int _index = 0;
  MusicTrack get _song => _queue[_index];

  bool get _embedded => widget.panelFocus != null;
  bool get _active => !_embedded || widget.active;
  Duration get _ease => widget.library.motion ? const Duration(milliseconds: 185) : Duration.zero;
  final _hold = RemoteHold();
  bool _pressed = false;

  void _release() {
    _hold.cancel();
    _pressed = false;
  }

  @override
  void didUpdateWidget(MusicPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) _release();
  }

  void _leave() {
    _release();
    if (_embedded) {
      widget.onHeader?.call();
    } else {
      Navigator.pop(context);
    }
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    if (!widget.library.kids) unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final songs = await readSongs(widget.library.music);
      if (!mounted) return;
      _songs = songs;
      _filter();
      _error = null;
      _unreadable = false;
    } on Object {
      _error = '无法读取加密记录，仍可收听内置歌曲。选择「添加歌曲」重试。';
      _unreadable = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save(List<MusicTrack> next, {MusicTrack? select}) async {
    setState(() => _busy = true);
    try {
      await saveSongs(next);
      if (!mounted) return;
      _songs = next;
      _error = null;
      if (select != null && (_album != null && select.album != _album || _artist != null && select.artist != _artist)) {
        _artist = _album = null;
      }
      _filter();
      _index = select == null ? _index.clamp(0, _queue.length - 1) : _queue.indexOf(select);
      _tool = null;
    } on Object {
      _error = '歌曲未保存，请检查电视存储空间后重试';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _filter() {
    _queue = [
      for (final s in _songs)
        if ((_artist == null || s.artist == _artist) && (_album == null || s.album == _album)) s,
    ];
    if (_queue.isEmpty) {
      _artist = _album = null;
      _queue = _songs;
    }
  }

  Future<String?> _choose(String title, List<String> options, {String? current}) => showDialog<String>(
    context: context,
    builder:
        (ctx) => SimpleDialog(
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: type(20, bold: true)),
          children: [
            for (final option in options)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: TextButton(
                  autofocus: option == (current ?? options.first),
                  style: ButtonStyle(
                    alignment: Alignment.centerLeft,
                    minimumSize: const WidgetStatePropertyAll(Size(306, 42)),
                    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 16)),
                    textStyle: WidgetStatePropertyAll(type(16)),
                    backgroundColor: WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.focused) ? Colors.white : Colors.transparent,
                    ),
                    foregroundColor: WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.focused) ? ink : Colors.white,
                    ),
                  ),
                  onPressed: () => Navigator.pop(ctx, option),
                  child: Text(option, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
          ],
        ),
  );

  Future<void> _select(_Tool tool) async {
    if (_loading || _busy) return;
    setState(() => _tool = tool);
    switch (tool) {
      case _Tool.add:
        if (_unreadable) {
          setState(() => _loading = true);
          await _load();
          if (!mounted || _unreadable) return;
        }
        await _edit();
        return;
      case _Tool.mode:
        const modes = MusicMode.values;
        final choice = await _choose('播放模式', [for (final mode in modes) mode.label], current: _mode.label);
        if (!mounted || choice == null) return;
        setState(() => _mode = modes.firstWhere((m) => m.label == choice));
        return;
      case _Tool.all:
        _artist = _album = null;
      case _Tool.album:
      case _Tool.artist:
        final album = tool == _Tool.album;
        final values = {for (final song in _songs) album ? song.album : song.artist};
        final choice = await _choose(album ? '选择专辑' : '选择歌手', values.toList(), current: album ? _album : _artist);
        if (!mounted || choice == null) return;
        _artist = album ? null : choice;
        _album = album ? choice : null;
    }
    setState(() {
      _filter();
      _index = 0;
      _tool = null;
    });
  }

  Future<void> _edit({MusicTrack? song, bool lyricsOnly = false}) async {
    if (_unreadable) {
      setState(() => _error = '无法读取加密记录，请选择「添加歌曲」重试');
      return;
    }
    final result = await showDialog<MusicTrack>(
      context: context,
      builder: (_) => MusicEditor(songs: _songs, song: song, lyricsOnly: lyricsOnly),
    );
    if (!mounted || result == null) return;
    final next = [..._songs];
    if (song == null) {
      next.add(result);
    } else {
      next[next.indexOf(song)] = result;
    }
    await _save(next, select: result);
  }

  Future<void> _details() async {
    if (_loading || _busy) return;
    final song = _song;
    final work = song.work;
    final action = await _choose(song.title, [
      '播放',
      if (work != null) widget.library.saved(work) ? '取消收藏' : '收藏',
      '编辑歌词',
      if (work == null) ...['编辑歌曲', '移除歌曲'],
    ]);
    if (!mounted || action == null) return;
    switch (action) {
      case '播放':
        await _play();
      case '收藏':
      case '取消收藏':
        await widget.library.toggle(work!);
        if (mounted) setState(() {});
      case '编辑歌词':
        await _edit(song: song, lyricsOnly: true);
      case '编辑歌曲':
        await _edit(song: song);
      case '移除歌曲':
        final confirm = await _choose('从曲库中移除「${song.title}」？', ['取消', '移除']);
        if (mounted && confirm == '移除') await _save([..._songs]..remove(song));
    }
  }

  Future<void> _play() async {
    if (_loading || _busy) return;
    if (widget.onSelect case final pick?) {
      pick(List.of(_queue), _index, _mode);
      Navigator.of(context).pop();
      return;
    }
    final order = MusicQueue(_queue.length, _index, _mode);
    await Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => _Playback(library: widget.library, songs: _queue, order: order),
      ),
    );
    if (mounted) {
      setState(() {
        _mode = order.mode;
        _index = order.current.clamp(0, math.max(0, _queue.length - 1));
      });
    }
  }

  KeyEventResult _keys(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final tool = _tool;
    if (!_active) return KeyEventResult.ignored;
    if (_hold.handle(
      event,
      onTap: () {
        if (tool != null) {
          unawaited(_select(tool));
        } else {
          unawaited(_play());
        }
      },
      onHold: () {
        if (!mounted || !_active || !node.hasFocus) return;
        setState(() => _pressed = false);
        if (tool != null) {
          unawaited(_select(tool));
        } else {
          unawaited(_details());
        }
      },
    )) {
      if (event is KeyDownEvent || event is KeyUpEvent) setState(() => _pressed = event is KeyDownEvent);
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    _release();
    switch (key) {
      case LogicalKeyboardKey.escape:
      case LogicalKeyboardKey.goBack:
      case LogicalKeyboardKey.browserBack:
        if (event is KeyDownEvent) unawaited(Navigator.maybePop(context));
      case LogicalKeyboardKey.arrowUp:
        if (tool != null) {
          if (event is KeyDownEvent) _leave();
        } else if (_index == 0) {
          setState(() => _tool = _Tool.all);
        } else {
          setState(() => _index--);
        }
      case LogicalKeyboardKey.arrowDown:
        if (tool != null) {
          setState(() => _tool = null);
        } else if (_index < _queue.length - 1) {
          setState(() => _index++);
        }
      case LogicalKeyboardKey.arrowLeft:
      case LogicalKeyboardKey.arrowRight:
        final right = key == LogicalKeyboardKey.arrowRight;
        if (!right && _embedded && tool == _Tool.all) {
          if (event is KeyDownEvent) _leave();
        } else if (tool != null) {
          final index = (tool.index + (right ? 1 : -1)).clamp(0, _Tool.values.length - 1);
          setState(() => _tool = _Tool.values[index]);
        } else if (right && event is KeyDownEvent) {
          unawaited(_details());
        } else if (!right) {
          setState(() => _tool = _Tool.all);
        }
      case LogicalKeyboardKey.contextMenu:
        if (event is KeyDownEvent && tool == null) unawaited(_details());
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.library.kids) {
      return Material(
        color: ink,
        child: Center(
          child: TextButton(
            autofocus: !_embedded,
            onPressed: _leave,
            child: Text('儿童模式仅开放少儿影片，按确定返回', style: type(18)),
          ),
        ),
      );
    }
    return PopScope<Object?>(
      onPopInvokedWithResult: (didPop, _) {
        // The shell guards the route. Only the active embedded panel responds.
        if (!didPop && _embedded && widget.active) _leave();
      },
      child: VoiceSurface(
        capture: () => VoiceTarget(allowed: _active, work: _tool == null && _queue.isNotEmpty ? _song.work : null),
        child: Focus(
          focusNode: widget.panelFocus,
          autofocus: !_embedded,
          onFocusChange: (hasFocus) {
            if (!hasFocus) _release();
          },
          onKeyEvent: _keys,
          child: Material(
            color: ink,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Keep the backdrop static. Fast queue travel only animates the
                // cover and the two affected track rows.
                const RepaintBoundary(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: Alignment(-.7, -.22),
                        radius: 1.22,
                        colors: [Color(0xff2e2732), Color(0xff18171f), ink],
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(48, 54, 48, 20),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Text(_embedded ? '我的音乐' : '音乐', style: type(23, bold: true)),
                          const Spacer(),
                          _filterButton(_Tool.all, '全部', _album == null && _artist == null),
                          _filterButton(_Tool.album, '专辑', _album != null),
                          _filterButton(_Tool.artist, '歌手', _artist != null),
                          const SizedBox(width: 20),
                          _button(_Tool.mode, switch (_mode) {
                            MusicMode.ordered => TvIcons.playlist_play_rounded,
                            MusicMode.shuffled => TvIcons.shuffle_rounded,
                            MusicMode.loop => TvIcons.repeat_rounded,
                            MusicMode.repeat => TvIcons.repeat_one_rounded,
                          }, _mode.label),
                          _button(_Tool.add, TvIcons.add_rounded, '添加歌曲'),
                        ],
                      ),
                      const SizedBox(height: 26),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(width: 264, child: _cover()),
                          const SizedBox(width: 64),
                          Expanded(child: _playlist()),
                        ],
                      ),
                      if (_loading || _busy || _error != null) ...[
                        const Spacer(),
                        Text(
                          _loading
                              ? '正在加载歌曲'
                              : _busy
                              ? '正在保存'
                              : _error!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: type(13, color: _error == null ? muted : const Color(0xffffcf9c)),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _filterButton(_Tool tool, String label, bool selected) {
    final focused = _active && _tool == tool;
    return Semantics(
      button: true,
      selected: selected,
      focused: focused,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _select(tool),
        child: TvLift(
          focused: focused,
          pressed: _pressed && focused,
          motion: widget.library.motion,
          scale: 1.045,
          radius: 18,
          rim: false,
          child: Container(
            alignment: Alignment.center,
            width: 64,
            height: 34,
            decoration:
                focused
                    ? const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.all(Radius.circular(18)))
                    : selected
                    ? TvGlass.surface(radius: 18, tint: const Color(0x1affffff))
                    : null,
            child: Text(
              label,
              style: type(
                14,
                bold: focused || selected,
                color:
                    focused
                        ? ink
                        : selected
                        ? Colors.white
                        : muted,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _button(_Tool tool, IconData icon, String label) => Padding(
    padding: const EdgeInsets.only(left: 10),
    child: ActionPill(
      icon: icon,
      label: label,
      focused: _active && _tool == tool,
      pressed: _pressed && _tool == tool,
      onTap: () => _select(tool),
    ),
  );

  String _credits(MusicTrack song) =>
      {song.artist.trim(), song.album.trim()}.where((value) => value.isNotEmpty && value != song.title).join('  ·  ');

  Widget _cover() {
    final work = _song.work;
    return Column(
      children: [
        Container(
          width: 264,
          height: 264,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(13),
            boxShadow: const [BoxShadow(blurRadius: 25, offset: Offset(0, 12), color: Colors.black38)],
          ),
          clipBehavior: Clip.antiAlias,
          child: RepaintBoundary(child: _CoverTransition(title: _song.title, duration: _ease)),
        ),
        const SizedBox(height: 12),
        Text(_song.title, style: type(22, bold: true), maxLines: 1, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 4),
        Text(
          work?.description ?? _credits(_song),
          style: type(14, color: muted),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }

  Widget _playlist() {
    final first = math.max(0, _index - 3);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _album ?? _artist ?? '播放队列',
                  style: type(21, bold: true),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text('${_queue.length} 首', style: type(14, color: muted)),
            ],
          ),
        ),
        const SizedBox(height: 18),
        _QueueWindow(first: first, count: _queue.length, duration: _ease, track: _track),
      ],
    );
  }

  void _activateTrack(int index, {bool details = false}) {
    setState(() {
      _index = index;
      _tool = null;
    });
    unawaited(details ? _details() : _play());
  }

  Widget _track(int index) {
    final song = _queue[index];
    final work = song.work;
    final focused = _active && _tool == null && index == _index;
    final color = focused ? ink : Colors.white;
    return Semantics(
      button: true,
      focused: focused,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _activateTrack(index),
        onLongPress: () => _activateTrack(index, details: true),
        child: Padding(
          // Leave room inside the 67-point scroll slot for the focused edge.
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          child: TvLift(
            focused: focused,
            pressed: _pressed && focused,
            motion: widget.library.motion,
            scale: 1.02,
            radius: 13,
            rim: false,
            child: Container(
              height: 61,
              padding: const EdgeInsets.only(left: 10, right: 16),
              decoration:
                  focused
                      ? const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.all(Radius.circular(13)))
                      : _index == index
                      ? TvGlass.surface(radius: 13, tint: const Color(0x1affffff))
                      : null,
              child: Row(
                children: [
                  SizedBox.square(
                    dimension: 45,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          AlbumArt(title: song.title),
                          if (focused)
                            const ColoredBox(
                              color: Colors.black26,
                              child: Icon(TvIcons.play_arrow_rounded, size: 26, color: Colors.white),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          song.title,
                          style: type(17, bold: true, color: color),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          work == null ? _credits(song) : '${work.original}  ·  ${work.genre}',
                          style: type(13, color: focused ? const Color(0xff474d58) : muted),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  if (work != null && widget.library.saved(work))
                    Icon(TvIcons.favorite_rounded, color: color, size: 17),
                  if (song.lyrics.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: 10),
                      child: Icon(TvIcons.lyrics_outlined, size: 18, color: color),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Keep a single outgoing layer on fast key repeats. Stacking every outgoing
/// album until its animation ends would multiply blending work and GPU memory.
class _CoverTransition extends StatefulWidget {
  const _CoverTransition({required this.title, required this.duration});
  final String title;
  final Duration duration;

  @override
  State<_CoverTransition> createState() => _CoverTransitionState();
}

class _CoverTransitionState extends State<_CoverTransition> {
  String? _previous;

  @override
  void didUpdateWidget(_CoverTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title) _previous = oldWidget.title;
  }

  @override
  Widget build(BuildContext context) => TvTween(
    key: ValueKey(widget.title),
    value: 1,
    begin: _previous == null ? null : 0,
    duration: widget.duration,
    child: AlbumArt(title: widget.title),
    builder:
        (context, value, child) => Stack(
          fit: StackFit.expand,
          children: [
            if (value < 1 && _previous != null) AlbumArt(key: ValueKey(_previous), title: _previous!),
            Opacity(opacity: value, child: child),
          ],
        ),
  );
}

class _QueueWindow extends StatefulWidget {
  const _QueueWindow({required this.first, required this.count, required this.duration, required this.track});
  final int first;
  final int count;
  final Duration duration;
  final Widget Function(int) track;

  @override
  State<_QueueWindow> createState() => _QueueWindowState();
}

class _QueueWindowState extends State<_QueueWindow> {
  static const _extent = 67.0;
  late final _scroll = ScrollController(initialScrollOffset: widget.first * _extent, keepScrollOffset: false);

  @override
  void didUpdateWidget(_QueueWindow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.first == widget.first && oldWidget.duration == widget.duration) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final next = widget.first * _extent;
      if (widget.duration == Duration.zero ||
          MediaQuery.disableAnimationsOf(context) ||
          (_scroll.offset - next).abs() > 4 * _extent) {
        _scroll.jumpTo(next);
      } else {
        unawaited(_scroll.animateTo(next, duration: widget.duration, curve: Curves.easeOutCubic));
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: _extent * math.min(4, widget.count),
    child: ListView.builder(
      controller: _scroll,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      itemExtent: _extent,
      itemCount: widget.count,
      addRepaintBoundaries: false,
      itemBuilder: (_, i) => widget.track(i),
    ),
  );
}

Future<void> playHomeMusic(
  BuildContext context,
  LivingLibrary library,
  Work work,
  bool Function() active, {
  required bool restart,
}) async {
  final tracks = library.music;
  final initial = tracks.indexWhere((song) => song.id == work.id);
  if (initial < 0 || library.kids) return;
  List<MusicTrack> queue;
  try {
    queue = (await readSongs(tracks)).take(tracks.length).toList();
  } on Object {
    queue = [for (final song in tracks) MusicTrack.bundled(song, '')];
  }
  if (!context.mounted || !active()) return;
  final order = MusicQueue(queue.length, initial, MusicMode.ordered);
  await Navigator.of(context).push<void>(
    PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => _Playback(library: library, songs: queue, order: order, restart: restart),
    ),
  );
}

class _Playback extends StatefulWidget {
  const _Playback({required this.library, required this.songs, required this.order, this.restart = false});
  final bool restart;

  final LivingLibrary library;
  final List<MusicTrack> songs;
  final MusicQueue order;

  @override
  State<_Playback> createState() => _PlaybackState();
}

class _PlaybackState extends State<_Playback> {
  bool _switching = false;
  bool _first = true;
  late final String _owner = widget.library.member;
  bool get _current => mounted && !_switching && widget.library.member == _owner && !widget.library.kids;
  Future<void> _favorite(Work work) async {
    if (!_current) return;
    try {
      await widget.library.toggle(work);
      if (_current) setState(() {});
    } on Object {
      if (mounted && _current) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('收藏未保存，请重试')));
      }
    }
  }

  void _advance([int? skip]) {
    if (!_current || ModalRoute.of(context)?.isCurrent != true) return;
    if (!widget.order.advance(skip: skip)) {
      Navigator.pop(context);
      return;
    }
    // The native view is a singleton. Let the previous ClipPlayer dispose
    // before attaching another one, including when repeating the same song.
    setState(() {
      _switching = true;
      _first = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _switching = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_switching) return const ColoredBox(color: ink);
    final song = widget.songs[widget.order.current];
    final work = song.work;
    return ClipPlayer(
      asset: song.asset,
      title: song.title,
      start: _first && !widget.restart && work != null ? widget.library.position(work) : Duration.zero,
      sessionActive: () => _current,
      actions: [
        if (work != null) (label: widget.library.saved(work) ? '取消喜爱' : '喜爱', select: () => unawaited(_favorite(work))),
        (
          label: widget.order.mode == MusicMode.shuffled ? '关闭随机播放' : '随机播放',
          select:
              () => setState(
                () => widget.order.selectMode(
                  widget.order.mode == MusicMode.shuffled ? MusicMode.ordered : MusicMode.shuffled,
                ),
              ),
        ),
        (
          label: switch (widget.order.mode) {
            MusicMode.loop => '重复播放 · 全部',
            MusicMode.repeat => '重复播放 · 单曲',
            _ => '重复播放 · 关闭',
          },
          select:
              () => setState(
                () => widget.order.selectMode(switch (widget.order.mode) {
                  MusicMode.loop => MusicMode.repeat,
                  MusicMode.repeat => MusicMode.ordered,
                  _ => MusicMode.loop,
                }),
              ),
        ),
      ],
      onProgress: (position, total) {
        if (work != null && _current) unawaited(widget.library.record(work, position, total));
      },
      isAudio: true,
      audioMotion: widget.library.motion,
      audioSubtitle: work == null ? '${song.artist}   ·   ${song.album}' : '${work.original}   ·   ${work.genre}',
      lyrics: song.lyrics,
      onEnded: _advance,
      playbackList:
          () => PlaybackList(widget.order.cursor, [
            for (final i in widget.order.order) widget.songs[i].title,
          ], audio: true),
      onChannel: _advance,
    );
  }
}
