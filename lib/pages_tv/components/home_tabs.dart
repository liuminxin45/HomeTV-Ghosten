// Extracted from Ghosten Player v2.4.7 pages_tv/home.dart.
// The regular TV client and living preview share the same tab input handler.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

typedef HomeTabsBuilder = Widget Function(int active, bool focused, ValueChanged<int> select);

class HomeTabs extends StatefulWidget {
  const HomeTabs({
    super.key,
    required this.tabs,
    required this.onTabChange,
    this.activeIndex,
    this.focusNode,
    this.onEnter,
    this.builder,
  });

  final FocusNode? focusNode;
  final VoidCallback? onEnter;
  final HomeTabsBuilder? builder;

  final List<String> tabs;
  final ValueChanged<int> onTabChange;
  final int? activeIndex;

  @override
  State<HomeTabs> createState() => _TabsState();
}

class _TabsState extends State<HomeTabs> {
  double _lineWidth = 0;
  double _lineOffset = 0;
  bool _tabFocused = false;
  late int _active = widget.activeIndex ?? 0;
  late final tabKeys = List.generate(widget.tabs.length, (_) => GlobalKey());

  @override
  void didUpdateWidget(covariant HomeTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.activeIndex != _active && widget.activeIndex != null) {
      _active = widget.activeIndex!;
      setState(() {});
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.builder == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(_refreshLine);
      });
    }
  }

  void _refreshLine() {
    if (widget.builder != null) return;
    final context = tabKeys[_active].currentContext;
    if (context != null) _updateActiveLine(context);
  }

  void _select(int index) {
    if (index == _active) return;
    _active = index;
    widget.onTabChange(_active);
    setState(_refreshLine);
  }

  @override
  Widget build(BuildContext context) {
    final color = switch (Theme.of(context).brightness) {
      Brightness.dark => Colors.white,
      Brightness.light => Colors.black,
    };
    return Focus(
      autofocus: true,
      focusNode: widget.focusNode,
      onFocusChange: (f) {
        if (_tabFocused != f) {
          setState(() {
            _tabFocused = f;
          });
        }
      },
      onKeyEvent: (FocusNode node, KeyEvent event) {
        if (event is KeyDownEvent || event is KeyRepeatEvent) {
          switch (event.logicalKey) {
            case LogicalKeyboardKey.arrowLeft:
              if (_active > 0) {
                _select(_active - 1);
                return KeyEventResult.handled;
              }
              if (widget.builder != null) return KeyEventResult.handled;
            case LogicalKeyboardKey.arrowRight:
              if (_active < widget.tabs.length - 1) {
                _select(_active + 1);
              } else if (widget.builder == null) {
                node.focusInDirection(TraversalDirection.right);
              }
              return KeyEventResult.handled;
            case LogicalKeyboardKey.arrowDown:
            case LogicalKeyboardKey.enter:
            case LogicalKeyboardKey.numpadEnter:
            case LogicalKeyboardKey.select:
            case LogicalKeyboardKey.gameButtonA:
              if (widget.onEnter != null) {
                if (event is KeyDownEvent) widget.onEnter!();
                return KeyEventResult.handled;
              }
          }
        }
        return KeyEventResult.ignored;
      },
      child:
          widget.builder?.call(_active, _tabFocused, _select) ??
          Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children:
                      widget.tabs.indexed
                          .map(
                            (tab) => GestureDetector(
                              onTap: () => _select(tab.$1),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 12),
                                child: Text(
                                  tab.$2,
                                  key: tabKeys[tab.$1],
                                  style: Theme.of(context).textTheme.titleMedium!.copyWith(
                                    color: tab.$1 == _active && _tabFocused ? color : Colors.grey,
                                  ),
                                ),
                              ),
                            ),
                          )
                          .toList(),
                ),
                if (_lineWidth > 0)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 400),
                    curve: Curves.easeOut,
                    width: _tabFocused ? _lineWidth : _lineWidth * 0.6,
                    height: 2,
                    margin: EdgeInsets.only(left: _tabFocused ? _lineOffset : _lineOffset + _lineWidth * 0.2),
                    decoration: BoxDecoration(
                      color: _tabFocused ? color : Colors.grey,
                      borderRadius: const BorderRadius.only(topLeft: Radius.circular(2), topRight: Radius.circular(2)),
                    ),
                  ),
              ],
            ),
          ),
    );
  }

  void _updateActiveLine(BuildContext context) {
    final box = context.findRenderObject()! as RenderBox;
    final offset = box.globalToLocal(Offset.zero, ancestor: box.parent?.parent?.parent?.parent);
    _lineWidth = box.size.width;
    _lineOffset = -offset.dx;
  }
}
