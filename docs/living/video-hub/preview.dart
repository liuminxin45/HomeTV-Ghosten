// Isolated TV design study. No network, platform credentials or player.
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/main_living.dart' show loadLivingFonts;
import 'package:ghosten_player/pages_tv/living/art.dart' show ink, type;
import 'package:ghosten_player/pages_tv/living/motion.dart';
import 'package:ghosten_player/pages_tv/living/tv_icons.dart';

const root = 'docs/living/video-hub';
const paper = Colors.white;
const sub = Color(0xffc5c9d1);
const dim = Color(0xffabb0ba);
const bg = Color(0xff090a0e);
const up = LogicalKeyboardKey.arrowUp,
    down = LogicalKeyboardKey.arrowDown,
    left = LogicalKeyboardKey.arrowLeft,
    right = LogicalKeyboardKey.arrowRight,
    ok = LogicalKeyboardKey.select,
    menu = LogicalKeyboardKey.contextMenu,
    back = LogicalKeyboardKey.escape;

const records = [
  ('捡起一台老相机', '林间暗房', '12:36', '2 小时前'),
  ('开往海边的慢车', '一站风景', '24:08', '27 分钟前'),
  ('旺角，凌晨两点', '深夜食记', '09:42', '1 小时前'),
  ('和橘猫住了三年', '阿布和猫', '06:15', '上周'),
  ('飞过土星环', '深空研究所', '16:20', '昨天'),
  ('东京雨夜漫步', '都市散步', '41:27', '3 天前'),
  ('听见鲸的呼吸', '蓝色一潜', '20:08', '4 天前'),
  ('把书房搬进客厅', '小木工坊', '11:32', '上周'),
  ('沙漠里的老车', '公路手记', '15:12', '两周前'),
  ('等一场日照金山', '山野放映室', '18:26', '2 天前'),
];
const tabs = ['精选', '关注', '短剧', '稍后看'];
const srcLabels = ['全部来源', '哔哩哔哩', 'YouTube'];
const picks = [0, 1, 2, 4, 3], continued = [6, 7, 5, 8, 9];
final art = <ui.Image>[];
Widget label(
  String value,
  double size, {
  bool bold = false,
  Color color = paper,
  double spacing = 0,
  int lines = 1,
  bool shadow = false,
}) => Text(
  value,
  maxLines: lines,
  overflow: TextOverflow.ellipsis,
  style: type(size, bold: bold, color: color, spacing: spacing).copyWith(
    fontSize: size,
    height: 1.23,
    shadows: shadow ? const [Shadow(blurRadius: 11, offset: Offset(0, .6), color: Color(0x63000000))] : null,
  ),
);
Widget place(double x, double y, Widget child, {double? w, double? h}) =>
    Positioned(left: x, top: y, width: w, height: h, child: child);
Widget pic(int index, {double radius = 0, Alignment align = Alignment.center}) {
  final image = CustomPaint(painter: _Still(index, align), child: const SizedBox.expand());
  return RepaintBoundary(
    child: radius == 0 ? image : ClipRRect(borderRadius: BorderRadius.circular(radius), child: image),
  );
}

class _Still extends CustomPainter {
  const _Still(this.index, this.align);
  final int index;
  final Alignment align;
  @override
  void paint(Canvas canvas, Size size) {
    final im =
        art[index == 9
            ? 0
            : index == 10
            ? 2
            : 1];
    final w = im.width.toDouble(), h = im.height.toDouble();
    final tile =
        index >= 9
            ? Rect.fromLTWH(0, 0, w, h)
            : Rect.fromLTWH(index % 3 * w / 3, index ~/ 3 * h / 3, w / 3, h / 3).deflate(2);
    final fit = applyBoxFit(BoxFit.cover, tile.size, size);
    canvas.drawImageRect(
      im,
      align.inscribe(fit.source, tile),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.medium,
    );
  }

  @override
  bool shouldRepaint(_Still old) => old.index != index || old.align != align;
}

Widget shade(List<Color> colors, List<double> stops, {bool across = false}) => DecoratedBox(
  decoration: BoxDecoration(
    gradient: LinearGradient(
      begin: across ? Alignment.centerLeft : Alignment.topCenter,
      end: across ? Alignment.centerRight : Alignment.bottomCenter,
      colors: colors,
      stops: stops,
    ),
  ),
);
Widget glass(
  Widget child, {
  bool lit = false,
  double radius = 24,
  Color tint = const Color(0x7e151920),
  bool frost = false,
}) => TvGlass(radius: radius, tint: lit ? const Color(0xfffcfcfe) : tint, bright: lit, frost: frost, child: child);
Widget action(IconData icon, bool active, {String title = '', bool marked = false, double sz = 35}) {
  final c = active ? ink : paper;
  return TvLift(
    focused: active,
    radius: 24,
    rim: false,
    scale: 1.055,
    child: glass(
      SizedBox(
        height: sz,
        width: title.isEmpty ? sz : null,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: title.isEmpty ? 0 : 15),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(marked ? TvIcons.check_rounded : icon, color: c, size: title.isEmpty ? 20 : 21),
              if (title.isNotEmpty) ...[const SizedBox(width: 4), label(title, 16, color: c, bold: true)],
            ],
          ),
        ),
      ),
      lit: active,
    ),
  );
}

