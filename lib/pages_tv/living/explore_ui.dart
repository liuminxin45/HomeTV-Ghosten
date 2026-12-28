import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'art.dart';
import 'cinema.dart' show showCinemaReading;
import 'library.dart';
import 'motion.dart';
import 'tv_icons.dart';
import 'voice_surface.dart';
import 'watch_hub.dart';
import 'weekly.dart';

String _displayArea(String value) {
  const names = {
    'en': '英语',
    'english': '英语',
    'zh': '华语',
    'chinese': '华语',
    'cn': '粤语',
    'yue': '粤语',
    'cantonese': '粤语',
    'ko': '韩语',
    'ja': '日语',
    'es': '西班牙语',
    'fr': '法语',
    'it': '意大利语',
    'pt': '葡萄牙语',
    'de': '德语',
    'th': '泰语',
    'no': '挪威语',
    'ar': '阿拉伯语',
    'ru': '俄语',
    'zu': '祖鲁语',
    'fi': '芬兰语',
    'hi': '印地语',
    'uk': '乌克兰语',
    'ro': '罗马尼亚语',
    'da': '丹麦语',
    'nl': '荷兰语',
    'lv': '拉脱维亚语',
    'sv': '瑞典语',
    'ta': '泰米尔语',
  };
  final key = value.trim().toLowerCase();
  return names[key] ?? (RegExp(r'^[a-z]{2,3}$').hasMatch(key) ? '' : value.trim());
}

Widget _photo(String path, int width, Widget fallback, {Alignment alignment = Alignment.center}) {
  if (path.isEmpty) return fallback;
  return Image(
    image: visualProvider(path, width: width),
    fit: BoxFit.cover,
    alignment: alignment,
    frameBuilder: (_, child, frame, _) => frame == null ? fallback : child,
    errorBuilder: (_, _, _) => fallback,
  );
}

// Static art and both masks share one RGB draw while focus travels.
// The plate holds no member data and is released with its route.
class _SceneImage extends StatefulWidget {
  const _SceneImage(this.item, this.detail, {required super.key});
  final DiscoverTitle item;
  final bool detail;
  @override
  State<_SceneImage> createState() => _SceneImageState();
}

class _SceneImageState extends State<_SceneImage> {
  ui.Image? _image;
  ImageStream? _stream;
  Timer? _slow;
  bool _done = false;
  late final _listener = ImageStreamListener(
    _decode,
    onError: (_, _) {
      _detach();
      if (mounted) setState(() {});
    },
  );
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_done || _stream != null || _slow != null || widget.item.hero.isEmpty) return;
    void resolve() {
      if (!mounted || _done) return;
      final stream =
          _stream = visualProvider(widget.item.hero, width: 1560).resolve(createLocalImageConfiguration(context));
      stream.addListener(_listener);
    }

    // Never fetch a train of remote full-size backgrounds on repeated keys.
    if (widget.detail || WeeklyArt.ready(widget.item.hero)) {
      resolve();
    } else {
      _slow = Timer(const Duration(milliseconds: 180), resolve);
    }
  }

  void _detach() {
    _slow?.cancel();
    _stream?.removeListener(_listener);
    _stream = null;
    _done = true;
  }

  void _decode(ImageInfo info, bool synchronous) {
    _detach();
    try {
      if (!mounted) return;
      const rect = Rect.fromLTWH(0, 0, 1536, 864);
      const base = Color(0xff0b0b0d);
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawColor(base, BlendMode.src);
      paintImage(canvas: canvas, rect: rect, image: info.image, fit: BoxFit.cover, filterQuality: FilterQuality.low);
      const left = LinearGradient(
        colors: [Color(0xf70b0b0d), Color(0xcc0b0b0d), Color(0x170b0b0d), Color(0x0a000000)],
        stops: [0, .31, .68, 1],
      );
      final floor = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: const [Color(0x000b0b0d), Color(0x170b0b0d), Color(0xed0b0b0d), base],
        stops: widget.detail ? const [0, .4, .68, .91] : const [0, .27, .62, .88],
      );
      for (final shade in [left, floor]) {
        canvas.drawRect(rect, Paint()..shader = shade.createShader(rect));
      }
      final picture = recorder.endRecording();
      try {
        final image = picture.toImageSync(1536, 864);
        setState(() => _image = image);
      } finally {
        picture.dispose();
      }
    } finally {
      info.dispose();
    }
  }

  @override
  void dispose() {
    _detach();
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _image == null
          ? ColoredBox(color: const Color(0xff0b0b0d), child: _cover())
          : RawImage(image: _image, fit: BoxFit.fill, filterQuality: FilterQuality.low);

  // A portrait poster stays intact. Never stretch it across the backdrop.
  Widget _cover() {
    final r = widget.item;
    Widget art(String src, Widget fallback) => Image(
      image: visualProvider(src, width: src == r.landscape ? 768 : 344),
      fit: BoxFit.contain,
      filterQuality: FilterQuality.low,
      frameBuilder: (_, child, frame, _) => frame == null ? fallback : child,
      errorBuilder: (_, _, _) => fallback,
    );
    final index = WeeklyArt.slot(r.poster);
    final small =
        index != null
            ? CoverPreview(index, const SizedBox.shrink())
            : r.preview.isEmpty
            ? const SizedBox.shrink()
            : art(r.preview, const SizedBox.shrink());
    final poster = AspectRatio(aspectRatio: 2 / 3, child: art(r.poster, small));
    return Stack(
      children: [
        Positioned(
          right: 57,
          width: 394,
          top: widget.detail ? 38 : 48,
          height: widget.detail ? 251 : 184,
          child: RepaintBoundary(child: Center(child: r.landscape.isNotEmpty ? art(r.landscape, poster) : poster)),
        ),
      ],
    );
  }
}

