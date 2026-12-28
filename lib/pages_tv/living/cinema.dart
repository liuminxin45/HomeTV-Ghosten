import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'art.dart';
import 'cinema_hero.dart';
import 'cinema_quality.dart';
import 'episode_inventory.dart';
import 'hold.dart';
import 'library.dart';
import 'motion.dart';
import 'naming_progress.dart';
import 'row_window.dart';
import 'tv_icons.dart';
import 'vod_library.dart';
import 'voice_surface.dart';
import 'watch_hub.dart';

part 'cinema_detail.dart';
part 'cinema_skip.dart';

const _backKeys = [LogicalKeyboardKey.escape, LogicalKeyboardKey.goBack, LogicalKeyboardKey.browserBack];
const _selectKeys = [
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.gameButtonA,
];

bool _show(Work work) {
  final title = work.online;
  if (title == null) return false;
  return title.series || const ['剧集', '电视剧', '连续剧'].contains(title.category);
}

/// The shell owns sidebar traversal, the wall owns its cursor. Restoring a card uses the work ID, never the arriving URL.
class CinemaWall extends StatefulWidget {
  const CinemaWall({
    super.key,
    required this.library,
    required this.focusNode,
    required this.active,
    required this.onHeader,
    required this.onManage,
    required this.onOpen,
    required this.onSearch,
    this.onHold,
  });

  // During hardware measurements Select is allowed exclusively on a
  // focused detail card. Never activate play, settings or account actions.
  static bool canInspectDetails() {
    final focus = FocusManager.instance.primaryFocus;
    final wall = focus?.context?.findAncestorStateOfType<_CinemaWallState>();
    return wall != null &&
        wall.mounted &&
        wall.widget.active &&
        wall.widget.focusNode == focus &&
        !wall._tools &&
        wall._index >= 0 &&
        wall._index < wall._works.length &&
        (ModalRoute.of(wall.context)?.isCurrent ?? false);
  }

  final LivingLibrary library;
  final FocusNode focusNode;
  final bool active;
  final VoidCallback onHeader;
  final VoidCallback onManage;
  final ValueChanged<Work> onOpen;
  final VoidCallback onSearch;
  final ValueChanged<Work>? onHold;

  @override
  State<CinemaWall> createState() => _CinemaWallState();
}

class _CinemaWallState extends State<CinemaWall> {
  static const _filters = ['全部', '剧集', '电影', '收藏'];
  // Continue watching and favourites use landscape artwork. Dedicated
  // categories benefit from original posters, with room for a sixth column.
  bool get _portrait => _filter == 1 || _filter == 2;
  int get _cols => _portrait ? 6 : 4;
  final _hold = RemoteHold();
  // 960 × 540 canvas, with the same 48pt margins as the home rows.
  static const _gap = 16.0;
  static const _portraitWidth = (864 - 5 * _gap) / 6;
  static const _wideWidth = (864 - 3 * _gap) / 4;
  static const _posterHeight = _portraitWidth * 3 / 2;
  static const _landscapeHeight = _wideWidth * 9 / 16;
  static const _posterStride = 268.0;
  static const _posterSpacing = 10.0;
  static const _posterWindow = 407.0;
  static const _posterExtent = 2 * _posterStride - _posterSpacing;
  // Bound the swatch cache and keep it free of paths or member data.
  final _textures = <int, ui.Image>{};
  ui.Image _placeholder(int hash, {bool wide = false}) => _textures.putIfAbsent(
    hash % 20 + (wide ? 20 : 0),
    () => _raster(wide ? 384 : 240, wide ? 216 : 360, (canvas, area) => _paintArt(canvas, area, hash)),
  );

  final _cursors = <int, String>{};
  // Cache the two focus states only for the rows near the viewport. Reusing
  // widget instances lets Flutter skip untouched cards on every D-pad event.
  final _cards = <(int, bool), Widget>{};
  final _covers = <int, Widget>{};
  final _focusLabels = <int, String>{};
  String? _pressed;
  List<Work> _works = const [];
  Widget _status = const SizedBox.shrink();
  int _filter = 0, _tool = 0, _index = 0, _first = 0, _emptyAction = 0;
  bool _tools = false;
  late String _member;
  PosterQueue _posters = PosterQueue();
  final _detailPreload = CinemaDetailPreloader();

