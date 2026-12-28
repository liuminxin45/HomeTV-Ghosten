import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'activity.dart';
import 'art.dart';
import 'hold.dart';
import 'motion.dart';
import 'row_window.dart';
import 'tv_icons.dart';

class TvAppsPage extends StatefulWidget {
  const TvAppsPage({super.key, this.panelFocus, this.onHeader, this.active = false, this.motion});
  final bool? motion;

  final FocusNode? panelFocus;
  final VoidCallback? onHeader;
  final bool active;

  @override
  State<TvAppsPage> createState() => _TvAppsPageState();
}

typedef _App = ({String id, String name, Uint8List? icon});

enum _Mode { browse, toolbar, organize, options, move }

class _TvAppsPageState extends State<TvAppsPage> with WidgetsBindingObserver {
  static const _launch = MethodChannel('living/launch');
  static const _key = 'living.apps.order.v1';
  static const _columns = 6;
  static const _lines = 3;
  final _hold = RemoteHold();

  List<_App> _apps = [];
  final _pinned = <String>{};
  int _cursor = 0;
  int _action = 0;
  int _origin = 0;
  _Mode _mode = _Mode.browse;
  bool _loading = false;
  bool _opening = false;
  bool _motion = false;
  String? _message;
  Timer? _dismiss;
  Future<void> _pending = Future.value();

  _App get _current => _apps[_cursor];
  bool get _embedded => widget.panelFocus != null;
  bool get _active => !_embedded || widget.active;
  bool get _editing => _mode == _Mode.organize || _mode == _Mode.options || _mode == _Mode.move;
  bool get _bar => _mode == _Mode.toolbar || _mode == _Mode.options;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _dismiss?.cancel();
    _hold.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _hold.cancel();
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  void _notify(String message) {
    if (!mounted) return;
    _dismiss?.cancel();
    setState(() => _message = message);
    _dismiss = Timer(const Duration(seconds: 4), () => setState(() => _message = null));
  }

  Future<void> _refresh() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final entries = await _launch.invokeListMethod<dynamic>('apps');
      final found = <String, _App>{};
      for (final entry in entries ?? const []) {
        if (entry is! Map<Object?, Object?>) continue;
        final id = entry['id'];
        final name = entry['name'];
        final bytes = entry['icon'];
        if (id is! String || id.isEmpty || name is! String || name.trim().isEmpty) continue;
        found[id] = (id: id, name: name.trim(), icon: bytes is Uint8List && bytes.isNotEmpty ? bytes : null);
      }