class ExploreScene extends StatelessWidget {
  const ExploreScene(this.item, {super.key, this.detail = false});
  final DiscoverTitle item;
  final bool detail;
  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        _SceneImage(item, detail, key: ValueKey((item.id, item.hero, detail))),
        Positioned(
          left: 40,
          top: detail ? 46 : 58,
          width: 387,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (item.text('original').isNotEmpty && item.text('original') != item.title)
                Text(
                  item.text('original').toUpperCase(),
                  style: type(14, bold: true, color: muted, spacing: 1.8),
                  maxLines: 1,
                  overflow: TextOverflow.fade,
                ),
              const SizedBox(height: 6),
              SizedBox(
                height: 62,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(item.title, style: type(47, bold: true, spacing: -1)),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                [
                  item.genre.split(' / ').take(2).join(' · '),
                  '${item.year}',
                  item.text('length'),
                ].where((s) => s.isNotEmpty).join('     '),
                style: type(16, color: const Color(0xffeeeeee)),
                maxLines: 1,
                overflow: TextOverflow.fade,
              ),
              const SizedBox(height: 12),
              Text(
                item.text('text', item.label),
                style: type(16).copyWith(height: 1.43),
                maxLines: detail ? 3 : 2,
                overflow: TextOverflow.fade,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class ExploreStrip extends StatelessWidget {
  const ExploreStrip({
    super.key,
    required this.title,
    required this.items,
    required this.index,
    required this.active,
    required this.onOpen,
    required this.motion,
    this.pressed = false,
    this.grid = false,
    this.onHold,
  });
  final String title;
  final List<DiscoverTitle> items;
  final int index;
  final bool active, motion, pressed, grid;
  final ValueChanged<int> onOpen;
  final ValueChanged<int>? onHold;
  static final _covers = Expando<Widget>();
  static Widget poster(DiscoverTitle r) => _covers[r] ??= _poster(r);
  static Widget _poster(DiscoverTitle r) {
    const tones = [0xff263b53, 0xff4e3345, 0xff283f3d, 0xff4c392f];
    final fallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(tones[r.id.hashCode % tones.length]), ink],
        ),
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Text(
            r.title,
            textAlign: TextAlign.center,
            style: type(17, bold: true),
            maxLines: 4,
            overflow: TextOverflow.fade,
          ),
        ),
      ),
    );
    if (!r.open) {
      final preview = r.preview.isEmpty || r.preview == r.poster ? fallback : _photo(r.preview, 344, fallback);
      final slot = WeeklyArt.slot(r.poster);
      return _photo(r.poster, 344, slot != null ? CoverPreview(slot, preview) : preview);
    }
    return ColoredBox(
      color: const Color(0xff0e0e0f),
      child: Column(
        children: [
          const SizedBox(height: 9),
          Text('1902', style: type(12, spacing: 3, color: const Color(0xffebe1ce))),
          Expanded(child: Image.asset(r.poster, fit: BoxFit.contain)),
          Text('月球旅行记', style: type(16, bold: true, spacing: 1, color: const Color(0xfffff4dc))),
          const SizedBox(height: 14),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final start = grid ? index ~/ 12 * 12 : (index - 4).clamp(0, (items.length - 6).clamp(0, items.length));
    return SizedBox(
      height: grid ? 412 : 261,
      width: 904,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (!grid) Positioned(left: 12, top: 8, child: Text(title, style: type(21, bold: true))),
          if (!grid && active && items.length > 6)
            Positioned(
              right: 12,
              top: 14,
              child: Text('${index + 1} / ${items.length}', style: type(13, color: muted)),
            ),
          for (int i = start; i < items.length && i < start + (grid ? 12 : 6); i++)
            Positioned(
              key: ValueKey(items[i].id),
              left: 12 + ((i - start) % 6) * 149.2,
              top: grid ? (i - start) ~/ 6 * 213.0 : 52,
              width: 133,
              height: 198,
              child: GestureDetector(
                onTap: () => onOpen(i),
                onLongPress: onHold == null ? null : () => onHold!(i),
                child: TvLift(
                  focused: active && index == i,
                  pressed: pressed && active && index == i,
                  motion: motion,
                  radius: 10,
                  scale: 1.067,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Semantics(
                      label: items[i].title,
                      button: true,
                      focused: active && index == i,
                      child: RepaintBoundary(child: poster(items[i])),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

typedef ShowExplore = void Function(DiscoverTitle item);

class ExploreShelfPage extends StatefulWidget {
  const ExploreShelfPage(this.desk, this.open, {super.key, this.mine = false, this.initial = '', this.review = false});
  final bool review;
  static _ShelfState? _review;
  static Future<Object?> inspect(String op) async {
    final s = _review;
    if (s == null ||
        !s.mounted ||
        !s.widget.review ||
        s.widget.mine ||
        !s.d.visible ||
        ModalRoute.isCurrentOf(s.context) != true ||
        s.focus != DiscoverTitle.moon.id ||
        !s.d.catalog.any((r) => r.open)) {
      return false;
    }
    if (op == 'image') return exploreFrame(s._boundary);
    if (op != 'open') return false;
    s.widget.open(DiscoverTitle.moon);
    return true;
  }

  final Discovery desk;
  final ShowExplore open;
  final bool mine;
  final String initial;
  @override
  State<ExploreShelfPage> createState() => _ShelfState();
}

class _ShelfState extends State<ExploreShelfPage> {
  int group = 0, cursor = 0;
  String? focus;
  List<DiscoverTitle>? _sorted;
  final _boundary = GlobalKey();
  Discovery get d => widget.desk;
  @override
  void initState() {
    super.initState();
    if (widget.review) {
      ExploreShelfPage._review = this;
    }
    _loadedOwner = d.lib.member;
    d.addListener(refresh);
  }

  void refresh() {
    _windows.clear();
    _lastWarm = null;
    _sorted = null;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _preload.dispose();
    if (identical(ExploreShelfPage._review, this)) ExploreShelfPage._review = null;
    d.removeListener(refresh);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.review ? RepaintBoundary(key: _boundary, child: _page()) : _page();
  final _preload = PosterQueue();
  final _positions = <(String, int), String>{};
  final _windows = <(String, int), List<DiscoverTitle>>{};
  String? category;
  int period = 0;
  int rail = 2;
  int? _lastWarm;
  String? _loadedOwner;
  bool _initial = true;

  List<DiscoverTitle> _filtered(String name, int period) {
    final key = (name, period);
    return _windows.putIfAbsent(key, () {
      final year = d.catalogDay.year;
      final pool = _sorted ??= DiscoverRanking.browse(d.catalog, today: d.catalogDay);
      final matches = pool.where((r) {
        if (period == 1 && r.year < year - 1 ||
            period == 2 && (r.year < year - 4 || r.year > year - 2) ||
            period == 3 && r.year >= year - 4) {
          return false;
        }
        return switch (name) {
          '华语' =>
            const {'华语', '粤语'}.contains(_displayArea(r.text('area'))) ||
                RegExp('中国|大陆|台湾|香港|华语').hasMatch(r.text('area')),
          '电影' => !r.series && !r.genre.contains('短片'),
          '剧集' => r.series,
          '纪录片' => r.genre.contains('纪录') || r.text('category') == '纪录',
          '全部' => true,
          _ => r.genre.contains(name) || r.text('category') == name,
        };
      });
      return matches.toList(growable: false);
    });
  }

  void _switch(String name, int next) {
    if (category == name && period == next) return;
    if (category != null && focus != null) _positions[(category!, period)] = focus!;
    category = name;
    period = next;
    cursor = 0;
    focus = _positions[(name, next)];
    _lastWarm = null;
  }

  Widget _grid() {
    final year = d.catalogDay.year;
    const labels = ['全部', '华语', '电影', '剧集', '纪录片', '动画', '综艺', '短片'];
    final periods = ['全部年份', '${year - 1}–$year', '${year - 4}–${year - 2}', '${year - 5} 及以前'];
    if (_initial) {
      final initial = widget.initial;
      category =
          labels.where((n) => initial.isNotEmpty && (n.contains(initial) || initial.contains(n))).firstOrNull ?? '全部';
      if (widget.review) focus = DiscoverTitle.moon.id;
      _initial = false;
    }
    final items = _filtered(category!, period);
    if (items.isNotEmpty) {
      if (items.elementAtOrNull(cursor)?.id != focus) {
        final remembered = items.indexWhere((e) => e.id == focus);
        cursor = (remembered < 0 ? cursor : remembered).clamp(0, items.length - 1);
      }
      focus = items[cursor].id;
      final page = cursor ~/ 12;
      if (page != _lastWarm) {
        final back = _lastWarm != null && page < _lastWarm! && page > 0;
        _lastWarm = page;
        final ahead = back ? page * 12 - 8 : page * 12 + 12;
        _preload.schedule(context, items.skip(ahead).take(8).map((i) => i.poster), width: 344, near: true);
      }
    } else {
      cursor = 0;
      focus = null;
      if (rail == 2) rail = 1;
    }
    final item = items.elementAtOrNull(cursor);
    void open(int i) {
      if (!d.visible || d.lib.member != _loadedOwner || i < 0 || i >= items.length) return;
      setState(() {
        cursor = i;
        focus = items[i].id;
        rail = 2;
      });
      widget.open(items[i]);
    }

    void move(int dx, int dy) {
      if (rail < 2) {
        if (dx != 0) {
          if (rail == 0) {
            final i = (labels.indexOf(category!) + dx).clamp(0, labels.length - 1);
            _switch(labels[i], period);
          } else {
            _switch(category!, (period + dx).clamp(0, periods.length - 1));
          }
        } else {
          rail = (rail + dy).clamp(0, items.isEmpty ? 1 : 2);
        }
        return;
      }
      if (dy < 0 && cursor < 6) {
        rail = 1;
        return;
      }
      if (dy > 0 && (cursor ~/ 6 + 1) * 6 >= items.length) return;
      cursor = (cursor + dx + dy * 6).clamp(0, items.length - 1);
      focus = items[cursor].id;
    }

    Widget tag(String label, int lane, int index, bool selected) {
      final focused = selected && rail == lane;
      return GestureDetector(
        onTap:
            () => setState(() {
              rail = lane;
              if (lane == 0) {
                _switch(label, period);
              } else {
                _switch(category!, index);
              }
            }),
        child: AnimatedContainer(
          duration: d.lib.motion ? const Duration(milliseconds: 135) : Duration.zero,
          padding: EdgeInsets.symmetric(horizontal: lane == 0 ? 13 : 10, vertical: lane == 0 ? 5 : 4),
          decoration:
              selected
                  ? TvGlass.surface(radius: 20, tint: focused ? Colors.white : const Color(0xff2b2b30), bright: focused)
                  : BoxDecoration(borderRadius: BorderRadius.circular(20), color: Colors.transparent),
          child: Text(
            label,
            style: type(
              lane == 0 ? 16 : 13,
              color:
                  focused
                      ? ink
                      : selected
                      ? Colors.white
                      : const Color(0xffbdbdc3),
              bold: selected,
            ),
          ),
        ),
      );
    }

    return VoiceSurface(
      capture: () => VoiceTarget(work: item?.tile),
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) {
          if (event is KeyUpEvent) return KeyEventResult.ignored;
          final key = event.logicalKey;
          if (_ok.contains(key)) {
            if (event is KeyDownEvent) {
              if (rail < 2) {
                setState(() => rail = items.isEmpty ? 1 : 2);
              } else {
                open(cursor);
              }
            }
          } else if (_back.contains(key)) {
            if (event is KeyDownEvent) Navigator.maybePop(context);
          } else if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
            setState(() => move(key == LogicalKeyboardKey.arrowLeft ? -1 : 1, 0));
          } else if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
            setState(() => move(0, key == LogicalKeyboardKey.arrowUp ? -1 : 1));
          } else if (key == LogicalKeyboardKey.pageUp || key == LogicalKeyboardKey.pageDown) {
            if (items.isNotEmpty) {
              setState(() {
                rail = 2;
                cursor = (cursor + (key == LogicalKeyboardKey.pageUp ? -12 : 12)).clamp(0, items.length - 1);
                focus = items[cursor].id;
              });
            }
          } else {
            return KeyEventResult.ignored;
          }
          return KeyEventResult.handled;
        },
        child: Material(
          color: ink,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned(
                top: 13,
                left: 40,
                right: 40,
                child: Row(
                  children: [
                    Text('探索', style: type(23, bold: true)),
                    const SizedBox(width: 22),
                    for (final (i, label) in labels.indexed) tag(label, 0, i, category == label),
                    const Spacer(),
                    Text(items.isEmpty ? '0 部' : '${cursor + 1} / ${items.length}', style: type(14, color: muted)),
                  ],
                ),
              ),
              Positioned(
                left: 40,
                right: 39,
                top: 57,
                child: Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          if (item != null) ...[
                            Flexible(
                              child: Text(
                                item.title,
                                style: type(18, bold: true),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Text(
                              ['${item.year}', if (item.rating != null) item.label].join('   '),
                              style: type(13, color: muted),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    for (final (i, label) in periods.indexed) tag(label, 1, i, period == i),
                  ],
                ),
              ),
              if (items.isEmpty)
                Center(child: Text('这个年份暂无匹配作品', style: type(19, color: muted)))
              else
                Positioned(
                  top: 105,
                  left: 28,
                  child: ExploreStrip(
                    title: category!,
                    items: items,
                    index: cursor,
                    active: rail == 2,
                    grid: true,
                    onOpen: open,
                    motion: d.lib.motion,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _page() {
    if (!d.visible || d.lib.member != _loadedOwner) return const Scaffold(backgroundColor: ink);
    if (!widget.mine) return _grid();
    final rows = <String, List<DiscoverTitle>>{};
    for (final r in d.wishes) {
      (rows[d.playable(r) != null ? '可以观看' : '等待准备'] ??= []).add(r);
    }
    if (rows.isEmpty) {
      return Scaffold(backgroundColor: ink, body: Center(child: Text('还没有想看的影片', style: type(23, bold: true))));
    }
    final labels = rows.keys.toList();

    group = group.clamp(0, labels.length - 1);
    final items = rows[labels[group]]!;
    final pos = items.indexWhere((e) => e.id == focus);
    cursor = (pos < 0 ? cursor : pos).clamp(0, items.length - 1);
    final item = items[cursor];
    focus = item.id;
    void open(int i) {
      if (d.visible) {
        setState(() {
          cursor = i;
          focus = items[i].id;
        });
        widget.open(items[i]);
      }
    }

    return VoiceSurface(
      capture: () => VoiceTarget(work: item.tile),
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) {
          final k = event.logicalKey;
          if (event is KeyUpEvent) return KeyEventResult.ignored;
          if (_ok.contains(k)) {
            if (event is KeyDownEvent) open(cursor);
          } else if (_back.contains(k)) {
            if (event is KeyDownEvent) Navigator.maybePop(context);
          } else if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) {
            setState(() {
              cursor = (cursor + (k == LogicalKeyboardKey.arrowLeft ? -1 : 1)).clamp(0, items.length - 1);
              focus = items[cursor].id;
            });
          } else if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) {
            setState(() {
              group = (group + (k == LogicalKeyboardKey.arrowUp ? -1 : 1)).clamp(0, labels.length - 1);
              cursor = 0;
              focus = '';
            });
          } else {
            return KeyEventResult.ignored;
          }
          return KeyEventResult.handled;
        },
        child: Material(
          color: ink,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ExploreScene(item),
              Positioned(
                left: 40,
                top: 16,
                right: 40,
                child: Row(
                  children: [
                    Text(widget.mine ? '想看' : '探索', style: type(16, bold: true)),
                    const SizedBox(width: 24),
                    for (final (i, name) in labels.indexed)
                      Padding(
                        padding: const EdgeInsets.only(right: 20),
                        child: Text(
                          name,
                          style: type(14, bold: group == i, color: group == i ? Colors.white : Colors.white54),
                        ),
                      ),
                  ],
                ),
              ),
              Positioned(
                top: 246,
                left: 28,
                child: ExploreStrip(
                  title: widget.mine && d.message(item).isNotEmpty ? d.message(item) : labels[group],
                  items: items,
                  index: cursor,
                  active: true,
                  onOpen: open,
                  motion: d.lib.motion,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final _ok = {
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.gameButtonA,
  LogicalKeyboardKey.numpadEnter,
};
final _back = {
  LogicalKeyboardKey.escape,
  LogicalKeyboardKey.goBack,
  LogicalKeyboardKey.browserBack,
  LogicalKeyboardKey.gameButtonB,
};

Future<Uint8List?> exploreFrame(GlobalKey key) async {
  await WidgetsBinding.instance.endOfFrame;
  final render = key.currentContext?.findRenderObject();
  if (render is! RenderRepaintBoundary || !render.attached || render.size.isEmpty) return null;
  final image = await render.toImage(pixelRatio: 1920 / render.size.width);
  try {
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    return png?.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

class ExploreDetail extends StatefulWidget {
  const ExploreDetail(this.desk, this.item, {required this.play, required this.open, super.key});
  static _DetailState? _review;
  static Future<Object?> inspect(String op) async {
    final s = _review;
    if (s == null) return ExploreShelfPage.inspect(op);
    if (!s.mounted || !s.r.open || !s.d.visible || ModalRoute.isCurrentOf(s.context) != true) return false;
    if (op == 'image') return exploreFrame(s._boundary);
    if (op == 'state') return s.d.status(s.r).isEmpty ? 'unsaved' : s.d.status(s.r);
    if (op == 'retry' && s.d.status(s.r) == 'later' && s.actions.contains('重试') && !s.busy) {
      await s.run('重试');
      return true;
    }
    if (op == 'want' && s.lane == 0 && s.button == 0 && s.actions.first == '想看' && !s.busy) {
      await s.run('想看');
      return s.d.saved(s.r);
    }
    return false;
  }

  final Discovery desk;
  final DiscoverTitle item;
  final void Function(Work, int) play;
  final ShowExplore open;
  @override
  State<ExploreDetail> createState() => _DetailState();
}

class _DetailState extends State<ExploreDetail> {
  Discovery get d => widget.desk;
  DiscoverTitle get r => d.current(widget.item);
  final _boundary = GlobalKey();
  int lane = 0, button = 0, actor = 0;
  Object? _down;
  bool busy = false;
  @override
  void initState() {
    super.initState();
    d.addListener(refresh);
    d.lib.addListener(refresh);
    if (r.open) ExploreDetail._review = this;
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    d.removeListener(refresh);
    d.lib.removeListener(refresh);
    if (identical(ExploreDetail._review, this)) ExploreDetail._review = null;
    super.dispose();
  }

  List<String> get actions {
    final w = d.playable(r);
    final label = w == null ? '' : d.playbackLabel(w);
    return [
      if (label.isNotEmpty) label,
      if (d.lib.networkSearch &&
          const {'account', 'space', 'disabled', 'unclear', 'later', 'release'}.contains(d.status(r)))
        '重试',
      if (d.saved(r)) '已想看' else '想看',
      if (r.text('text').isNotEmpty || r.names.isNotEmpty) '完整简介',
      if (!d.saved(r)) '不感兴趣',
    ];
  }

  String get full => [
    r.text('text'),
    [r.text('original'), _displayArea(r.text('area')), r.label].where((v) => v.isNotEmpty).join('    '),
    if (r.text('director').isNotEmpty) '导演    ${r.text('director')}',
    if (r.names.isNotEmpty) '演员    ${r.names.join('、')}',
    if (r.open) 'Wikimedia Commons    公版无声版',
    if (r.id.startsWith('maze.')) 'TVmaze    CC BY-SA',
    if (r.id.startsWith('tmdb.') || r.text('translation') == 'tmdb')
      'This product uses the TMDB API but is not endorsed or certified by TMDB.',
  ].where((s) => s.isNotEmpty).join('\n\n');
  Future<void> read() => showCinemaReading(context, r.title, full, motion: d.lib.motion);
  Future<void> run(String action) async {
    if (!mounted || !d.visible || busy || ModalRoute.of(context)?.isCurrent != true) return;
    busy = true;
    try {
      if (action == '想看') {
        await d.want(r);
      } else if (action == '已想看') {
        await d.remove(r);
      } else if (action == '重试') {
        await d.retry(r);
      } else if (action == '完整简介') {
        await read();
      } else if (action == '不感兴趣') {
        await d.hide(r);
        if (mounted) Navigator.maybePop(context);
      } else if (action == 'actor') {
        final n = r.names[actor];
        final others = d.catalog.where((x) => x.id != r.id && x.names.contains(n)).toList();
        final part = r.role(n);
        await showCinemaReading(
          context,
          n,
          [
            r.title,
            if (part.isNotEmpty) '饰  $part',
            if (others.isNotEmpty) '参演作品\n${others.map((e) => e.title).join('   ·   ')}',
          ].join('\n\n'),
          motion: d.lib.motion,
        );
      } else {
        final w = d.playable(r);
        if (w != null && d.target(w) >= 0) widget.play(w, d.target(w));
      }
    } on Object {
      if (mounted) d.hub.feedback('操作未完成，请重试');
    } finally {
      busy = false;
    }
  }

  KeyEventResult key(FocusNode _, KeyEvent e) {
    final k = e.logicalKey;
    final labels = actions;
    final selected =
        lane == 1
            ? 'actor'
            : lane < 0
            ? '完整简介'
            : labels[button.clamp(0, labels.length - 1)];
    if (_ok.contains(k)) {
      if (e.synthesized) {
        _down = null;
        return KeyEventResult.handled;
      }
      if (e is KeyDownEvent) _down = (r.id, lane, selected, actor);
      if (e is KeyUpEvent) {
        final intent = _down;
        _down = null;
        if (intent == (r.id, lane, selected, actor)) unawaited(run(selected));
      }
      return KeyEventResult.handled;
    }
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    _down = null;
    if (_back.contains(k)) {
      if (e is KeyDownEvent) {
        if (lane != 0) {
          setState(() => lane = 0);
        } else {
          Navigator.maybePop(context);
        }
      }
    } else if (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.arrowUp) {
      setState(() => lane = (lane + (k == LogicalKeyboardKey.arrowUp ? -1 : 1)).clamp(-1, r.names.isEmpty ? 0 : 1));
    } else if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) {
      final delta = k == LogicalKeyboardKey.arrowLeft ? -1 : 1;
      setState(() {
        if (lane == 1) actor = (actor + delta).clamp(0, r.names.length - 1);
        if (lane == 0) button = (button + delta).clamp(0, labels.length - 1);
      });
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(key: _boundary, child: _page());
  Widget _page() {
    final labels = actions;
    button = button.clamp(0, labels.length - 1);
    final names = r.names;
    if (names.isEmpty && lane == 1) lane = 0;
    actor = names.isEmpty ? 0 : actor.clamp(0, names.length - 1);
    final first = (actor - 4).clamp(0, (names.length - 6).clamp(0, names.length));
    return VoiceSurface(
      capture: () => VoiceTarget(work: r.tile, synopsis: r.text('text')),
      child: Focus(
        autofocus: true,
        onKeyEvent: key,
        child: Material(
          color: ink,
          child: Stack(
            fit: StackFit.expand,
            children: [
              RepaintBoundary(child: ExploreScene(r, detail: true)),
              if (lane < 0)
                Positioned(
                  left: 28,
                  top: 30,
                  width: 422,
                  height: 218,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: .06),
                        border: Border.all(color: Colors.white60, width: 2),
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                  ),
                ),
              Positioned(
                left: 40,
                top: 263,
                child: Row(
                  children: [
                    for (final (i, label) in labels.indexed)
                      Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: ActionPill(
                          focused: lane == 0 && button == i,
                          primary: i == 0,
                          iconOnly: i > 0 && (lane != 0 || i != button),
                          icon: switch (label) {
                            '想看' => TvIcons.add,
                            '已想看' => TvIcons.check_rounded,
                            '重试' => TvIcons.refresh_rounded,
                            '完整简介' => TvIcons.info_outline_rounded,
                            '不感兴趣' => TvIcons.remove_circle_outline_rounded,
                            _ => TvIcons.play_arrow_rounded,
                          },
                          label: label,
                          onTap: () => unawaited(run(label)),
                        ),
                      ),
                    if (d.saved(r) && d.status(r) != 'ready')
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 350),
                        child: Text(
                          d.message(r),
                          style: type(14, color: muted),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                ),
              ),
              if (names.isNotEmpty) ...[
                Positioned(left: 40, top: 335, child: Text('演员阵容', style: type(21, bold: true))),
                for (int i = first; i < first + 6 && i < names.length; i++)
                  Positioned(
                    left: 15 + 149.5 * (i - first),
                    top: 376,
                    width: 146,
                    child: GestureDetector(
                      onTap: () {
                        actor = i;
                        unawaited(run('actor'));
                      },
                      child: Column(
                        children: [
                          SizedBox.square(
                            dimension: 84,
                            child: TvLift(
                              focused: lane == 1 && actor == i,
                              radius: 42,
                              motion: d.lib.motion,
                              child: ClipOval(
                                child: _photo(
                                  r.face(names[i]),
                                  198,
                                  ColoredBox(
                                    color: const Color(0xff34363e),
                                    child: Center(child: Text(names[i].characters.first, style: type(30, bold: true))),
                                  ),
                                  alignment: const Alignment(0, -.5),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 9),
                          Text(names[i], style: type(14, bold: true), maxLines: 1, overflow: TextOverflow.ellipsis),
                          Text(
                            r.role(names[i]),
                            style: type(14, color: muted),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ),
              ] else
                Positioned(
                  top: 348,
                  left: 40,
                  width: 522,
                  child: Text(full, style: type(15, color: muted), maxLines: 5, overflow: TextOverflow.fade),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
