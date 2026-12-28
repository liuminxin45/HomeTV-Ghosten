import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'art.dart';
import 'motion.dart';
import 'tv_icons.dart';

/// Keep the focus node attached while hidden, without exposing invisible
/// actions to accessibility or pointer input.
class LivingSidebar extends StatelessWidget {
  const LivingSidebar({
    super.key,
    required this.pages,
    required this.active,
    required this.focused,
    required this.member,
    required this.node,
    required this.select,
    required this.enter,
  });
  final List<TvPage> pages;
  final int active;
  final bool focused;
  final String member;
  final FocusNode node;
  final ValueChanged<TvPage> select;
  final VoidCallback enter;

  static const _icons = {
    TvPage.search: TvIcons.search_rounded,
    TvPage.home: TvIcons.home_rounded,
    TvPage.library: TvIcons.video_library_rounded,
    TvPage.video: TvIcons.subscriptions_outlined,
    TvPage.live: TvIcons.live_tv_rounded,
    TvPage.music: TvIcons.music_note_rounded,
    TvPage.mine: TvIcons.account_circle_rounded,
  };

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (!focused) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) {
      final next = active + (k == LogicalKeyboardKey.arrowUp ? -1 : 1);
      if (e is! KeyUpEvent && next >= 0 && next < pages.length) select(pages[next]);
    } else if (const [
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
      LogicalKeyboardKey.gameButtonA,
      LogicalKeyboardKey.select,
    ].contains(k)) {
      if (e is KeyDownEvent) enter();
    } else if (k != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Widget _menu() {
    // Labels outside the travelling highlight stay completely static.
    final idle = [for (final (i, page) in pages.indexed) _item(page, i, -2)];
    return TvGlass(
      // The panel and the underlying destination both move on this TV.
      // Use alpha sampling during navigation, reserving blur for still menus.
      tint: const Color(0xd6191c23),
      radius: 21,
      padding: const EdgeInsets.fromLTRB(5, 12, 5, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(13, 0, 10, 14),
            child: Row(
              children: [
                const CircleAvatar(
                  radius: 12,
                  backgroundColor: Color(0x35ffffff),
                  child: Icon(TvIcons.person_rounded, size: 18, color: Colors.white),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(member, style: type(13, bold: true), maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Color(0x24ffffff), indent: 12, endIndent: 12),
          const SizedBox(height: 9),
          SizedBox(
            height: pages.length * 39.0,
            child: TvTween(
              value: active.toDouble(),
              duration: const Duration(milliseconds: 170),
              child: const RepaintBoundary(
                child: TvGlass(radius: 23, bright: true, tint: Color(0xfaffffff), child: SizedBox.expand()),
              ),
              builder:
                  (_, value, highlight) => Stack(
                    children: [
                      Positioned(
                        top: 2,
                        left: 0,
                        right: 0,
                        height: 35,
                        child: Transform.translate(
                          offset: Offset(0, 39 * value.clamp(0.0, pages.length - 1.0)),
                          child: highlight,
                        ),
                      ),
                      for (final (i, page) in pages.indexed)
                        Positioned(
                          top: i * 39.0,
                          left: 0,
                          right: 0,
                          height: 39,
                          child: (i - value).abs() >= 1 ? idle[i] : _item(page, i, value),
                        ),
                    ],
                  ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _item(TvPage page, int i, double x) {
    final color = Color.lerp(ink, const Color(0xfff2f3f7), ((i - x).abs() * 1.65).clamp(0.0, 1.0))!;
    return Semantics(
      button: true,
      focused: focused && i == active,
      selected: i == active,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          select(page);
          enter();
        },
        child: Row(
          children: [
            const SizedBox(width: 15),
            Icon(_icons[page], size: 17, color: color),
            const SizedBox(width: 13),
            Text(page.label, style: type(13.5, bold: i == active, color: color)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: node,
    onKeyEvent: _key,
    child: IgnorePointer(
      ignoring: !focused,
      child: ExcludeSemantics(
        excluding: !focused,
        child: TvTween(
          value: focused ? 1 : 0,
          duration: const Duration(milliseconds: 210),
          child: RepaintBoundary(child: SizedBox(width: 169, height: 504, child: _menu())),
          builder: (_, value, menu) {
            final t = value.clamp(0.0, 1.0);
            if (t == 0) return const SizedBox.shrink();
            return Stack(
              fit: StackFit.expand,
              children: [
                GestureDetector(behavior: HitTestBehavior.opaque, onTap: enter),
                // Slide a bounded, static scrim with the drawer. The clear
                // right side does not need a full-screen blending pass.
                Positioned(
                  top: 0,
                  bottom: 0,
                  left: 0,
                  width: 590,
                  child: IgnorePointer(
                    child: Transform.translate(
                      offset: Offset(-590 * (1 - t), 0),
                      child: const RepaintBoundary(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [Color(0xe403050a), Color(0xbd03050a), Color(0x0003050a)],
                              stops: [0, .43, 1],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Transform.translate(offset: Offset(18 - 203 * (1 - t), 0), child: menu),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}
