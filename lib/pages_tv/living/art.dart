import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'album.dart';
import 'cinema_hero.dart';
import 'library.dart';
import 'motion.dart';
import 'row_window.dart';
import 'series_images.dart';
import 'tv_icons.dart';
import 'weekly.dart';

const ink = Color(0xff090b10);
const muted = Color(0xffc2c7cf);

enum TvPage {
  home('首页'),
  library('影视库'),
  video('视频'),
  live('直播'),
  music('音乐'),
  mine('我的'),
  search('搜索'),
  settings('设置');

  const TvPage(this.label);
  final String label;
  static const adult = [search, home, library, video, live, music, mine];
  static const children = [search, home, mine];
  static const panels = [library, video, live, music, search];
}

abstract final class TvType {
  static const hero = 48.0, page = 28.0, section = 20.0, action = 17.0, body = 16.0, caption = 14.0;
  // Badges, keys and clock numerals also have constrained physical slots.
  static double resolve(double size) => switch (size) {
    < 11 => size,
    <= 14.5 => caption,
    <= 16 => body,
    <= 18 => action,
    <= 23 => section,
    <= 31 => page,
    _ => size,
  };
}

TextStyle type(double size, {Color color = Colors.white, bool bold = false, double spacing = 0}) => TextStyle(
  fontFamily: 'LivingLatin',
  fontFamilyFallback: const ['LivingSans', 'Noto Sans CJK SC', 'sans-serif'],
  fontFeatures: const [ui.FontFeature.tabularFigures()],
  fontSize: TvType.resolve(size),
  height: 1.23,
  letterSpacing: spacing,
  color: color,
  fontWeight:
      bold
          ? FontWeight.w700
          : size <= 14.5 || size == TvType.action
          ? FontWeight.w500
          : FontWeight.w400,
);

TextStyle filmTitleStyle(Work item, double size) => type(size, bold: true).copyWith(
  fontSize: size,
  height: 1.1,
  letterSpacing: item.title.length <= 5 ? .25 : -.45,
  shadows: size > 16 ? const [Shadow(blurRadius: 10, color: Colors.black38)] : null,
);

class Backdrop extends StatelessWidget {
  const Backdrop({super.key, required this.image, this.full = false, this.motion = true, this.album});
  final String image;
  final bool full;
  final bool motion;
  final String? album;

  @override
  Widget build(BuildContext context) => Positioned(
    top: 0,
    left: 0,
    right: 0,
    height: full ? 540 : 393,
    child:
        !full && album == null
            ? _HeroLayer(provider: heroProvider(image), motion: motion)
            : Stack(
              fit: StackFit.expand,
              children: [
                AnimatedSwitcher(
                  duration: motion ? const Duration(milliseconds: 230) : Duration.zero,
                  switchInCurve: Curves.easeOut,
                  layoutBuilder:
                      (current, previous) => Stack(
                        fit: StackFit.expand,
                        children: [if (previous.isNotEmpty) previous.last, if (current != null) current],
                      ),
                  child: RepaintBoundary(
                    key: ValueKey(album ?? image),
                    child:
                        album == null
                            ? Image.asset(
                              image,
                              fit: BoxFit.cover,
                              alignment: const Alignment(.43, -.2),
                              gaplessPlayback: true,
                            )
                            : AlbumArt(title: album!),
                  ),
                ),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [Color(0xff090b10), Color(0xd8090b10), Color(0x89090b10), Color(0x00090b10)],
                      stops: [0, .2, .43, .69],
                    ),
                  ),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: const [Color(0xd9090b10), Color(0x00090b10), Color(0x00090b10), ink],
                      stops: [0, .3, if (full) .55 else .59, 1],
                    ),
                  ),
                ),
              ],
            ),
  );
}

AssetImage heroProvider(String path) => AssetImage('assets/living/hero-${path.split('/').last.split('.').first}.webp');

/// Keep the current image opaque until the next decoded banner is ready.
/// Applying alpha directly to the incoming image avoids a full-screen saveLayer.
class _HeroLayer extends StatefulWidget {
  const _HeroLayer({required this.provider, required this.motion});
  final ImageProvider<Object> provider;
  final bool motion;
  @override
  State<_HeroLayer> createState() => _HeroLayerState();
}