Widget avatar(int i, double d) => SizedBox.square(
  dimension: d,
  child: DecoratedBox(
    position: DecorationPosition.foreground,
    decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(width: .8, color: const Color(0x40ffffff))),
    child: pic(i, radius: d, align: i == 9 ? Alignment.centerRight : Alignment.center),
  ),
);
Widget _badge(String txt) => DecoratedBox(
  decoration: BoxDecoration(borderRadius: BorderRadius.circular(3.2), color: const Color(0x32ffffff)),
  child: Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1), child: label(txt, 10.6, bold: true)),
);

class _ProviderIcon extends CustomPainter {
  const _ProviderIcon(this.source, this.c);
  final int source;
  final Color c;
  @override
  void paint(Canvas canvas, Size s) {
    canvas.scale(s.width / 24, s.height / 24);
    final stroke =
        Paint()
          ..color = c
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.05
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round;
    if (source == 1) {
      canvas.drawLine(const Offset(6, 2), const Offset(10, 6.3), stroke);
      canvas.drawLine(const Offset(18, 2), const Offset(14, 6.3), stroke);
      canvas.drawRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(1.6, 6.3, 20.8, 15), const Radius.circular(4)),
        stroke,
      );
      for (final x in [8.0, 16.0]) {
        canvas.drawLine(Offset(x, 12), Offset(x, 15), stroke..strokeWidth = 2.5);
      }
    } else {
      canvas.drawRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(.5, 4.2, 23, 15.6), const Radius.circular(4.5)),
        Paint()..color = const Color(0xffff0033),
      );
      canvas.drawPath(
        Path()
          ..moveTo(10, 8.2)
          ..lineTo(16, 12)
          ..lineTo(10, 15.8)
          ..close(),
        Paint()..color = paper,
      );
    }
  }

  @override
  bool shouldRepaint(_ProviderIcon old) => old.source != source || old.c != c;
}

Widget provider(int i, Color c, {double size = 18}) =>
    i == 0
        ? Icon(TvIcons.grid_view_rounded, size: size, color: c)
        : CustomPaint(size: Size.square(size), painter: _ProviderIcon(i, c));

enum Area { hero, first, second, tab, source, channels, creators, episode, player, drama, parts, info, portrait }

class HubStudy extends StatefulWidget {
  const HubStudy({super.key});
  @override
  State<HubStudy> createState() => StudyState();
}

class StudyState extends State<HubStudy> {
  bool choose = false;
  int tab = 0,
      cta = 0,
      creator = 0,
      scope = 1,
      pending = 1,
      playing = 9,
      ep = 6,
      epCursor = 7,
      part = 0,
      partCursor = 0;
  bool drawer = true, followed = false;
  final saved = <int>{6, 4, 7, 2, 5};
  final row = List.generate(4, (_) => [0, 0]);
  Area area = Area.hero, old = Area.hero, from = Area.hero;
  bool isAt(Area value) => !drawer && area == value;
  bool get showingRows =>
      tab == 0 &&
      (area == Area.first ||
          area == Area.second ||
          area == Area.channels && (from == Area.first || from == Area.second) ||
          (area == Area.player && (old == Area.first || old == Area.second)));
  int get currentRow => area == Area.second ? 1 : 0;
  int get pos => row[tab][currentRow];
  bool get onCard => area == Area.first || area == Area.second;
  int get picked => onCard ? items(currentRow)[pos] : 9;
  List<int> items(int line) {
    if (tab == 0) return line == 0 ? picks : continued;
    if (tab == 3) return saved.toList().take(5).toList();
    final ordered = [1, 2, 0, 4, 9, 5, 6, 3, 7, 8];
    if (creator > 0) return line == 0 ? [ordered[creator - 1]] : const [];
    return ordered.skip(line * 5).take(5).toList();
  }

  void toggle(int i) {
    if (!saved.remove(i)) saved.add(i);
  }

  void openPlayer(int i) {
    playing = i;
    old = area;
    area = Area.player;
  }