      await _pending;
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final previous = _apps.isEmpty ? null : _current.id;
      final saved = prefs.getStringList(_key) ?? const <String>[];
      final ordered = <_App>[];
      final pins = <String>{};
      // A single string list persists both order and the pinned prefix. Android
      // package names cannot contain a colon. Never persist names or icons.
      for (final item in saved) {
        final pin = item.startsWith('pin:');
        final app = found.remove(pin ? item.substring(4) : item);
        if (app == null) continue;
        if (pin) pins.add(app.id);
        ordered.add(app);
      }
      ordered.addAll(found.values);
      final index = ordered.indexWhere((app) => app.id == previous);
      setState(() {
        _motion = prefs.getBool('living.ui.motion') ?? true;
        _apps = ordered;
        _pinned
          ..clear()
          ..addAll(pins);
        _cursor = index < 0 ? math.min(_cursor, math.max(0, _apps.length - 1)) : index;
        _mode = _Mode.browse;
      });
      // Do not erase the layout on an empty or failed package-manager query.
      if (ordered.isNotEmpty && saved.length != ordered.length - found.length) _persist();
    } on Object {
      _notify('暂时无法读取应用，请稍后刷新。');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _persist() {
    final ids = [for (final app in _apps) _pinned.contains(app.id) ? 'pin:${app.id}' : app.id];
    _pending = _pending.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (!await prefs.setStringList(_key, ids)) _notify('应用顺序未能保存。');
      } on Object {
        _notify('应用顺序未能保存。');
      }
    });
  }

  Future<void> _open() async {
    if (_opening || _loading || _apps.isEmpty) return;
    _opening = true;
    try {
      if (await _launch.invokeMethod<bool>('open', _current.id) ?? false) return;
    } on Exception {
      // An app may be removed, hidden by the OS or disabled after discovery.
    } finally {
      _opening = false;
    }
    if (!mounted) return;
    _notify('无法打开这个应用，请检查它是否已卸载或停用。');
    await _refresh();
  }

  void _togglePin() {
    setState(() {
      final app = _apps.removeAt(_cursor);
      if (_pinned.remove(app.id)) {
        _cursor = _pinned.length;
      } else {
        _cursor = _pinned.length;
        _pinned.add(app.id);
      }
      _apps.insert(_cursor, app);
      _mode = _Mode.organize;
    });
    _persist();
  }

  void _shift(int target) {
    if (target == _cursor) return;
    final app = _apps.removeAt(_cursor);
    _apps.insert(target, app);
    _cursor = target;
  }

  void _move(int dx, int dy) {
    if (_apps.isEmpty || _loading) return;
    setState(() {
      if (_bar) {
        if (dy > 0) {
          _mode = _mode == _Mode.toolbar ? _Mode.browse : _Mode.organize;
        } else {
          _action = (_action + dx).clamp(0, _mode == _Mode.options ? 2 : 1);
        }
        return;
      }
      if (dy < 0 && _cursor < _columns && _mode == _Mode.browse) {
        _mode = _Mode.toolbar;
        _action = 0;
        return;
      }
      if (dy < 0 && _cursor < _columns) return;
      if (dy > 0 && (_cursor ~/ _columns + 1) * _columns >= _apps.length) return;
      final target = (_cursor + dx + dy * _columns).clamp(0, _apps.length - 1);
      if (_mode == _Mode.move) {
        final pinned = _pinned.contains(_current.id);
        _shift(target.clamp(pinned ? 0 : _pinned.length, pinned ? _pinned.length - 1 : _apps.length - 1));
      } else {
        _cursor = target;
      }
    });
  }

  void _options(int index) {
    if (_loading || _apps.isEmpty) return;
    setState(() {
      _cursor = index;
      _mode = _Mode.options;
      _action = 0;
    });
  }

  void _select() {
    if (_loading || _opening) return;
    if (_apps.isEmpty) {
      unawaited(_refresh());
      return;
    }
    switch (_mode) {
      case _Mode.browse:
        unawaited(_open());
      case _Mode.toolbar:
        if (_action == 0) {
          setState(() => _mode = _Mode.organize);
        } else {
          unawaited(_refresh());
        }
      case _Mode.organize:
        _options(_cursor);
      case _Mode.options:
        if (_action == 0) {
          _togglePin();
        } else if (_action == 1) {
          final count = _pinned.contains(_current.id) ? _pinned.length : _apps.length - _pinned.length;
          if (count < 2) {
            _notify('同组还有其他应用时，才可以调整顺序。');
            return;
          }
          setState(() {
            _origin = _cursor;
            _mode = _Mode.move;
          });
        } else {
          setState(() => _mode = _Mode.browse);
        }
      case _Mode.move:
        setState(() => _mode = _Mode.organize);
        _persist();
    }
  }

  void _back() {
    setState(() {
      if (_mode == _Mode.move) _shift(_origin);
      _mode = _mode == _Mode.organize || _mode == _Mode.toolbar ? _Mode.browse : _Mode.organize;
    });
  }

  KeyEventResult _keys(FocusNode node, KeyEvent event) {
    if (!_active) return KeyEventResult.ignored;
    if (_hold.handle(
      event,
      onTap: _select,
      onHold: () {
        if (_mode == _Mode.browse || _mode == _Mode.organize) _options(_cursor);
      },
    )) {
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowLeft:
        _move(-1, 0);
      case LogicalKeyboardKey.arrowRight:
        _move(1, 0);
      case LogicalKeyboardKey.arrowUp:
        if (_embedded && (_mode == _Mode.toolbar || _apps.isEmpty || _loading)) {
          if (event is KeyDownEvent) {
            setState(() => _mode = _Mode.browse);
            widget.onHeader?.call();
          }
        } else {
          _move(0, -1);
        }
      case LogicalKeyboardKey.arrowDown:
        _move(0, 1);
      case LogicalKeyboardKey.contextMenu:
        if (event is KeyDownEvent && _mode != _Mode.move) _options(_cursor);
      case LogicalKeyboardKey.escape:
      case LogicalKeyboardKey.goBack:
      case LogicalKeyboardKey.browserBack:
        if (event is KeyDownEvent) unawaited(Navigator.maybePop(context));
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: _embedded || !_editing,
    onPopInvokedWithResult: (popped, _) {
      if (popped || !_active) return;
      _hold.cancel();
      if (_editing || _mode == _Mode.toolbar) {
        _back();
      } else {
        widget.onHeader?.call();
      }
    },
    child: Focus(
      autofocus: !_embedded,
      focusNode: widget.panelFocus,
      onFocusChange: (focused) {
        if (!focused) _hold.cancel();
      },
      onKeyEvent: _keys,
      child: Material(
        color: ink,
        child: Container(
          decoration: const BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(.63, -.75),
              radius: 1.32,
              colors: [Color(0xff284350), Color(0xff151e2b), ink],
              stops: [0, .52, 1],
            ),
          ),
          padding: EdgeInsets.fromLTRB(46, _embedded ? 98 : 31, 46, 26),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(_editing ? '整理应用' : '电视应用', style: type(26, bold: true)),
                  const Spacer(),
                  if (_apps.isNotEmpty) ..._actions(),
                ],
              ),
              const SizedBox(height: 20),
              Expanded(child: _apps.isEmpty ? _empty() : _grid()),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _message ?? _hint,
                      style: type(14, color: muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (_apps.length > _columns * _lines && !_bar)
                    Text('${_cursor + 1} / ${_apps.length}', style: type(14, color: muted)),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );

  String get _hint {
    if (_loading && _apps.isNotEmpty) return '正在刷新…';
    return switch (_mode) {
      _Mode.browse || _Mode.toolbar || _Mode.options => '',
      _Mode.organize => '按确定选择置顶或移动',
      _Mode.move => '同组内移动    确定保存    返回取消',
    };
  }

  List<Widget> _actions() {
    if (_mode == _Mode.options) {
      final pinned = _pinned.contains(_current.id);
      return [
        _button(0, pinned ? '取消置顶' : '置顶', pinned ? TvIcons.push_pin : TvIcons.push_pin_outlined),
        _button(1, '移动', TvIcons.open_with_rounded),
        _button(2, '完成', TvIcons.check_rounded),
      ];
    }
    if (_editing) {
      return [
        Flexible(child: Text(_current.name, style: type(18, bold: true), overflow: TextOverflow.ellipsis, maxLines: 1)),
        if (_mode == _Mode.move) ...[
          const SizedBox(width: 12),
          const Icon(TvIcons.open_with_rounded, color: Colors.white),
        ],
      ];
    }
    return [_button(0, '整理应用', TvIcons.tune_rounded), _button(1, '刷新', TvIcons.refresh_rounded)];
  }

  Widget _button(int index, String text, IconData icon) => Padding(
    padding: const EdgeInsets.only(left: 14),
    child: ActionPill(
      icon: icon,
      label: text,
      focused: _active && _bar && _action == index,
      onTap: () {
        if (_loading) return;
        _action = index;
        if (!_editing) _mode = _Mode.toolbar;
        _select();
      },
    ),
  );

  Widget _empty() => Center(
    child:
        _loading
            ? const TvActivity()
            : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const TvGlass(
                  radius: 36,
                  tint: Color(0x24ffffff),
                  padding: EdgeInsets.all(17),
                  child: Icon(TvIcons.apps_rounded, size: 38, color: Colors.white),
                ),
                const SizedBox(height: 20),
                Text('暂未找到可打开的电视应用', style: type(21, bold: true)),
                const SizedBox(height: 24),
                ActionPill(icon: TvIcons.refresh, label: '重新扫描', focused: _active, onTap: _refresh),
              ],
            ),
  );

  Widget _grid() {
    return Align(
      alignment: Alignment.topCenter,
      child: RowWindow(
        first: math.max(0, _cursor ~/ _columns - _lines + 1),
        total: (_apps.length + _columns - 1) ~/ _columns,
        visible: _lines,
        stride: _embedded ? 110 : 125,
        spacing: 13,
        bleed: 6,
        motion: widget.motion ?? _motion,
        rowBuilder:
            (row) => Row(
              children: [
                for (var i = row * _columns; i < math.min((row + 1) * _columns, _apps.length); i++) ...[
                  if (i > row * _columns) const SizedBox(width: 16),
                  _tile(i),
                ],
              ],
            ),
      ),
    );
  }

  Widget _tile(int i) {
    final app = _apps[i];
    final focused = _active && i == _cursor && _mode != _Mode.toolbar;
    final moving = focused && _mode == _Mode.move;
    final pinned = _pinned.contains(app.id);
    final image = app.icon;
    const fallback = Icon(TvIcons.apps_rounded, size: 44, color: Colors.white70);
    return Semantics(
      key: ValueKey(app.id),
      button: true,
      focused: focused,
      label: pinned ? '${app.name}，已置顶' : app.name,
      child: GestureDetector(
        onTap: () {
          if (_loading || _opening) return;
          if (_mode == _Mode.move) {
            if (_pinned.contains(app.id) == _pinned.contains(_current.id)) {
              _shift(i);
              _select();
            }
          } else if (_editing) {
            _options(i);
          } else {
            setState(() {
              _cursor = i;
              _mode = _Mode.browse;
            });
            unawaited(_open());
          }
        },
        onLongPress: _mode == _Mode.move ? null : () => _options(i),
        child: TvTween(
          duration: (widget.motion ?? _motion) ? const Duration(milliseconds: 150) : Duration.zero,
          value: focused ? 1.04 : 1,
          builder: (_, scale, child) => Transform.scale(scale: scale, child: child),
          child: RepaintBoundary(
            child: Container(
              width: 131,
              height: _embedded ? 97 : 112,
              decoration: TvGlass.surface(
                radius: 16,
                tint:
                    moving
                        ? const Color(0xce285d73)
                        : focused
                        ? const Color(0x24ffffff)
                        : const Color(0x10ffffff),
                bright: focused,
              ).copyWith(
                border:
                    focused
                        ? Border.all(color: Colors.white, width: 2.4, strokeAlign: BorderSide.strokeAlignOutside)
                        : null,
              ),
              child: Stack(
                children: [
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox.square(
                            dimension: 54,
                            child:
                                image == null
                                    ? fallback
                                    : Image.memory(image, gaplessPlayback: true, errorBuilder: (_, _, _) => fallback),
                          ),
                          const SizedBox(height: 6),
                          Text(app.name, style: type(14, bold: focused), maxLines: 1, overflow: TextOverflow.ellipsis),
                        ],
                      ),
                    ),
                  ),
                  if (moving || pinned)
                    Positioned(
                      top: 9,
                      right: 9,
                      child: Icon(
                        moving ? TvIcons.open_with_rounded : TvIcons.push_pin_rounded,
                        color: Colors.white,
                        size: 15,
                      ),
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