class _HeroLayerState extends State<_HeroLayer> with SingleTickerProviderStateMixin {
  late final fade = AnimationController(
    vsync: this,
    value: 1,
    duration: const Duration(milliseconds: 255),
    animationBehavior: AnimationBehavior.preserve,
  );
  late ImageProvider<Object> current = widget.provider;
  ImageProvider<Object>? previous;
  int generation = 0;
  Timer? _slowImage;
  bool _waiting = false;

  @override
  void didUpdateWidget(_HeroLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.motion) {
      generation++;
      _slowImage?.cancel();
      _waiting = false;
      fade.value = 1;
      current = widget.provider;
      previous = null;
    } else if (oldWidget.provider != widget.provider) {
      _load(widget.provider, ++generation);
    }
  }

  Future<void> _load(ImageProvider<Object> provider, int ticket) async {
    // Network and bundled images share one transition. A late completion
    // cannot reintroduce a poster after another card has taken focus.
    _slowImage?.cancel();
    if (provider == current) {
      _waiting = false;
      return;
    }
    if (provider is! AssetImage) {
      _slowImage = Timer(const Duration(milliseconds: 450), () {
        if (mounted && ticket == generation) setState(() => _waiting = true);
      });
    }
    // The rail already coalesces fast direction changes.
    final start = TvMotion.beginImage();
    await precacheImage(provider, context, onError: (_, _) {});
    TvMotion.readyImage(start);
    if (!mounted || ticket != generation) return;
    _slowImage?.cancel();
    setState(() {
      previous =
          _waiting
              ? null
              : fade.value < .5 && previous != null
              ? previous
              : current;
      _waiting = false;
      current = provider;
    });
    await fade.forward(from: 0);
    if (mounted && fade.isCompleted) setState(() => previous = null);
  }

  @override
  void dispose() {
    _slowImage?.cancel();
    fade.dispose();
    super.dispose();
  }

  Widget _frame(ImageProvider<Object> provider, Animation<double>? alpha) {
    final image = Image(
      image: provider,
      key: ValueKey(provider),
      fit: BoxFit.cover,
      alignment: const Alignment(0, -.34),
      filterQuality: FilterQuality.low,
      opacity: alpha,
      errorBuilder: (_, _, _) => const ColoredBox(color: ink),
    );
    return image;
  }

  @override
  Widget build(BuildContext context) =>
      _waiting
          ? const ColoredBox(color: ink)
          : RepaintBoundary(
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Both remote layers share the scrim. Blend each texture directly
                // instead of repeatedly allocating a full-screen offscreen surface.
                if (previous != null) _frame(previous!, null),
                if (previous != null && previous is! AssetImage && current is AssetImage) const _Vignette(),
                _frame(current, fade),
                if (current is! AssetImage) const _Vignette(),
              ],
            ),
          );
}

class _Vignette extends StatelessWidget {
  const _Vignette();
  @override
  Widget build(BuildContext context) => const DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(colors: [Color(0xb8090b10), Color(0x70090b10), Color(0x00090b10)], stops: [0, .31, .7]),
    ),
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x42090b10), Colors.transparent, Color(0x38090b10), ink],
          stops: [0, .23, .51, 1],
        ),
      ),
    ),
  );
}

// Different roles have different decode bounds. Reuse a cache key within each tier.
ImageProvider<Object> visualProvider(String url, {required int width}) {
  if (url.startsWith('visual-cache:')) return ResizeImage(FileImage(cachedVisualFile(url)), width: width);
  final file = WeeklyArt.cached(url);
  if (file != null) return ResizeImage(FileImage(file), width: width);
  final local = WeeklyArt.asset(url) ?? seriesImages[url] ?? (url.startsWith('assets/living/') ? url : null);
  return ResizeImage(local == null ? NetworkImage(url) : AssetImage(local) as ImageProvider<Object>, width: width);
}

ImageProvider<Object> publicPoster(String url) => visualProvider(url, width: 384);

