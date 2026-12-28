import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'art.dart';
import 'library.dart';
import 'motion.dart';
import 'tv_icons.dart';

class HouseholdPage extends StatefulWidget {
  const HouseholdPage({super.key, required this.library});

  final LivingLibrary library;

  @override
  State<HouseholdPage> createState() => _HouseholdPageState();
}

const _accept = [
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.gameButtonA,
];
const _back = [LogicalKeyboardKey.escape, LogicalKeyboardKey.goBack, LogicalKeyboardKey.browserBack];

class _HouseholdPageState extends State<HouseholdPage> {
  static const _vault = MethodChannel('living/vault');
  static const _pinKey = 'living.household.pin.v1';

  LivingLibrary get _library => widget.library;
  List<String> get _members => _library.members;
  bool get _canAdd => !_library.kids && _members.length < 8;
  bool get _canProtect => !_library.kids && _library.member != '家庭';
  late int _selected = math.max(0, _members.indexOf(_library.member));
  bool _busy = false;
  String? _message;

  Future<bool> _authorize() async {
    final pin = await _vault.invokeMethod<String>('read', _pinKey);
    if (!mounted) return false;
    if ((pin == null && _library.kids) || (pin != null && !RegExp(r'^\d{4}$').hasMatch(pin))) {
      throw const FormatException('Unavailable PIN');
    }
    final verified = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder:
          (_) => _PinDialog(
            expected: pin,
            title:
                pin == null
                    ? '设置 4 位家长 PIN'
                    : _library.kids
                    ? '退出儿童模式'
                    : '进入儿童模式',
          ),
    );
    if (verified == null || !mounted) return false;
    if (pin == null) {
      await _vault.invokeMethod<void>('write', {'key': _pinKey, 'value': verified});
    }
    return true;
  }

  Future<bool> _verifyProfile(String name) async {
    final pin = await _library.readPin(name);
    if (!mounted) return false;
    if (pin == null || !RegExp(r'^\d{4}$').hasMatch(pin)) {
      throw const FormatException('Unavailable profile PIN');
    }
    final verified = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PinDialog(expected: pin, title: '验证成员 PIN'),
    );
    return mounted && verified != null;
  }

  Future<void> _managePin() async {
    if (!_canProtect) return;
    final name = _library.member;
    if (_library.protected(name)) {
      final remove = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: Text('管理成员 PIN', style: type(21, bold: true)),
              content: Text('修改或关闭前，请先验证当前成员的 PIN。', style: type(15, color: muted)),
              actions: [
                FilledButton(autofocus: true, onPressed: () => Navigator.pop(ctx, false), child: const Text('修改 PIN')),
                FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('关闭保护')),
              ],
            ),
      );
      if (!mounted || remove == null || !await _verifyProfile(name)) return;
      if (remove) {
        await _library.setPin(name, null);
        if (mounted) setState(() => _message = '已关闭当前成员的 PIN 保护');
        return;
      }
    }
    if (!mounted || name != _library.member) return;
    final pin = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _PinDialog(expected: null, title: '设置 4 位成员 PIN', kind: '成员'),
    );
    if (!mounted || pin == null || name != _library.member) return;
    await _library.setPin(name, pin);
    if (mounted) setState(() => _message = '已设置成员 PIN，下次切换到此成员时需验证');
  }

  Future<String?> _newMember() async {
    final form = GlobalKey<FormState>();
    String name = '';
    return showDialog<String>(
      context: context,
      builder: (ctx) {
        void submit() {
          if (form.currentState!.validate()) Navigator.pop(ctx, name);
        }

        return AlertDialog(
          title: Text('添加成员', style: type(21, bold: true)),

          content: SizedBox(
            width: 340,
            child: Form(
              key: form,
              child: TextFormField(
                autofocus: true,
                style: type(17),
                maxLength: 12,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(hintText: '成员昵称', hintStyle: type(16, color: muted)),
                validator: (text) {
                  name = text?.trim() ?? '';
                  if (name.isEmpty || name.length > 12) return '请输入 1 至 12 个字';
                  if (_members.contains(name)) return '这个名字已有人使用';
                  return null;
                },
                onFieldSubmitted: (_) => submit(),
              ),
            ),
          ),
          actions: [
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(onPressed: submit, child: const Text('添加并切换')),
          ],
        );
      },
    );
  }

  Future<void> _clearHistory() async {
    final clear = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text('清除观看记录？', style: type(21, bold: true)),

            content: SizedBox(
              width: 375,
              child: Text(
                '将清除「${_library.member}」的内置影片、音乐和公开订阅观看记录。保留收藏、私人片单、网盘及其他成员的记录。',
                style: type(15, color: muted).copyWith(height: 1.6),
              ),
            ),
            actions: [
              FilledButton(autofocus: true, onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确认清除')),
            ],
          ),
    );
    if (!mounted || clear != true) return;
    await _library.clearHistory();
    if (mounted) setState(() => _message = '已清除当前成员的观看记录和播放进度');
  }

  Future<void> _select(int index) async {
    if (_busy) return;
    setState(() {
      _selected = index;
      _message = null;
      _busy = true;
    });
    try {
      final members = _members;
      if (index == members.length + 2) {
        await _managePin();
        return;
      }
      if (index == members.length + 1) {
        await _clearHistory();
        return;
      }
      if (index == members.length && !_canAdd) return;
      final name = index == members.length ? await _newMember() : members[index];
      if (!mounted || name == null) return;
      if (name == _library.member) {
        Navigator.pop(context, false);
        return;
      }
      if ((_library.kids || name == '儿童') && !await _authorize()) return;
      if (!mounted) return;
      if (_library.protected(name) && !await _verifyProfile(name)) return;
      if (!mounted) return;
      await _library.switchMember(name);
      if (mounted) Navigator.pop(context, true);
    } on Object {
      if (mounted) setState(() => _message = '操作未完成，请检查电视的安全存储后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  KeyEventResult _keys(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (_busy) return KeyEventResult.handled;
    final key = event.logicalKey;
    final count = _members.length;
    final footer = _selected >= count;
    final col = _selected % 4;
    if (_back.contains(key)) {
      if (event is KeyDownEvent) Navigator.pop(context);
    } else if (_accept.contains(key)) {
      if (event is KeyDownEvent) unawaited(_select(_selected));
    } else if (key == LogicalKeyboardKey.contextMenu && _canProtect) {
      if (event is KeyDownEvent) unawaited(_select(count + 2));
    } else if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
      final step = key == LogicalKeyboardKey.arrowRight ? 1 : -1;
      if (footer) {
        setState(
          () => _selected = (_selected + step).clamp(_canAdd ? count : count + 1, _canProtect ? count + 2 : count + 1),
        );
      } else if (col + step >= 0 && col + step < 4 && _selected + step < count) {
        setState(() => _selected += step);
      }
    } else if (key == LogicalKeyboardKey.arrowDown) {
      if (!footer) {
        setState(() {
          if (_selected < 4 && count > 4) {
            _selected = math.min(count - 1, _selected + 4);
          } else {
            _selected = _canAdd && col < 2 ? count : count + 1;
          }
        });
      }
    } else if (key == LogicalKeyboardKey.arrowUp) {
      if (footer) {
        setState(() => _selected = _selected == count ? (count > 4 ? 4 : 0) : count - 1);
      } else if (_selected >= 4) {
        setState(() => _selected -= 4);
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  static const _tints = [
    Color(0xff5986b4),
    Color(0xff765ba0),
    Color(0xffb3604d),
    Color(0xff397c7d),
    Color(0xff855776),
    Color(0xff4c7960),
    Color(0xff875d48),
  ];

  Color _tint(int index) => _members[index] == '儿童' ? const Color(0xff33948b) : _tints[index];

  @override
  Widget build(BuildContext context) {
    final members = _members;
    final compact = members.length > 4;
    final current = math.max(0, members.indexOf(_library.member));
    final tint = _tint(_selected < members.length ? _selected : current);
    return PopScope<bool>(
      canPop: !_busy,
      child: Focus(
        onKeyEvent: _keys,
        autofocus: true,
        child: Material(
          color: ink,
          child: AnimatedContainer(
            duration: _library.motion ? const Duration(milliseconds: 260) : Duration.zero,
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(0, -.86),
                radius: 1.1,
                colors: [Color.lerp(ink, tint, .46)!, ink],
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(46, 39, 46, 36),
              child: Column(
                children: [
                  Text('家庭成员', style: type(32, bold: true)),
                  const SizedBox(height: 10),
                  Text('收藏和进度按成员保存，进出儿童模式需家长 PIN', style: type(15, color: muted)),
                  Expanded(
                    child: Center(
                      child: Wrap(
                        alignment: compact ? WrapAlignment.start : WrapAlignment.center,
                        spacing: 16,
                        runSpacing: 19,
                        children: [for (final (index, name) in members.indexed) _tile(name, index, compact: compact)],
                      ),
                    ),
                  ),
                  if (_message case final text?) ...[
                    Text(text, style: type(14, color: muted)),
                    const SizedBox(height: 14),
                  ],
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (_canAdd) ...[
                        ActionPill(
                          icon: TvIcons.person_add_alt_1_rounded,
                          label: '添加成员',
                          focused: _selected == members.length,
                          onTap: () => _select(members.length),
                        ),
                        const SizedBox(width: 16),
                      ],
                      ActionPill(
                        icon: TvIcons.history_rounded,
                        label: '清除观看记录',
                        focused: _selected == members.length + 1,
                        onTap: () => _select(members.length + 1),
                      ),
                      if (_canProtect) ...[
                        const SizedBox(width: 16),
                        ActionPill(
                          icon: TvIcons.lock_outline_rounded,
                          label: _library.protected(_library.member) ? '管理成员 PIN' : '设置成员 PIN',
                          focused: _selected == members.length + 2,
                          onTap: () => _select(members.length + 2),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tile(String name, int index, {required bool compact}) {
    final selected = _selected == index;
    final active = name == _library.member;
    final child = name == '儿童';
    final side = compact ? 82.0 : 140.0;
    final radius = BorderRadius.circular(side * .30);
    final tint = _tint(index);
    return Semantics(
      button: true,
      selected: active,
      focused: selected,
      child: GestureDetector(
        onTap: () => _select(index),
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: 205,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedScale(
                scale: selected ? 1.045 : 1,
                duration: _library.motion ? const Duration(milliseconds: 135) : Duration.zero,
                curve: Curves.easeOut,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: side,
                      height: side,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color.lerp(tint, Colors.white, .36)!, tint, Color.lerp(tint, ink, .44)!],
                        ),
                        borderRadius: radius,
                        boxShadow:
                            selected
                                ? [
                                  BoxShadow(color: Color.lerp(ink, tint, .35)!, spreadRadius: 3),
                                  const BoxShadow(color: Colors.white, spreadRadius: 5.5),
                                ]
                                : null,
                      ),
                      child:
                          name == '家庭' || child
                              ? CustomPaint(size: Size.square(side), painter: _Portrait(kids: child))
                              : Text(name.characters.first, style: type(side * .46, bold: true)),
                    ),
                    if (active)
                      Positioned(
                        right: -4,
                        bottom: -4,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                            border: Border.all(color: ink, width: 2),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(
                              TvIcons.check_rounded,
                              color: ink,
                              size: compact ? 14 : 19,
                              semanticLabel: '当前使用',
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              SizedBox(height: compact ? 11 : 21),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (child || _library.protected(name)) ...[
                    const Icon(TvIcons.lock_outline_rounded, size: 15, color: muted),
                    const SizedBox(width: 5),
                  ],
                  Flexible(
                    child: Text(
                      child ? '儿童模式' : name,
                      style: type(compact ? 16 : 19, bold: selected, color: selected ? Colors.white : muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Built-in portraits stay local, including when the TV is offline.
class _Portrait extends CustomPainter {
  const _Portrait({required this.kids});
  final bool kids;
  @override
  bool shouldRepaint(_Portrait oldDelegate) => kids != oldDelegate.kids;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 100);
    final paint = Paint();
    const cream = Color(0xfffff2db);
    const dark = Color(0xff21384c);
    if (kids) {
      // Two ears behind a cream-coloured bear face.
      for (final x in [29.0, 71.0]) {
        canvas.drawCircle(Offset(x, 32), 11, paint..color = cream);
        canvas.drawCircle(Offset(x, 32), 6, paint..color = const Color(0xffefb184));
      }
      canvas.drawOval(const Rect.fromLTWH(19, 25, 62, 56), paint..color = cream);
      for (final x in [38.0, 62.0]) {
        canvas.drawCircle(Offset(x, 50), 2.5, paint..color = dark);
      }
      canvas.drawOval(const Rect.fromLTWH(39, 55, 22, 17), paint..color = const Color(0xfff4cc99));
      canvas.drawOval(const Rect.fromLTWH(46, 57, 8, 6), paint..color = dark);
      canvas.drawPath(
        Path()
          ..moveTo(45, 65)
          ..quadraticBezierTo(50, 70, 55, 65),
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.7
          ..strokeCap = StrokeCap.round,
      );
    } else {
      // A lit cabin under a rising moon.
      canvas.drawCircle(const Offset(67, 28), 10, paint..color = const Color(0xffffdc9c));
      canvas.drawPath(
        Path()
          ..moveTo(27, 51)
          ..lineTo(50, 31)
          ..lineTo(73, 51)
          ..lineTo(73, 75)
          ..lineTo(27, 75)
          ..close(),
        paint..color = cream,
      );
      canvas.drawRect(const Rect.fromLTWH(43, 54, 14, 21), paint..color = const Color(0xffbd7156));
      canvas.drawCircle(const Offset(53, 65), 1.3, paint..color = cream);
      canvas.drawPath(
        Path()
          ..moveTo(20, 56)
          ..lineTo(50, 30)
          ..lineTo(80, 56),
        paint
          ..color = dark
          ..style = PaintingStyle.stroke
          ..strokeWidth = 6
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawLine(const Offset(20, 76), const Offset(80, 76), paint..strokeWidth = 3.5);
    }
    canvas.restore();
  }
}

/// Keep the PIN off the system keyboard, clipboard and text editing history.
class _PinDialog extends StatefulWidget {
  const _PinDialog({required this.expected, required this.title, this.kind = '家长'});

  final String? expected;
  final String title;
  final String kind;

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  static const _buttons = ['1', '2', '3', '4', '5', '6', '7', '8', '9', '退格', '0', '取消'];
  int _selected = 0;
  String _entry = '';
  String? _first;
  String? _error;

  void _input(String value) {
    if (value == '取消') {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _error = null;
      if (value == '退格') {
        if (_entry.isNotEmpty) _entry = _entry.substring(0, _entry.length - 1);
        return;
      }
      _entry += value;
      if (_entry.length != 4) return;
      final expected = widget.expected ?? _first;
      if (expected == null) {
        _first = _entry;
      } else if (_entry == expected) {
        Navigator.pop(context, _entry);
      } else {
        _error = widget.expected == null ? '两次输入不一致，请重新设置' : 'PIN 不正确，请重新输入';
        _first = null;
      }
      _entry = '';
    });
  }

  KeyEventResult _keys(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final col = _selected % 3;
    if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
      final move = key == LogicalKeyboardKey.arrowUp ? -3 : 3;
      if (_selected + move >= 0 && _selected + move < 12) setState(() => _selected += move);
    } else if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
      final move = key == LogicalKeyboardKey.arrowLeft ? -1 : 1;
      if (col + move >= 0 && col + move < 3) setState(() => _selected += move);
    } else if (event is KeyDownEvent) {
      if (_accept.contains(key)) {
        _input(_buttons[_selected]);
      } else if (_back.contains(key)) {
        _input('取消');
      } else if (key == LogicalKeyboardKey.backspace) {
        _input('退格');
      } else if (RegExp(r'^[0-9]$').hasMatch(key.keyLabel)) {
        _input(key.keyLabel);
      } else {
        return KeyEventResult.ignored;
      }
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final title = _first != null ? '再次输入${widget.kind} PIN' : widget.title;
    return Dialog(
      child: Focus(
        autofocus: true,
        onKeyEvent: _keys,
        child: SizedBox(
          width: 342,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title, style: type(21, bold: true)),
                const SizedBox(height: 8),
                if (_error case final message?) Text(message, style: type(14, color: const Color(0xffffc59b))),
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (int i = 0; i < 4; i++)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Icon(
                          i < _entry.length ? TvIcons.circle : TvIcons.circle_outlined,
                          size: 15,
                          color: Colors.white,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 22),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (index, text) in _buttons.indexed)
                      Semantics(
                        button: true,
                        focused: _selected == index,
                        child: GestureDetector(
                          onTap: () => _input(text),
                          child: Container(
                            height: 42,
                            width: 90,
                            alignment: Alignment.center,
                            decoration: TvGlass.surface(
                              radius: 21,
                              bright: index == _selected,
                              tint: index == _selected ? Colors.white : Colors.white10,
                            ),
                            child: Text(
                              text,
                              style: type(
                                text.length == 1 ? 18 : 14,
                                bold: true,
                                color: index == _selected ? ink : Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