  void handle(LogicalKeyboardKey k) {
    final l = k == left,
        r = k == right,
        u = k == up,
        d = k == down,
        a = k == ok || k == LogicalKeyboardKey.enter,
        b = k == back || k == LogicalKeyboardKey.goBack;
    final dx =
        r
            ? 1
            : l
            ? -1
            : 0;
    if (drawer) {
      if (r || a || b) drawer = false;
      return;
    }
    if (area == Area.channels) {
      if (b || l) area = from;
      if (a) {
        if (pending != scope) {
          scope = pending;
          tab = 0;
          area = Area.hero;
          cta = 0;
        } else {
          area = from;
        }
      }
      if (d || u) pending = (pending + (d ? 1 : -1)).clamp(0, 2);
      return;
    }
    if (area == Area.parts) {
      if (b) {
        area = Area.player;
        return;
      }
      partCursor = (partCursor + dx).clamp(0, 3);
      if (a) {
        part = partCursor;
        area = Area.player;
      }
      return;
    }
    if (area == Area.player) {
      if (b) {
        area = old;
        return;
      }
      if ((d || k == menu) && playing == 9) {
        area = Area.parts;
        partCursor = part;
      }
      return;
    }
    if (area == Area.portrait) {
      if (b) area = Area.drama;
      if (d || k == menu) {
        area = Area.episode;
        epCursor = ep;
      }
      return;
    }
    if (area == Area.episode) {
      if (b) {
        area = Area.drama;
        return;
      }
      final x = epCursor % 5;
      if (l && x > 0) epCursor--;
      if (r && x < 4 && epCursor < 23) epCursor++;
      if (d && epCursor < 20) epCursor = (epCursor + 5).clamp(0, 23);
      if (u && epCursor >= 5) epCursor -= 5;
      if (a) {
        ep = epCursor;
        area = Area.portrait;
      }
      return;
    }
    if (area == Area.info) {
      if (b) area = old;
      if (a) followed = !followed;
      return;
    }
    if (k == menu || area == Area.source && a) {
      from = area;
      area = Area.channels;
      pending = scope;
      return;
    }
    if (b) {
      if (onCard || area == Area.creators || area == Area.drama) {
        area = tab == 0 ? Area.hero : Area.tab;
      } else if (area == Area.source) {
        area = Area.tab;
      } else {
        drawer = true;
      }
      return;
    }
    if (area == Area.source) {
      if (l || d) area = Area.tab;
      return;
    }
    if (area == Area.tab) {
      if (l && tab == 0) {
        drawer = true;
        return;
      }
      if (r && tab == 3) {
        area = Area.source;
        return;
      }
      tab = (tab + dx).clamp(0, 3);
      if (a || d) area = [Area.hero, Area.creators, Area.drama, Area.first][tab];
      return;
    }
    if (area == Area.creators) {
      if (l && creator == 0) {
        drawer = true;
        return;
      }
      creator = (creator + dx).clamp(0, 5);
      if (d || a) {
        area = Area.first;
        row[tab][0] = 0;
      }
      if (u) area = Area.tab;
      return;
    }
    if (area == Area.drama) {
      if (u) area = Area.tab;
      if (r) choose = true;
      if (l) choose = false;
      if (d || a && choose) {
        area = Area.episode;
        epCursor = ep;
      }
      if (a && !choose) area = Area.portrait;
      return;
    }
    if (area == Area.hero) {
      if (l && cta == 0) {
        drawer = true;
        return;
      }
      cta = (cta + dx).clamp(0, 2);
      if (u) area = Area.tab;
      if (d) area = Area.first;
      if (a) {
        if (cta == 0) openPlayer(9);
        if (cta == 1) toggle(9);
        if (cta == 2) {
          old = area;
          area = Area.info;
        }
      }
      return;
    }
    if (onCard) {
      if (l && pos == 0) {
        drawer = true;
        return;
      }
      final cards = items(currentRow);
      if (cards.isEmpty) {
        area = Area.tab;
        return;
      }
      row[tab][currentRow] = (pos + dx).clamp(0, cards.length - 1);
      if (u) {
        area =
            area == Area.second
                ? Area.first
                : tab == 0
                ? Area.hero
                : tab == 1
                ? Area.creators
                : Area.tab;
      }
      if (d && tab != 3 && (tab != 1 || creator == 0)) area = Area.second;
      if (a) openPlayer(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: (node, key) {
        if (key is KeyDownEvent || key is KeyRepeatEvent && [left, right, up, down].contains(key.logicalKey)) {
          TvMotion.input(key);
          setState(() => handle(key.logicalKey));
        }
        return KeyEventResult.handled;
      },
      child: ColoredBox(
        color: bg,
        child: Stack(
          fit: StackFit.expand,
          children: [
            TvTween(
              value: drawer ? 1 : 0,
              duration: const Duration(milliseconds: 210),
              child: RepaintBoundary(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 210),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      child: SizedBox.expand(
                        key: ValueKey(tab),
                        child: switch (tab) {
                          0 => home(),
                          1 => feed(),
                          2 => drama(),
                          _ => feed(),
                        },
                      ),
                    ),
                    TvTween(
                      value: area == Area.episode || area == Area.portrait ? 0 : 1,
                      duration: const Duration(milliseconds: 150),
                      child: header(),
                      builder: (_, v, child) => Opacity(opacity: v.clamp(0.0, 1.0), child: child),
                    ),
                  ],
                ),
              ),
              builder: (_, v, child) => Transform.translate(offset: Offset(v * 169, 0), child: child),
            ),
            shadeDrawer(),
            overlay(area == Area.channels, channels(), dx: 16),
            overlay(area == Area.info, info(), dx: 20),
            overlay(area == Area.player || area == Area.parts, player(), dy: 14, ms: 300),
          ],
        ),
      ),
    );
  }

  Widget overlay(bool show, Widget body, {double dx = 0, double dy = 0, int ms = 190}) => TvTween(
    value: show ? 1 : 0,
    duration: Duration(milliseconds: ms),
    child: RepaintBoundary(child: body),
    builder: (_, v, child) {
      final x = v.clamp(0.0, 1.0);
      if (x == 0) return const SizedBox.shrink();
      return Opacity(opacity: x, child: Transform.translate(offset: Offset(dx * (1 - x), dy * (1 - x)), child: child));
    },
  );

  Widget header() {
    final focus = isAt(Area.tab), src = isAt(Area.source);
    return Stack(
      children: [
        place(40, 23, label('视频', 24, bold: true, spacing: -.7, shadow: true)),
        place(
          338,
          21,
          glass(
            SizedBox(
              width: 284,
              height: 36,
              child: Stack(
                children: [
                  TvTween(
                    value: tab.toDouble(),
                    duration: const Duration(milliseconds: 170),
                    builder:
                        (_, v, _) => Positioned(
                          left: 3 + 69.5 * v,
                          top: 3,
                          width: 69.5,
                          height: 30,
                          child: glass(const SizedBox.expand(), lit: focus, tint: const Color(0x35e3e9f8)),
                        ),
                  ),
                  for (int i = 0; i < tabs.length; i++)
                    place(
                      3 + 69.5 * i,
                      3,
                      Center(
                        child: label(
                          tabs[i],
                          14,
                          bold: tab == i,
                          color:
                              focus && tab == i
                                  ? ink
                                  : tab == i
                                  ? paper
                                  : const Color(0xd9ffffff),
                        ),
                      ),
                      w: 69.5,
                      h: 30,
                    ),
                ],
              ),
            ),
            tint: const Color(0x81171a20),
          ),
        ),
        Positioned(
          right: 40,
          top: 22,
          child: glass(
            SizedBox(
              height: 34,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 13),
                child: Row(
                  children: [
                    provider(scope, src ? ink : paper, size: 17),
                    const SizedBox(width: 7),
                    label(srcLabels[scope], 13.5, bold: true, color: src ? ink : paper),
                    const SizedBox(width: 5),
                    Icon(TvIcons.keyboard_arrow_down_rounded, size: 16, color: src ? ink : paper),
                  ],
                ),
              ),
            ),
            lit: src,
            tint: const Color(0x67151a22),
          ),
        ),
      ],
    );
  }

  Widget home() {
    return TvTween(
      value: showingRows ? 1 : 0,
      duration: const Duration(milliseconds: 300),
      curve: const Cubic(.21, .78, .24, 1),
      builder: (_, v, _) {
        final y = v.clamp(0.0, 1.0);
        return Stack(
          fit: StackFit.expand,
          children: [
            place(0, -34 - y * 97, pic(9), w: 960, h: 540),
            shade(
              const [Color(0xd5060a10), Color(0x92070c13), Color(0x0c0a1016), Color(0x00070a0e)],
              const [0, .25, .60, 1],
              across: true,
            ),
            shade(
              const [Color(0x8504080f), Color(0x00080a0e), Color(0x05090a0e), Color(0xd0090a0e), bg, bg],
              const [0, .17, .37, .66, .81, 1],
            ),
            if (y > 0) ColoredBox(color: bg.withValues(alpha: .86 * y)),
            if (y < 1) place(40, 110 - y * 94, Opacity(opacity: (1 - y * 1.45).clamp(0.0, 1.0), child: hero())),
            place(40, 327 - 237 * y, rail('为你推荐', 0), w: 880, h: 197),
            place(40, 537 - 237 * y, rail('继续观看', 1), w: 880, h: 197),
          ],
        );
      },
    );
  }

  Widget hero() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          avatar(9, 21),
          const SizedBox(width: 8),
          label('山野放映室', 14, bold: true, shadow: true),
          const SizedBox(width: 11),
          label('·   2 天前   ·   18 分钟', 13.5, color: const Color(0xffe5e7eb), shadow: true),
          const SizedBox(width: 10),
          _badge('4K'),
        ],
      ),
      const SizedBox(height: 8),
      label('等一场日照金山', 43, bold: true, spacing: -1.6, shadow: true),
      const SizedBox(height: 8),
      label('在川西守了七天，雪峰只亮了四分钟。', 15, color: const Color(0xffe3e6ed), shadow: true),
      const SizedBox(height: 21),
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          action(TvIcons.play_arrow_rounded, isAt(Area.hero) && cta == 0, title: '继续播放'),
          const SizedBox(width: 12),
          action(TvIcons.add_rounded, isAt(Area.hero) && cta == 1, marked: saved.contains(9)),
          const SizedBox(width: 10),
          action(TvIcons.info_outline_rounded, isAt(Area.hero) && cta == 2),
          const SizedBox(width: 11),
          if (isAt(Area.hero) && cta != 0)
            label(
              cta == 2
                  ? '详情'
                  : saved.contains(9)
                  ? '已加入稍后看'
                  : '稍后看',
              13,
              bold: true,
              shadow: true,
            ),
        ],
      ),
    ],
  );
  Widget rail(String heading, int line, {double gap = 14}) {
    final cards = items(line);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (heading.isNotEmpty) ...[label(heading, 19, bold: true, spacing: -.4), SizedBox(height: gap)],
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (int i = 0; i < cards.length; i++) ...[
              if (i != 0) const SizedBox(width: 20),
              card(
                cards[i],
                isAt(line == 0 ? Area.first : Area.second) && row[tab][line] == i,
                progress: tab == 0 && line == 1 ? [.67, .32, .44, .71, 258 / 1106][i] : 0,
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget card(int id, bool selected, {double progress = 0}) {
    final (title, by, time, age) = records[id];
    return SizedBox(
      width: 160,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TvLift(
            focused: selected,
            scale: 1.065,
            radius: 9,
            child: SizedBox(
              height: 90,
              width: 160,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(9),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    pic(id),
                    shade(const [Colors.transparent, Color(0x46000000)], const [.52, 1]),
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: const Color(0xb3000000),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4.4, vertical: 1.6),
                          child: label(time, 10.5, bold: true),
                        ),
                      ),
                    ),
                    if (progress != 0)
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        child: Container(
                          height: 3,
                          color: const Color(0x70ffffff),
                          alignment: Alignment.centerLeft,
                          child: Container(color: paper, width: 160 * progress),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 9.5),
          label(title, 14.5, bold: true, color: selected ? paper : const Color(0xfff1f2f5), spacing: -.15),
          const SizedBox(height: 3),
          label(
            by + (progress != 0 ? '  ·  看到 ${_watched(time, progress)}' : '  ·  $age'),
            12.3,
            color: selected ? sub : dim,
          ),
        ],
      ),
    );
  }

  String _watched(String v, double progress) {
    final pieces = v.split(':').map(int.parse).toList();
    final seen = ((pieces[0] * 60 + pieces[1]) * progress).round();
    return '${seen ~/ 60}:${(seen % 60).toString().padLeft(2, '0')}';
  }

  Widget feed() {
    final later = tab == 3;
    return Stack(
      fit: StackFit.expand,
      children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(.18, -1.22),
              radius: 1.17,
              colors: [Color(0xff263646), Color(0xff10141c), bg],
              stops: [0, .52, 1],
            ),
          ),
        ),
        if (!later)
          place(
            40,
            87,
            Row(
              children: [
                for (int i = 0; i <= 5; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  glass(
                    SizedBox(
                      height: 34,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Row(
                          children: [
                            if (i > 0) ...[
                              avatar([1, 2, 0, 4, 9][i - 1], 21),
                              const SizedBox(width: 6),
                            ],
                            label(
                              i == 0 ? '全部' : records[[1, 2, 0, 4, 9][i - 1]].$2,
                              13.5,
                              bold: i == creator,
                              color: isAt(Area.creators) && creator == i ? ink : paper,
                            ),
                          ],
                        ),
                      ),
                    ),
                    lit: isAt(Area.creators) && creator == i,
                    tint: creator == i ? const Color(0x45ebf2ff) : const Color(0x29141822),
                  ),
                ],
              ],
            ),
          ),
        place(40, later ? 104 : 153, rail(later ? '稍后看' : '最新发布', 0), w: 880, h: 190),
        if (!later) place(40, 352, rail('', 1), w: 880, h: 163),
      ],
    );
  }

  Widget shadeDrawer() {
    final entries = [
      (TvIcons.search_rounded, '搜索'),
      (TvIcons.home_rounded, '首页'),
      (TvIcons.video_library_rounded, '影视库'),
      (TvIcons.subscriptions_outlined, '视频'),
      (TvIcons.live_tv_rounded, '直播'),
      (TvIcons.music_note_rounded, '音乐'),
      (TvIcons.account_circle_rounded, '我的'),
    ];
    return TvTween(
      value: drawer ? 1 : 0,
      duration: const Duration(milliseconds: 210),
      child: SizedBox(
        width: 169,
        height: 504,
        child: glass(
          Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 17, 15, 14),
                child: Row(children: [avatar(9, 24), const SizedBox(width: 10), label('客厅', 14, bold: true)]),
              ),
              const Divider(indent: 17, endIndent: 17, height: 1, color: Color(0x25ffffff)),
              const SizedBox(height: 9),
              for (int i = 0; i < entries.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                  child: glass(
                    SizedBox(
                      height: 35,
                      child: Row(
                        children: [
                          const SizedBox(width: 15),
                          Icon(entries[i].$1, color: i == 3 ? ink : paper, size: 17),
                          const SizedBox(width: 13),
                          label(entries[i].$2, 14, color: i == 3 ? ink : paper, bold: i == 3),
                        ],
                      ),
                    ),
                    lit: i == 3,
                    tint: Colors.transparent,
                  ),
                ),
            ],
          ),
          radius: 21,
          tint: const Color(0xd6191c23),
        ),
      ),
      builder: (_, v, child) {
        if (v <= 0) return const SizedBox.shrink();
        return Stack(
          fit: StackFit.expand,
          children: [
            Opacity(
              opacity: v.clamp(0.0, 1.0),
              child: shade(
                const [Color(0xff080a10), Color(0xff080a10), Color(0x50040609), Color(0x2b040609)],
                const [0, .177, .27, 1],
                across: true,
              ),
            ),
            Positioned(left: 18 - 203 * (1 - v), top: 18, child: child!),
          ],
        );
      },
    );
  }

  Widget channels() => Stack(
    fit: StackFit.expand,
    children: [
      const ColoredBox(color: Color(0x6b010308)),
      Positioned(
        right: 39,
        top: 66,
        child: SizedBox(
          width: 209,
          child: glass(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 16, 0, 10),
                  child: label('视频来源', 14, bold: true, color: sub),
                ),
                for (int i = 0; i < 3; i++)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 2, 6, 2),
                    child: glass(
                      SizedBox(
                        height: 40,
                        child: Row(
                          children: [
                            const SizedBox(width: 13),
                            provider(i, i == pending ? ink : paper, size: 20),
                            const SizedBox(width: 12),
                            label(srcLabels[i], 15, bold: true, color: i == pending ? ink : paper),
                            const Spacer(),
                            if (i == scope) Icon(TvIcons.check_rounded, size: 18, color: i == pending ? ink : paper),
                            const SizedBox(width: 13),
                          ],
                        ),
                      ),
                      lit: i == pending,
                      tint: Colors.transparent,
                    ),
                  ),
                const SizedBox(height: 6),
              ],
            ),
            radius: 21,
            tint: const Color(0xcc20242d),
            frost: true,
          ),
        ),
      ),
    ],
  );
  Widget info() => Stack(
    fit: StackFit.expand,
    children: [
      const ColoredBox(color: Color(0x68000000)),
      Positioned(
        right: 20,
        top: 18,
        bottom: 18,
        width: 327,
        child: glass(
          Padding(
            padding: const EdgeInsets.all(22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                label('视频详情', 22, bold: true),
                const SizedBox(height: 25),
                label('等一场日照金山', 20, bold: true),
                const SizedBox(height: 9),
                label('哔哩哔哩  ·  2 天前  ·  18:26', 14, color: sub),
                const SizedBox(height: 18),
                label('一个人，一顶帐篷，在贡嘎西坡等一场日出。第七天凌晨，风把山口的雾推散了。', 15, color: sub, lines: 7),
                const SizedBox(height: 26),
                Row(
                  children: [
                    avatar(9, 29),
                    const SizedBox(width: 10),
                    label('山野放映室', 15, bold: true),
                    const Spacer(),
                    action(TvIcons.add, true, title: followed ? '已关注' : '关注', marked: followed, sz: 30),
                  ],
                ),
                const Spacer(),
                label('旅行   ·   自然   ·   摄影', 13, color: dim),
              ],
            ),
          ),
          tint: const Color(0xd91d2026),
          radius: 20,
          frost: true,
        ),
      ),
    ],
  );

  Widget player() {
    final expanded = area == Area.parts;
    final title = records[playing];
    return Stack(
      fit: StackFit.expand,
      children: [
        pic(playing),
        shade(
          const [Color(0x3d020406), Color(0x01000000), Color(0x00000000), Color(0xff030508)],
          const [0, .22, .40, 1],
        ),
        TvTween(
          value: expanded ? 1 : 0,
          duration: const Duration(milliseconds: 260),
          curve: TvLift.easing,
          builder: (_, v, _) {
            final y = v.clamp(0.0, 1.0);
            return Stack(
              fit: StackFit.expand,
              children: [
                if (y > 0)
                  shade(
                    [Colors.transparent, Color.lerp(Colors.transparent, const Color(0xf005080d), y)!],
                    const [.32, .85],
                  ),
                place(
                  40,
                  379 - y * 123,
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      label(title.$1, 27, bold: true, spacing: -.45),
                      const SizedBox(height: 6),
                      label(
                        '${title.$2}${playing == 9 ? '    ·    第 ${part + 1} 部分    ${chapters[part]}' : ''}     ·     哔哩哔哩',
                        14,
                        color: sub,
                        shadow: true,
                      ),
                      const SizedBox(height: 22),
                      Row(
                        children: [
                          const Icon(TvIcons.play_arrow_rounded, color: paper, size: 22),
                          const SizedBox(width: 8),
                          label(playing == 9 ? '04:18' : '00:00', 13.5, bold: true),
                          const SizedBox(width: 14),
                          SizedBox(
                            width: 735,
                            height: 16,
                            child: Stack(
                              alignment: Alignment.centerLeft,
                              children: [
                                Container(
                                  height: 3.5,
                                  decoration: BoxDecoration(
                                    color: const Color(0x68ffffff),
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                ),
                                if (playing == 9)
                                  Container(
                                    width: 171,
                                    height: 3.5,
                                    decoration: BoxDecoration(color: paper, borderRadius: BorderRadius.circular(5)),
                                  ),
                                Positioned(
                                  left: playing == 9 ? 167 : 0,
                                  child: Container(
                                    width: 9,
                                    height: 9,
                                    decoration: const BoxDecoration(color: paper, shape: BoxShape.circle),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 14),
                          label(title.$3, 13.5, bold: true),
                        ],
                      ),
                    ],
                  ),
                ),
                if (y > 0)
                  place(
                    40,
                    373 + (1 - y) * 85,
                    Opacity(
                      opacity: y,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          label('分集', 18, bold: true),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              for (int i = 0; i < 4; i++) ...[
                                if (i > 0) const SizedBox(width: 16),
                                TvLift(
                                  focused: partCursor == i,
                                  radius: 13,
                                  scale: 1.045,
                                  child: glass(
                                    SizedBox(
                                      width: 208,
                                      height: 75,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 15),
                                        child: Column(
                                          mainAxisAlignment: MainAxisAlignment.center,
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            label(
                                              'P${i + 1}   ·   ${['18:26', '09:12', '12:36', '07:10'][i]}${i == part ? '   ·   正在看' : ''}',
                                              12.5,
                                              color: i == partCursor ? const Color(0xff51545a) : dim,
                                            ),
                                            const SizedBox(height: 6),
                                            label(chapters[i], 16, bold: true, color: i == partCursor ? ink : paper),
                                          ],
                                        ),
                                      ),
                                    ),
                                    lit: i == partCursor,
                                    radius: 13,
                                    tint: const Color(0xaa272932),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  static const chapters = ['守在贡嘎西坡', '徒步穿过云海', '风起子梅垭口', '山下的最后一晚'];
  Widget drama() => TvTween(
    value: area == Area.episode || area == Area.portrait ? 1 : 0,
    duration: const Duration(milliseconds: 300),
    curve: TvLift.easing,
    builder: (_, v, _) {
      final t = v.clamp(0.0, 1.0);
      final slide = Curves.easeOutCubic.transform(t);
      return Stack(
        fit: StackFit.expand,
        children: [
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(.22, -.29),
                radius: .93,
                colors: [Color(0xff245454), Color(0xff0b2125), Color(0xff0a1116)],
              ),
            ),
          ),
          if (t > 0)
            Opacity(
              opacity: t,
              child: const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [Color(0xff060f12), Color(0xff17383c), Color(0xff292420), Color(0xff110f10)],
                  ),
                ),
              ),
            ),
          place(552 - 223.875 * t, 0, pic(10, align: const Alignment(0, -.28)), w: 340 - 36.25 * t, h: 540),
          if (t < 1)
            Opacity(
              opacity: 1 - t,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  shade(
                    const [Color(0xff091215), Color(0x00000000), Color(0x00000000), Color(0xff091215)],
                    const [.49, .656, .839, .928],
                    across: true,
                  ),
                  shade(
                    const [Color(0xa10a1618), Colors.transparent, Colors.transparent, Color(0xde060d10)],
                    const [0, .18, .71, 1],
                  ),
                  place(
                    40,
                    151,
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        label('短剧    ·    都市悬疑    ·    全 24 集', 14, color: sub, bold: true),
                        const SizedBox(height: 12),
                        label('雨停之前', 44, bold: true, spacing: -1.5),
                        const SizedBox(height: 10),
                        label('一封没有寄出的信，指向三年前的那个雨夜。', 16, color: sub),
                        const SizedBox(height: 24),
                        Row(
                          children: [
                            action(TvIcons.play_arrow_rounded, isAt(Area.drama) && !choose, title: '继续观看'),
                            const SizedBox(width: 12),
                            action(TvIcons.playlist_play_rounded, isAt(Area.drama) && choose, title: '选集'),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          if (t > 0)
            TvTween(
              value: area == Area.portrait ? 0 : 1,
              builder:
                  (_, vis, _) => Opacity(
                    opacity: (t * vis).clamp(0.0, 1.0),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        place(
                          40 - 20 * (1 - slide),
                          187,
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              label('雨停之前', 34, bold: true, spacing: -.8),
                              const SizedBox(height: 10),
                              label(ep == 6 ? '第 7 集    ·    旧信' : '第 ${ep + 1} 集', 16, bold: true),
                              const SizedBox(height: 9),
                              label(ep == 6 ? '她认出了信封上的笔迹。' : '雨停之前', 14, color: sub),
                              const SizedBox(height: 24),
                              SizedBox(
                                width: 218,
                                child: Row(
                                  children: [
                                    label(ep == 6 ? '00:38' : '00:00', 12, color: sub),
                                    const SizedBox(width: 9),
                                    Container(
                                      width: 128,
                                      height: 3,
                                      color: const Color(0x5affffff),
                                      alignment: Alignment.centerLeft,
                                      child: Container(width: ep == 6 ? 36 : 0, height: 3, color: paper),
                                    ),
                                    const SizedBox(width: 9),
                                    label('02:16', 12, color: sub),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        place(
                          655 + 80 * (1 - slide),
                          107,
                          glass(
                            SizedBox(
                              width: 277,
                              height: 326,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 19),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        label('选集', 20, bold: true),
                                        const Spacer(),
                                        label('全 24 集', 13.5, color: sub),
                                      ],
                                    ),
                                    const SizedBox(height: 18),
                                    Wrap(
                                      spacing: 7.5,
                                      runSpacing: 8,
                                      children: [
                                        for (int n = 0; n < 24; n++)
                                          TvLift(
                                            focused: n == epCursor,
                                            radius: 11,
                                            scale: 1.07,
                                            child: glass(
                                              SizedBox(
                                                width: 43,
                                                height: 41,
                                                child: Stack(
                                                  alignment: Alignment.center,
                                                  children: [
                                                    label(
                                                      (n + 1).toString(),
                                                      16,
                                                      bold: n == epCursor || ep == n,
                                                      color:
                                                          n == epCursor
                                                              ? ink
                                                              : n < ep
                                                              ? const Color(0xaaffffff)
                                                              : paper,
                                                    ),
                                                    if (n == ep)
                                                      Positioned(
                                                        bottom: 4,
                                                        child: Container(
                                                          width: 14,
                                                          height: 2.5,
                                                          decoration: BoxDecoration(
                                                            borderRadius: BorderRadius.circular(3),
                                                            color: n == epCursor ? ink : paper,
                                                          ),
                                                        ),
                                                      ),
                                                  ],
                                                ),
                                              ),
                                              radius: 11,
                                              lit: n == epCursor,
                                              tint: const Color(0x25ffffff),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            radius: 22,
                            tint: const Color(0x63242425),
                          ),
                        ),
                      ],
                    ),
                  ),
            ),
        ],
      );
    },
  );
}

// The exact same key sequence drives the stills and optional 60 Hz film.
// No TV transport or external account is used.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadLivingFonts();
    for (final image in ['summit', 'films', 'letter']) {
      final codec = await ui.instantiateImageCodec(await File('$root/art/$image.png').readAsBytes());
      art.add((await codec.getNextFrame()).image);
      codec.dispose();
    }
  });
  tearDownAll(() {
    for (final i in art) {
      i.dispose();
    }
  });
  testWidgets('From the drawer to video, multipart selection, subscriptions, source and portrait episodes', (t) async {
    t.view.devicePixelRatio = 2;
    t.view.physicalSize = const Size(1920, 1080);
    addTearDown(t.view.reset);
    final surface = GlobalKey(), key = GlobalKey<StudyState>();
    StudyState getState() => key.currentState!;
    const dir = String.fromEnvironment('VIDEO_STUDY_FRAMES');
    const film = dir != '';
    final cuts = <String>['ffconcat version 1.0'];
    int frame = 0, clock = 0;
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: bg, body: RepaintBoundary(key: surface, child: HubStudy(key: key))),
      ),
    );
    await t.pumpAndSettle();
    Future<void> write(String path, double ratio) async {
      final node = surface.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await t.runAsync(() async {
        final im = await node.toImage(pixelRatio: ratio);
        final bytes = (await im.toByteData(format: ui.ImageByteFormat.png))!;
        await File(path).writeAsBytes(bytes.buffer.asUint8List());
        im.dispose();
      });
      expect(t.takeException(), isNull);
    }

    Future<void> capture(int frames) async {
      if (!film) return;
      final name = 'f${(frame++).toString().padLeft(4, '0')}.png';
      await write('$dir/$name', 4 / 3);
      cuts.add("file '$name'\noption framerate 60\nduration ${(frames / 60).toStringAsFixed(8)}");
      clock += frames;
    }

    Future<void> shot(String name, int frames) async {
      if (!film) await write('$root/preview/$name.png', 2);
      await capture(frames);
    }

    Future<void> move(LogicalKeyboardKey k, {int n = 15, int rest = 0}) async {
      await t.sendKeyEvent(k);
      await t.pump();
      if (film) {
        for (int i = 0; i < n; i++) {
          await t.pump(Duration(microseconds: (1000000 * (i + 1) / 60).round() - (1000000 * i / 60).round()));
          await capture(1);
        }
        if (rest > 0) {
          await t.pump(Duration(microseconds: (1000000 * rest / 60).round()));
          await capture(rest);
        }
      } else {
        await t.pump(const Duration(milliseconds: 380));
      }
      expect(t.takeException(), isNull);
    }

    await shot('01-entry', 38);
    await move(right);
    expect(getState().area, Area.hero);
    await shot('02-featured', 78);
    await move(down, n: 20, rest: 19);
    await move(right, n: 12, rest: 10);
    await move(right, n: 12);
    expect(getState().picked, 2);
    await shot('03-browse', 46);
    await move(down, n: 13, rest: 18);
    await move(up, n: 13, rest: 7);
    await move(up, n: 20, rest: 17);
    await move(ok, n: 20, rest: 24);
    await move(down, n: 18, rest: 8);
    await move(right, n: 12);
    expect(getState().part, 0);
    expect(getState().partCursor, 1);
    await shot('04-parts', 55);
    await move(back, n: 17, rest: 6);
    await move(back, n: 20, rest: 12);
    expect(getState().area, Area.hero);
    await move(up, n: 10, rest: 9);
    await move(right, n: 16, rest: 8);
    await move(down, n: 10, rest: 8);
    await move(down, n: 13);
    expect(getState().tab, 1);
    await shot('05-following', 52);
    await move(menu, n: 14, rest: 7);
    await move(down, n: 11);
    expect(getState().scope, 1);
    await shot('06-sources', 56);
    await move(back, n: 14, rest: 9);
    expect(getState().scope, 1);
    expect(getState().area, Area.first);
    await move(back, n: 11, rest: 6);
    await move(right, n: 16, rest: 9);
    await move(down, n: 14, rest: 19);
    await move(right, n: 12, rest: 8);
    await move(ok, n: 20, rest: 8);
    await move(right, n: 13);
    expect(getState().ep, 6);
    await shot('07-episodes', 72);
    await move(ok, n: 18, rest: 28);
    expect(getState().ep, 7);
    expect(getState().area, Area.portrait);
    if (film) {
      cuts.add("file 'f${(frame - 1).toString().padLeft(4, '0')}.png'\noption framerate 60");
      await t.runAsync(() async {
        await File('$dir/frames.ffconcat').writeAsString('${cuts.join('\n')}\n');
      });
      debugPrint('Unique frames $frame; timeline $clock frames');
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
}