class FilmMark extends StatelessWidget {
  const FilmMark(this.item, {super.key, this.height = 56, this.width = 430});
  final Work item;
  final double width, height;
  @override
  Widget build(BuildContext context) {
    final name = item.displayTitle;
    final twoLines = height >= 48 && name.characters.length > 10;
    final size = twoLines ? height * .43 : (height * .86).clamp(12.0, TvType.hero);
    final fallback = FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: SizedBox(
        width: twoLines ? width : null,
        child: Text(
          name,
          maxLines: twoLines ? 2 : 1,
          overflow: TextOverflow.ellipsis,
          style: filmTitleStyle(item, size),
        ),
      ),
    );
    final mark = item.clearLogo;
    return SizedBox(
      width: width,
      height: height,
      child:
          mark.isEmpty
              ? fallback
              : Image(
                key: ValueKey(mark),
                image: visualProvider(mark, width: width > 240 ? 864 : 320),
                semanticLabel: name,
                fit: BoxFit.contain,
                alignment: Alignment.centerLeft,
                color: item.info['monochrome'] == '1' ? Colors.white : null,
                colorBlendMode: BlendMode.srcIn,
                errorBuilder: (_, _, _) => fallback,
                frameBuilder: (_, child, frame, _) {
                  if (frame == null) return fallback;
                  // Only reviewed dark-on-white masters need luminance masking.
                  if (item.info['mask'] != 'whitePaper') return child;
                  return ColorFiltered(
                    colorFilter: const ColorFilter.matrix(<double>[
                      0,
                      0,
                      0,
                      0,
                      255,
                      0,
                      0,
                      0,
                      0,
                      255,
                      0,
                      0,
                      0,
                      0,
                      255,
                      -0.7,
                      -2.1,
                      -0.2,
                      0,
                      750,
                    ]),
                    child: child,
                  );
                },
              ),
    );
  }
}

class PosterQueue {
  final _active = <(String, int)>{};
  final _queue = <(String, int)>[];
  Timer? _idle;
  bool _disposed = false;
  void schedule(BuildContext context, Iterable<String?> urls, {int width = 384, bool near = false}) {
    if (_disposed || const bool.fromEnvironment('FLUTTER_TEST')) return;
    _idle?.cancel();
    _queue.clear();
    for (final url in urls) {
      if (url == null ||
          (!url.startsWith('https://') && !url.startsWith('assets/living/') && !url.startsWith('visual-cache:')) ||
          _active.contains((url, width)) ||
          _queue.contains((url, width))) {
        continue;
      }
      _queue.add((url, width));
      if (_queue.length == 8) break;
    }
    if (_queue.isEmpty) return;
    _idle = Timer(Duration(milliseconds: near ? 35 : 175), () {
      _idle = null;
      _pump(context);
    });
  }

  void _pump(BuildContext context) {
    if (_disposed || _idle != null || !context.mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) return;
    while (_active.length < 2 && _queue.isNotEmpty) {
      final url = _queue.removeAt(0);
      _active.add(url);
      // Flutter's image cache already shares pending and resolved decodes.
      // A failed or evicted entry must be eligible again on the next pass.
      unawaited(
        precacheImage(visualProvider(url.$1, width: url.$2), context, onError: (_, _) {}).whenComplete(() {
          _active.remove(url);
          if (context.mounted) _pump(context);
        }),
      );
    }
  }

  void dispose() {
    _disposed = true;
    _idle?.cancel();
    _queue.clear();
  }
}

/// Public sources can provide a poster instead of a wide backdrop. Use a
/// single bounded thumbnail for both the shelf and hero, including failures.
class OnlineArt extends StatelessWidget {
  const OnlineArt(this.item, {this.wide = false, super.key});
  final bool wide;
  final Work item;
  @override
  Widget build(BuildContext context) {
    final tone = [0xff235469, 0xff784834, 0xff643b58, 0xff2a5e53, 0xff494273][item.title.hashCode % 5];
    final fallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(tone), const Color(0xff171d28)],
        ),
      ),
      child: Center(
        child: Icon(
          item.online!.series ? TvIcons.video_library_outlined : TvIcons.local_movies_outlined,
          color: Colors.white60,
          size: 31,
        ),
      ),
    );
    final image = wide ? item.backdrop : item.image;
    if (!image.startsWith('https://') && !image.startsWith('visual-cache:') && !image.startsWith('assets/living/')) {
      return fallback;
    }
    return Image(
      image: publicPoster(image),
      fit: BoxFit.cover,
      alignment: const Alignment(0, -.36),
      filterQuality: FilterQuality.low,
      errorBuilder: (_, _, _) => fallback,
      frameBuilder: (_, child, frame, _) => frame == null ? fallback : child,
    );
  }
}