  @override
  void initState() {
    super.initState();
    _member = widget.library.member;
    widget.library.addListener(_changed);
    _sync();
  }

  @override
  void didUpdateWidget(CinemaWall oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.library != widget.library) {
      oldWidget.library.removeListener(_changed);
      widget.library.addListener(_changed);
      _sync();
    }
    if (!oldWidget.active && widget.active && _works.isNotEmpty) {
      _detailPreload.schedule(context, widget.library, _works[_index]);
    }
    if (oldWidget.active && !widget.active) {
      _detailPreload.cancel();
      _hold.cancel();
      _pressed = null;
      _tools = false;
      _tool = _filter;
    }
    if ((oldWidget.onHold == null) != (widget.onHold == null)) _cards.clear();
  }

  @override
  void dispose() {
    widget.library.removeListener(_changed);
    for (final texture in _textures.values) {
      texture.dispose();
    }
    _detailPreload.dispose();
    _posters.dispose();
    _hold.cancel();
    super.dispose();
  }

  void _changed() => setState(_sync);

  void _sync() {
    _cards.clear();
    _covers.clear();
    _focusLabels.clear();
    if (_member != widget.library.member) {
      _member = widget.library.member;
      _posters.dispose();
      _posters = PosterQueue();
      _hold.cancel();
      _cursors.clear();
      _pressed = null;
      _works = const [];
      _filter = _tool = _index = _first = _emptyAction = 0;
      _tools = false;
    }
    _status =
        widget.library.kids
            ? const SizedBox.shrink()
            : RepaintBoundary(
              child: ValueListenableBuilder<NamingProgress?>(
                valueListenable: widget.library.namingProgress,
                builder: (_, counts, _) => _OrganizationLine(counts),
              ),
            );
    final previous = _works.elementAtOrNull(_index);
    final items = widget.library.shelfWorks;
    _works = switch (_filter) {
      1 => items.where(_show).toList(),
      2 => items.where((item) => !_show(item)).toList(),
      3 => items.where(widget.library.saved).toList(),
      _ => items,
    };
    final saved = _cursors[_filter];
    var restore = saved == null ? -1 : _works.indexWhere((item) => item.id == saved);
    if (restore < 0 && previous != null && previous.id == saved && previous.online != null) {
      // A merge can change the work ID while leaving the same episode routes.
      final merged = widget.library.resolve(previous);
      if (merged != null) restore = _works.indexWhere((item) => item.id == merged.id);
    }
    _select(restore >= 0 ? restore : _index);
    if (_pressed != null && _pressed != _works.elementAtOrNull(_index)?.id) {
      _hold.cancel();
      _pressed = null;
    }
  }

  void _select(int index) {
    final previous = _first;
    _index = index.clamp(0, math.max(0, _works.length - 1));
    if (_works.isEmpty) {
      _detailPreload.cancel();
      _first = 0;
      return;
    }
    _cursors[_filter] = _works[_index].id;
    if (widget.active) _detailPreload.schedule(context, widget.library, _works[_index]);
    final row = _index ~/ _cols;
    _first = _first.clamp(math.max(0, row - 1), math.min(row, math.max(0, (_works.length - 1) ~/ _cols - 1)));
    if (previous != _first) {
      bool outside(int i) => i < (_first - 1) * _cols || i >= (_first + 3) * _cols;
      _cards.removeWhere((key, _) => outside(key.$1));
      _covers.removeWhere((index, _) => outside(index));
      _focusLabels.removeWhere((index, _) => outside(index));
    }
    if (previous != _first && widget.active) {
      _posters.schedule(
        context,
        _works
            .skip((_first + 2) * _cols)
            .take(_cols)
            .map((e) => (_portrait && e.posterArt.isNotEmpty) || e.landscape.isEmpty ? e.posterArt : e.landscape),
        width: _portrait ? 320 : 384,
      );
    }
  }

  void _selectTool(int index) {
    _tool = index.clamp(0, _filters.length);
    if (_tool < _filters.length && _filter != _tool) {
      _filter = _tool;
      _index = _first = _emptyAction = 0;
      _sync();
    }
    _tools = true;
  }

  void _goToHeader() {
    _hold.cancel();
    _tools = false;
    _tool = _filter;
    widget.onHeader();
  }

  void _activate() {
    if (_tools) {
      if (_tool == _filters.length) return widget.onManage();
      setState(() => _tools = false);
    } else if (_works.isEmpty) {
      if (_emptyAction == 0) {
        widget.onManage();
      } else {
        widget.onSearch();
      }
    } else {
      widget.onOpen(_works[_index]);
    }
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (!widget.active) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (_pressed != null &&
        (event is KeyUpEvent && _selectKeys.contains(key) || event is KeyDownEvent && !_selectKeys.contains(key))) {
      setState(() => _pressed = null);
    }
    if (!_tools && _works.isNotEmpty && widget.onHold != null) {
      final item = _works[_index];
      if (event is KeyDownEvent && _selectKeys.contains(key)) setState(() => _pressed = item.id);
      if (_hold.handle(
        event,
        onTap: () => widget.onOpen(item),
        onHold: () {
          if (!mounted || _pressed != item.id || !widget.active) return;
          setState(() => _pressed = null);
          widget.onHold?.call(_works[_index]);
        },
      )) {
        return KeyEventResult.handled;
      }
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (_backKeys.contains(key)) {
      if (event is KeyDownEvent) _goToHeader();
    } else if (key == LogicalKeyboardKey.contextMenu) {
      if (event is KeyDownEvent) widget.onManage();
    } else if (_selectKeys.contains(key)) {
      if (event is KeyDownEvent) _activate();
    } else if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.arrowUp) {
      final down = key == LogicalKeyboardKey.arrowDown;
      if (_tools) {
        if (down) {
          setState(() => _tools = false);
        } else if (event is KeyDownEvent) {
          _goToHeader();
        }
      } else if (!down && _index < _cols) {
        if (event is KeyDownEvent) setState(() => _selectTool(_filter));
      } else if (_works.isNotEmpty && (!down || (_index ~/ _cols + 1) * _cols < _works.length)) {
        setState(() => _select(_index + (down ? _cols : -_cols)));
      }
    } else if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.arrowLeft) {
      final dx = key == LogicalKeyboardKey.arrowRight ? 1 : -1;
      final first =
          _tools
              ? _tool == 0
              : _works.isEmpty
              ? _emptyAction == 0
              : _index % _cols == 0;
      if (dx < 0 && first) {
        // Crossing into navigation is intentional; holding a direction at
        // the grid edge must not also change the selected section.
        if (event is KeyDownEvent) _goToHeader();
      } else if (_tools) {
        setState(() => _selectTool(_tool + dx));
      } else if (_works.isEmpty) {
        setState(() => _emptyAction = (_emptyAction + dx).clamp(0, 1));
      } else if (dx < 0 || _index % _cols < _cols - 1) {
        setState(() => _select(_index + dx));
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Widget _filtersMenu() {
    if (_tools && widget.active) {
      return TvGlass(
        radius: 22,
        padding: const EdgeInsets.fromLTRB(0, 3, 4, 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [for (var i = 0; i <= _filters.length; i++) _toolButton(i)],
        ),
      );
    }
    return Semantics(
      button: true,
      child: GestureDetector(
        onTap: () => setState(() => _selectTool(_filter)),
        behavior: HitTestBehavior.opaque,
        child: TvGlass(
          radius: 19,
          tint: const Color(0x6f21242e),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_filter == 0 ? '全部影片' : _filters[_filter], style: type(14, color: muted)),
              const SizedBox(width: 4),
              const Icon(TvIcons.keyboard_arrow_down_rounded, color: muted, size: 17),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toolButton(int i) {
    final active = widget.active && _tools && _tool == i;
    final management = i == _filters.length;
    final label = management ? '管理片库' : _filters[i];
    final color = active ? ink : (management || _filter != i ? muted : Colors.white);
    return Semantics(
      button: true,
      focused: active,
      selected: _filter == i,
      child: GestureDetector(
        onTap: () {
          if (management) return widget.onManage();
          setState(() => _selectTool(i));
        },
        child: Padding(
          padding: EdgeInsets.only(left: management ? 14 : 4),
          child: TvLift(
            motion: widget.library.motion,
            radius: 20,
            scale: 1.042,
            rim: false,
            focused: active,
            child: Container(
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color:
                    active
                        ? Colors.white
                        : _filter == i
                        ? Colors.white24
                        : management
                        ? Colors.white10
                        : Colors.transparent,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                children: [
                  if (management) ...[
                    Icon(TvIcons.folder_open_rounded, size: 17, color: color),
                    const SizedBox(width: 7),
                  ],
                  Text(label, style: type(14, color: color, bold: active || _filter == i)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _empty() => SizedBox(
    height: 304,
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(switch (_filter) {
          0 => '把喜欢的影片放在一起',
          3 => '还没有收藏',
          _ => '还没有收录${_filters[_filter]}',
        }, style: type(23, bold: true)),
        if (_filter == 3) ...[const SizedBox(height: 9), Text('在影片详情页选择「收藏」', style: type(15, color: muted))],
        const SizedBox(height: 24),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            ActionPill(
              icon: TvIcons.create_new_folder_outlined,
              label: '收录影片',
              focused: widget.active && !_tools && _emptyAction == 0,
              onTap: widget.onManage,
            ),
            const SizedBox(width: 13),
            ActionPill(
              icon: TvIcons.search_rounded,
              label: '搜索',
              focused: widget.active && !_tools && _emptyAction == 1,
              onTap: widget.onSearch,
            ),
          ],
        ),
      ],
    ),
  );

  Widget _card(int i) {
    if (i >= _works.length) return const SizedBox.shrink();
    final active = widget.active && !_tools && i == _index;
    if (active && _works[i].id == _pressed) return _buildCard(i, true, pressed: true);
    return _cards.putIfAbsent((i, active), () => _buildCard(i, active));
  }

  String _focusLabel(Work item) {
    final resume = widget.library.resumeLabel(item);
    if (resume.isNotEmpty && (item.continuing || widget.library.position(item) > Duration.zero)) return resume;
    if (_show(item)) return item.episodeLabel;
    final position = widget.library.position(item);
    if (position <= Duration.zero) return tileInformation(item);
    return [if (item.year > 0) '${item.year}', '已看 ${_stamp(position)}'].join(' · ');
  }

  // Only place short names on composed cards. Keep longer names below
  // the artwork, where the focused label can wrap and scale.
  bool _onArt(Work item) =>
      _portrait
          ? item.posterArt.isEmpty && item.displayTitle.runes.length <= 12
          : item.landscape.isEmpty && item.posterArt.isNotEmpty && item.displayTitle.runes.length <= 12;

  Widget _cover(Work item) {
    final progress = widget.library.progress(item);
    return CustomPaint(
      foregroundPainter: const _TileCorners(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_portrait)
            _Poster(item, _placeholder, showTitle: _onArt(item))
          else if (item.landscape.isEmpty && item.posterArt.isEmpty)
            RawImage(
              image: _placeholder(item.id.hashCode, wide: true),
              fit: BoxFit.fill,
              filterQuality: FilterQuality.low,
            )
          else
            WideTileArt(item, showFallbackTitle: _onArt(item)),
          if (progress > 0) TileProgress(progress),
        ],
      ),
    );
  }

  Widget _buildCard(int i, bool active, {bool pressed = false}) {
    final item = _works[i];
    final label = item.displayTitle;
    final onArt = _onArt(item);
    final sub = active ? _focusLabels.putIfAbsent(i, () => _focusLabel(item)) : '';
    final width = _portrait ? _portraitWidth : _wideWidth;
    final image = _covers.putIfAbsent(i, () => _cover(item));
    final style = type(14, bold: active, color: active ? Colors.white : muted).copyWith(height: 1.14);
    return Semantics(
      key: ValueKey('cinema-${item.id}'),
      label: onArt ? label : null,
      focused: active,
      button: true,
      child: GestureDetector(
        onTap: () {
          setState(() {
            _tools = false;
            _select(i);
          });
          widget.onOpen(item);
        },
        onLongPress: widget.onHold == null ? null : () => widget.onHold!(item),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              key: ValueKey('cover-${item.id}'),
              height: _portrait ? _posterHeight : _landscapeHeight,
              // The two moving tiles repaint independently of other posters
              // and captions in this row. The cover itself remains mounted.
              child: RepaintBoundary(
                child: TvLift(
                  focused: active,
                  motion: widget.library.motion,
                  pressed: pressed,
                  child: CinemaHero(item: item, enabled: active && widget.library.motion, child: image),
                ),
              ),
            ),
            SizedBox(height: _portrait ? 11 : 9),
            if (!onArt && active)
              // Wrap before scaling so long Chinese names stay comfortably
              // readable. Neither a scrolling marquee nor a hard character cap.
              Align(
                heightFactor: 1,
                alignment: Alignment.topLeft,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: width, maxHeight: 32),
                  child: FittedBox(
                    alignment: Alignment.topLeft,
                    fit: BoxFit.scaleDown,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: width),
                      child: Text(label, style: style),
                    ),
                  ),
                ),
              )
            else if (!onArt)
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
            if (sub.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 16),
                  child: FittedBox(
                    alignment: Alignment.centerLeft,
                    fit: BoxFit.scaleDown,
                    child: Text(sub, maxLines: 1, style: type(12.5, color: muted).copyWith(height: 1.15)),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _row(int row) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (var i = 0; i < _cols; i++) ...[
        if (i > 0) const SizedBox(width: _gap),
        Expanded(child: _card(row * _cols + i)),
      ],
    ],
  );

  Widget _grid() {
    final window = RowWindow(
      key: ValueKey((_member, _filter)),
      first: _first,
      total: (_works.length + _cols - 1) ~/ _cols,
      visible: 2,
      stride: _portrait ? _posterStride : 196,
      spacing: _portrait ? _posterSpacing : 20,
      bleed: 14,
      motion: widget.library.motion,
      rowBuilder: _row,
    );
    if (!_portrait) return window;
    // Keep the next row visible as a cue. Reveal all of the selected row,
    // even on the final short row, without stretching the 2:3 artwork.
    final second = _index ~/ _cols > _first;
    return SizedBox(
      height: _posterWindow,
      child: ClipRect(
        clipper: const _PosterViewportClip(),
        child: OverflowBox(
          minHeight: _posterExtent,
          maxHeight: _posterExtent,
          alignment: Alignment.topLeft,
          child: TvTween(
            key: ValueKey((_member, _filter)),
            value: second ? _posterWindow - _posterExtent : 0,
            duration: widget.library.motion ? TvLift.enter : Duration.zero,
            curve: TvLift.easing,
            child: window,
            builder: (context, y, child) => Transform.translate(offset: Offset(0, y), child: child),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => VoiceSurface(
    capture:
        () => VoiceTarget(
          allowed: widget.active,
          work: _tools ? null : _works.elementAtOrNull(_index),
          items: _works.skip(_first * _cols).take(2 * _cols).toList(growable: false),
        ),
    child: PopScope<Object?>(
      onPopInvokedWithResult: (popped, _) {
        if (!popped && widget.active) _goToHeader();
      },
      child: Focus(
        focusNode: widget.focusNode,
        onKeyEvent: _key,
        onFocusChange: (active) {
          if (!active) {
            _hold.cancel();
            if (_pressed != null && mounted) setState(() => _pressed = null);
          }
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: ink),
            const Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: 155,
              child: RepaintBoundary(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xff171b24), ink],
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(48, 30, 48, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 40,
                    child: Row(children: [Text('影视库', style: type(29, bold: true)), const Spacer(), _filtersMenu()]),
                  ),
                  SizedBox(height: _portrait ? 22 : 34),
                  if (_works.isEmpty) _empty() else _grid(),
                  const Spacer(),
                  _status,
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Only active work is visible here. Counts are per member, not per filter.
class _OrganizationLine extends StatelessWidget {
  const _OrganizationLine(this.counts);
  final NamingProgress? counts;

  @override
  Widget build(BuildContext context) {
    final n = counts;
    if (n == null || n.waiting == 0 || n.connection == AiConnection.disabled) return const SizedBox.shrink();
    final label = switch (n.connection) {
      AiConnection.offline => '等待连接电脑',
      AiConnection.ready when n.queued > 0 => '正在整理',
      _ => '等待整理',
    };
    return Row(
      children: [
        Text(label, style: type(12.7, color: muted)),
        const SizedBox(width: 11),
        SizedBox(
          width: 90,
          child: LinearProgressIndicator(
            key: const ValueKey('library-progress'),
            value: n.processed / n.total,
            semanticsLabel: '已处理正片',
            semanticsValue: '${n.processed} / ${n.total}',
            minHeight: 3,
            borderRadius: BorderRadius.circular(2),
            color: muted,
            backgroundColor: Colors.white24,
          ),
        ),
        const SizedBox(width: 11),
        Text('${n.processed} / ${n.total}', style: type(12.7, color: muted)),
      ],
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress(this.fraction, {this.color = Colors.white});
  final double fraction;
  final Color color;
  @override
  Widget build(BuildContext context) => ColoredBox(
    color: color.withValues(alpha: .23),
    child: Align(
      alignment: Alignment.centerLeft,
      heightFactor: 1,
      child: FractionallySizedBox(
        widthFactor: fraction.clamp(0.0, 1.0),
        child: ColoredBox(color: color, child: const SizedBox(height: 2.5)),
      ),
    ),
  );
}

String _stamp(Duration value) => '${value.inMinutes}:${(value.inSeconds % 60).toString().padLeft(2, '0')}';

ui.Image _raster(int width, int height, void Function(Canvas, Rect) draw) {
  final recorder = ui.PictureRecorder();
  final area = Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
  draw(Canvas(recorder), area);
  final picture = recorder.endRecording();
  final image = picture.toImageSync(width, height);
  picture.dispose();
  return image;
}

/// A local treatment for unknown titles. Never send names to an image service.
void _paintArt(Canvas canvas, Rect area, int hash) {
  const colors = [
    (Color(0xff6b8dbf), Color(0xff29354f)),
    (Color(0xffbe865c), Color(0xff644339)),
    (Color(0xff599d9e), Color(0xff234c57)),
    (Color(0xffa46d89), Color(0xff593952)),
    (Color(0xff7b89c2), Color(0xff3c3966)),
  ];
  final swatch = colors[hash % colors.length];
  final shade = RadialGradient(
    center: const Alignment(.5, -.62),
    radius: 1.17,
    colors: [swatch.$1, swatch.$2, const Color(0xff111622)],
  );
  canvas.drawRect(area, Paint()..shader = shade.createShader(area));
  canvas.save();
  canvas.clipRect(area);
  canvas.translate(area.left, area.top);
  _paintLandscape(canvas, area.size, hash % 4);
  canvas.restore();
}

class _PosterViewportClip extends CustomClipper<Rect> {
  const _PosterViewportClip();
  @override
  Rect getClip(Size size) => Rect.fromLTRB(-13, -13, size.width + 13, size.height + 6);
  @override
  bool shouldReclip(_PosterViewportClip oldClipper) => false;
}

/// Paint only four small corners in the wall colour. All artwork is tightly
/// constrained. No per-tile rounded GPU stencil or fullscreen backdrop pass.
class _TileCorners extends CustomPainter {
  const _TileCorners();
  static const _radius = 8.5;
  static final _corner =
      Path()
        ..moveTo(0, _radius)
        ..lineTo(-1, _radius)
        ..lineTo(-1, -1)
        ..lineTo(_radius, -1)
        ..lineTo(_radius, 0)
        ..arcToPoint(const Offset(0, _radius), radius: const Radius.circular(_radius), clockwise: false)
        ..close();
  static final _ink = Paint()..color = ink;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.drawPath(_corner, _ink);
    canvas.translate(size.width, 0);
    canvas.scale(-1, 1);
    canvas.drawPath(_corner, _ink);
    canvas.translate(0, size.height);
    canvas.scale(1, -1);
    canvas.drawPath(_corner, _ink);
    canvas.translate(size.width, 0);
    canvas.scale(-1, 1);
    canvas.drawPath(_corner, _ink);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TileCorners oldDelegate) => false;
}

class _Poster extends StatelessWidget {
  const _Poster(this.item, this.texture, {required this.showTitle});
  final Work item;
  final bool showTitle;
  final ui.Image Function(int) texture;

  @override
  Widget build(BuildContext context) {
    final path = item.posterArt;
    if (path.isEmpty) return _fallback();
    return ColoredBox(
      color: const Color(0xff202229),
      child: Image(
        image: visualProvider(path, width: 320),
        fit: BoxFit.contain,
        filterQuality: FilterQuality.low,
        frameBuilder: (_, child, frame, _) => frame == null ? _fallback() : child,
        errorBuilder: (_, _, _) => _fallback(),
      ),
    );
  }

  Widget _fallback() => Stack(
    fit: StackFit.expand,
    children: [
      RawImage(image: texture(item.displayTitle.hashCode), fit: BoxFit.fill, filterQuality: FilterQuality.low),
      const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x08030710), Color(0x20030710), Color(0xbf030710)],
          ),
        ),
      ),
      if (item.clearLogo.isNotEmpty)
        Center(child: FilmMark(item, width: 110, height: 52))
      else if (showTitle)
        Align(
          alignment: const Alignment(0, .48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Text(
              item.displayTitle,
              style: filmTitleStyle(item, item.displayTitle.length > 7 ? 17 : 21),
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
    ],
  );
}

/// Quiet, locally drawn title cards for unmatched works. No movie stills
/// borrowed from other titles. Reused as one of twenty cached textures.
void _paintLandscape(Canvas canvas, Size size, int pattern) {
  final w = size.width, h = size.height;
  final rng = math.Random(pattern + 17);
  final sun = Offset(w * (.71 + pattern * .035), h * (.28 + pattern * .05));
  final pen = Paint();
  canvas.drawCircle(sun, h * .16, pen..color = const Color(0x30ffe2b3));
  canvas.drawCircle(sun, h * .125, pen..color = const Color(0xe6fff1d9));
  if (pattern.isEven) {
    for (var i = 0; i < 21; i++) {
      canvas.drawCircle(
        Offset(rng.nextDouble() * w, rng.nextDouble() * h * .44),
        h * .0025,
        pen..color = Colors.white54,
      );
    }
  }
  for (var layer = 0; layer < 3; layer++) {
    final silhouette = Path()..moveTo(0, h);
    final level = h * (.45 + layer * .13);
    if (pattern == 1 || pattern == 2 && layer == 1) {
      var x = 0.0;
      while (x < w) {
        final top = level + (.20 - rng.nextDouble() * .26) * h;
        final dx = (.025 + .045 * rng.nextDouble()) * w;
        silhouette
          ..lineTo(x, top)
          ..lineTo(x + dx, top);
        x += dx;
      }
    } else {
      for (var i = 0; i <= 48; i++) {
        final x = i / 48;
        final wave = math.sin(x * 10 + layer * 2 + pattern) * .092 + math.sin(x * 23 + pattern * 2) * .03;
        silhouette.lineTo(w * x, level + (wave + rng.nextDouble() * .04) * h);
      }
    }
    silhouette
      ..lineTo(w, h)
      ..close();
    canvas.drawPath(silhouette, pen..color = const [Color(0x50070f1d), Color(0x8a070f1d), Color(0xc0070f1d)][layer]);
  }
  final rect = Offset.zero & size;
  const shade = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Colors.transparent, Color(0x96060e18)],
    stops: [.24, 1],
  );
  canvas.drawRect(rect, Paint()..shader = shade.createShader(rect));
}