class FeaturedBackdrop extends StatelessWidget {
  const FeaturedBackdrop({super.key, required this.item, required this.motion});
  final Work item;
  final bool motion;
  @override
  Widget build(BuildContext context) {
    if (item.isMusic) return Backdrop(image: item.image, album: item.title, motion: motion);
    final local = item.image.startsWith('assets/living/') && !item.image.startsWith('assets/living/role-');
    final url = item.backdrop;
    final enabled = TvMotion.dissolve && motion && !MediaQuery.disableAnimationsOf(context);
    if (local || url.isNotEmpty) {
      return Positioned.fill(
        child: _HeroLayer(
          provider: local ? heroProvider(item.image) : visualProvider(url, width: 1920),
          motion: enabled,
        ),
      );
    }
    // Artwork without a wide master keeps its natural composition. A small landscape
    // or a full portrait sits to the right, never stretched into a page background.
    final portrait = item.posterArt;
    final art = portrait.isNotEmpty ? portrait : item.landscape;
    final tone = [0xff523a31, 0xff173d4e, 0xff433851, 0xff20463b, 0xff583544][item.id.hashCode % 5];
    return Positioned.fill(
      child: RepaintBoundary(
        child: Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(center: const Alignment(.50, -.22), radius: .80, colors: [Color(tone), ink]),
              ),
            ),
            if (art.isNotEmpty)
              Positioned(
                top: 28,
                right: portrait.isNotEmpty ? 110 : 40,
                width: portrait.isNotEmpty ? 280 : 422,
                height: 415,
                child: Image(
                  key: ValueKey(art),
                  image: visualProvider(art, width: 640),
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            const _Vignette(),
          ],
        ),
      ),
    );
  }
}

class TitleBlock extends StatelessWidget {
  const TitleBlock(this.item, {super.key, this.details = false, this.update = ''});
  final Work item;
  final bool details;
  final String update;
  @override
  Widget build(BuildContext context) {
    final episode = update.isEmpty ? item.episodeLabel : '';
    final line = [
      if (update.isNotEmpty) update,
      // Keep a localised caption for reviewed foreign title art, never
      // repeat a native wordmark or its plain-text fallback.
      if (item.clearLogo.isNotEmpty &&
          (item.info['mask'] == 'whitePaper' || item.info['logoLanguage'] == 'en') &&
          RegExp('[一-龥]').hasMatch(item.displayTitle))
        item.displayTitle,
      if (item.year > 0) item.year.toString(),
      if (item.genre.isNotEmpty && !const {'网盘', '本地', '在线'}.contains(item.genre) && !_looksLikeSource(item.genre))
        item.genre,
      if (episode.isNotEmpty) episode,
      if (item.ratingLabel.isNotEmpty) item.ratingLabel,
    ].join('  ·  ');
    final width = details ? 590.0 : 394.0;
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          FilmMark(item, height: details ? 64 : 60, width: width),
          if (line.isNotEmpty) ...[
            const SizedBox(height: 9),
            Text(
              line,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type(details ? 14 : 13, bold: !details, color: const Color(0xfff1f1f3)),
            ),
          ],
          if (item.summary.isNotEmpty) ...[
            const SizedBox(height: 9),
            SizedBox(
              width: details ? width : 298,
              child: Text(
                item.summary,
                maxLines: details ? 3 : 2,
                overflow: TextOverflow.ellipsis,
                style: type(details ? 16 : 13, color: const Color(0xffdedee2)).copyWith(height: 1.42),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

bool _looksLikeSource(String value) => RegExp(r'资源|网盘|TVBox|https?:', caseSensitive: false).hasMatch(value);

class ActionPill extends StatelessWidget {
  const ActionPill({
    super.key,
    required this.icon,
    required this.label,
    required this.focused,
    required this.onTap,
    this.primary = false,
    this.pressed = false,
    this.iconOnly = false,
  });
  final IconData icon;
  final String label;
  final bool focused;
  final bool primary;
  final bool pressed;
  final bool iconOnly;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = focused ? ink : Colors.white;
    return Semantics(
      button: true,
      label: label,
      focused: focused,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        child: TvLift(
          focused: focused,
          pressed: pressed,
          scale: iconOnly ? 1.136 : 1.071,
          rim: false,
          radius: 23,
          child: Container(
            height: 32,
            constraints: BoxConstraints(
              minWidth:
                  iconOnly
                      ? 32
                      : primary
                      ? 110
                      : 0,
            ),
            padding: EdgeInsets.symmetric(horizontal: iconOnly ? 8 : 16),
            decoration:
                focused
                    ? TvGlass.surface(radius: 23, tint: const Color(0xfaffffff), bright: true)
                    : icon == TvIcons.chevron_right_rounded
                    ? null
                    : TvGlass.surface(radius: 23, tint: const Color(0x77090b0f)),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: iconOnly ? 20 : 18, color: color),
                if (!iconOnly) ...[
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type(TvType.action, bold: true, color: color),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Scoped to one mounted rail builder. An outer rebuild (library changes,
/// membership, artwork or preferences) drops every cached closure at once.
class ShelfFaces {
  final _tiles = <int, ({bool focused, bool pressed, Widget child})>{};
  Widget tile(int slot, bool focused, bool pressed, Widget Function() build) {
    final saved = _tiles[slot];
    if (saved != null && saved.focused == focused && saved.pressed == pressed) return saved.child;
    if (_tiles.length >= 12) _tiles.removeWhere((index, _) => (index - slot).abs() > 6);
    final child = build();
    _tiles[slot] = (focused: focused, pressed: pressed, child: child);
    return child;
  }
}

class Shelf extends StatelessWidget {
  const Shelf({
    super.key,
    required this.label,
    required this.items,
    required this.library,
    required this.selected,
    required this.onOpen,
    required this.motion,
    this.pressed = false,
    this.cursor = 0,
    this.faces,
    this.home = false,
    this.onHold,
  });
  // The artwork subtree is immutable for the lifetime of each Work
  // projection. Reuse it when only lift, progress or focus changes.
  final ShelfFaces? faces;
  static final _faces = Expando<Widget>();
  static final _homeFaces = Expando<Widget>();
  final String label;
  final List<Work> items;
  final LivingLibrary library;
  final int selected;
  final int cursor;
  final bool home;
  final bool pressed;
  final ValueChanged<int> onOpen;
  final ValueChanged<int>? onHold;
  final bool motion;

  @override
  Widget build(BuildContext context) {
    const visible = 5;
    final gap = home ? 20.0 : 13.5;
    final width = home ? 160.0 : 162.0;
    return SizedBox(
      width: home ? 880 : 864,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (label.isNotEmpty) ...[
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type(
                home ? 16 : 20,
                bold: true,
                color: home && selected < 0 ? const Color(0xffdedee1) : Colors.white,
              ),
            ),
            SizedBox(height: home ? 8 : 14),
          ],
          SizedBox(
            height: 137,
            child: RowWindow(
              axis: Axis.horizontal,
              first: (cursor - visible + 1).clamp(0, items.length),
              total: items.length,
              visible: visible,
              stride: width + gap,
              spacing: gap,
              bleed: 10,
              motion: motion,
              rowBuilder: (i) => faces?.tile(i, selected == i, selected == i && pressed, () => _card(i)) ?? _card(i),
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(int i) {
    final item = items[i];
    final focused = selected == i;
    final cache = home ? _homeFaces : _faces;
    final progress = library.progress(item);
    final onArtwork = !item.isMusic && (home || item.landscape.isEmpty);
    final baked = home && !item.isMusic && item.landscape.isNotEmpty;
    final resume = label == '继续观看' || (label.isEmpty && progress > 0) ? library.resumeLabel(item) : '';
    final update =
        resume.isNotEmpty
            ? resume
            : label == '继续观看' || label == '追剧更新'
            ? library.homeUpdate(item)
            : '';
    final date = label == '最近添加' ? library.addedOn(item) : null;
    final sub =
        update.isNotEmpty
            ? update
            : date != null
            ? '${date.month} 月 ${date.day} 日添加'
            : focused || onArtwork
            ? tileInformation(item)
            : '';
    return Semantics(
      key: ValueKey('tile-${item.id}'),
      label: onArtwork ? item.displayTitle : null,
      button: true,
      focused: focused,
      child: GestureDetector(
        onTap: () => onOpen(i),
        onLongPress: onHold == null ? null : () => onHold!(i),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TvLift(
              focused: focused,
              pressed: focused && pressed,
              motion: motion,
              radius: home ? 10 : 8,
              scale: home ? 1.08 : 1.066,
              child: CinemaHero(
                item: item,
                enabled: focused && motion && !item.isMusic,
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: ClipRRect(
                    clipBehavior: baked ? Clip.none : Clip.antiAlias,
                    borderRadius: BorderRadius.circular(home ? 10 : 8),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        cache[item] ??= RepaintBoundary(
                          child: WideTileArt(
                            item,
                            showFallbackTitle: onArtwork && item.landscape.isEmpty,
                            plate: baked,
                          ),
                        ),
                        if (baked)
                          TvDepthCaption(
                            title: item.displayTitle,
                            style: filmTitleStyle(item, 16),
                            focused: focused,
                            motion: motion,
                          ),
                        if (progress > 0) TileProgress(progress, rounded: baked),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 7),
            if (!onArtwork)
              Text(
                item.displayTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type(14.4, bold: focused, color: focused ? Colors.white : muted),
              ),
            if (sub.isNotEmpty)
              Text(
                sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type(TvType.caption, color: focused ? Colors.white : muted).copyWith(height: 1.12),
              ),
          ],
        ),
      ),
    );
  }
}

String tileInformation(Work item) {
  if (item.isMusic) return item.genre;
  if (item.online?.series ?? false) return item.episodeLabel;
  return [
    if (item.year > 0) '${item.year}',
    if (!const {'网盘', '本地', '在线', '电影', ''}.contains(item.genre)) item.genre,
  ].join(' · ');
}

/// A real landscape or a composed, uncut portrait. Never stretch a poster to
/// 16:9. Do not start a second artwork request while a valid tile is loading.
class WideTileArt extends StatelessWidget {
  const WideTileArt(this.item, {super.key, this.showFallbackTitle = false, this.plate = false});
  final bool plate;
  final Work item;
  final bool showFallbackTitle;

  @override
  Widget build(BuildContext context) {
    if (item.isMusic) return AlbumArt(title: item.title);
    final wide = item.landscape;
    if (wide.isEmpty) return _fallback();
    if (plate) {
      return _ShelfPlate(key: ValueKey(wide), source: wide, fallback: _fallback);
    }
    return ColoredBox(
      color: const Color(0xff1c2028),
      child: Image(
        key: ValueKey(wide),
        image: visualProvider(wide, width: 384),
        fit: BoxFit.contain,
        filterQuality: FilterQuality.low,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => _fallback(),
      ),
    );
  }

  Widget _fallback() {
    const tones = [0xff304b61, 0xff604433, 0xff644259, 0xff295045, 0xff474367];
    final poster = item.posterArt;
    final name = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
      child: Center(
        child: ExcludeSemantics(
          child: RichText(
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            text: TextSpan(text: item.displayTitle, style: filmTitleStyle(item, 15)),
          ),
        ),
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(tones[item.id.hashCode % tones.length]), const Color(0xff10131d)],
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (showFallbackTitle) Expanded(child: name),
          if (poster.isNotEmpty)
            AspectRatio(
              aspectRatio: 2 / 3,
              child: Image(
                image: visualProvider(poster, width: 384),
                fit: BoxFit.contain,
                filterQuality: FilterQuality.low,
                excludeFromSemantics: true,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
            ),
        ],
      ),
    );
  }
}

/// The 160 × 90 home face retains a single rounded texture while moving.
/// The caption remains a separate, accessible focus plane. A failed thumbnail
/// goes back to the complete portrait instead of fetching a different title.
class _ShelfPlate extends StatefulWidget {
  const _ShelfPlate({required super.key, required this.source, required this.fallback});
  final String source;
  final Widget Function() fallback;
  @override
  State<_ShelfPlate> createState() => _ShelfPlateState();
}

class _ShelfPlateState extends State<_ShelfPlate> {
  ui.Image? _face;
  ImageStream? _stream;
  bool _failed = false;
  late final _listener = ImageStreamListener(_draw, onError: (_, _) => _fail());

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_stream != null || _face != null || _failed) return;
    final stream = _stream = visualProvider(widget.source, width: 384).resolve(createLocalImageConfiguration(context));
    stream.addListener(_listener);
  }

  void _detach() {
    _stream?.removeListener(_listener);
    _stream = null;
  }

  void _fail() {
    _detach();
    if (mounted) setState(() => _failed = true);
  }

  void _draw(ImageInfo info, bool sync) {
    _detach();
    try {
      if (!mounted) return;
      const rect = Rect.fromLTWH(0, 0, 320, 180);
      const shade = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0x00000000), Color(0xc5000000)],
        stops: [.30, 1],
      );
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..clipRRect(RRect.fromRectAndRadius(rect, const Radius.circular(20)));
      canvas.drawColor(const Color(0xff1c2028), BlendMode.src);
      paintImage(canvas: canvas, rect: rect, image: info.image, fit: BoxFit.contain, filterQuality: FilterQuality.low);
      canvas.drawRect(rect, Paint()..shader = shade.createShader(rect));
      final picture = recorder.endRecording();
      try {
        final image = picture.toImageSync(320, 180);
        setState(() {
          _face?.dispose();
          _face = image;
        });
      } finally {
        picture.dispose();
      }
    } on Object {
      _fail();
    } finally {
      info.dispose();
    }
  }

  @override
  void dispose() {
    _detach();
    _face?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_face != null) return RawImage(image: _face, fit: BoxFit.fill, filterQuality: FilterQuality.low);
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: _failed ? widget.fallback() : const ColoredBox(color: Color(0xff1c2028)),
    );
  }
}

class TileProgress extends StatelessWidget {
  const TileProgress(this.value, {super.key, this.rounded = false});
  final double value;
  final bool rounded;

  @override
  Widget build(BuildContext context) {
    final progress = value.isFinite ? value.clamp(0.0, 1.0) : 0.0;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      height: 27.3,
      child: Semantics(
        value: '${(progress * 100).round()}%',
        child: CustomPaint(painter: _ResumeBar(progress, rounded)),
      ),
    );
  }
}

/// The precomposed home texture already owns its corners. Draw just the
/// bottom shade and two strokes instead of clipping the whole moving card.
class _ResumeBar extends CustomPainter {
  const _ResumeBar(this.progress, this.rounded);
  final double progress;
  final bool rounded;
  static const shade = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Colors.transparent, Color(0x99000000)],
  );

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 16 || size.height < 8.3) return;
    final rect = Offset.zero & size;
    final radius = rounded ? const Radius.circular(10) : Radius.zero;
    final paint = Paint()..shader = shade.createShader(rect);
    canvas.drawRRect(RRect.fromRectAndCorners(rect, bottomLeft: radius, bottomRight: radius), paint);
    paint.shader = null;
    void stroke(double fraction, Color color) {
      final bar = Rect.fromLTWH(8, size.height - 8.3, (size.width - 16) * fraction, 2.3);
      canvas.drawRRect(RRect.fromRectAndRadius(bar, const Radius.circular(1.15)), paint..color = color);
    }

    stroke(1, Colors.white30);
    if (progress > 0) stroke(progress, Colors.white);
  }

  @override
  bool shouldRepaint(_ResumeBar oldDelegate) => progress != oldDelegate.progress || rounded != oldDelegate.rounded;
}
