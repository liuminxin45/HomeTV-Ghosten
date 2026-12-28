part of 'cinema.dart';

/// A draft belongs to the open dialog. Back never alters the saved times.
class _SkipEditor extends StatefulWidget {
  const _SkipEditor({required this.intro, required this.ending, required this.current, required this.save});
  final int intro, ending, current;
  final Future<void> Function(int intro, int ending) save;

  @override
  State<_SkipEditor> createState() => _SkipEditorState();
}

class _SkipEditorState extends State<_SkipEditor> {
  late final _times = [widget.intro.clamp(0, 300), widget.ending.clamp(0, 300)];
  bool _busy = false, _failed = false;
  int _row = 0;
  bool get _hasPosition => widget.current > 0 && widget.current <= 300;
  int get _last => _hasPosition ? 4 : 3;
  String _duration(int t) => t == 0 ? '关闭' : _stamp(Duration(seconds: t));

  void _adjust(int row, int delta) {
    if (_busy) return;
    setState(() {
      _failed = false;
      _row = row;
      _times[row] = (_times[row] + delta).clamp(0, 300);
    });
  }

  Future<void> _save() async {
    if (_busy) return;
    final navigator = Navigator.of(context);
    if (_times[0] == widget.intro && _times[1] == widget.ending) {
      navigator.pop();
      return;
    }
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.save(_times.first, _times.last);
      if (mounted) navigator.pop((_times.first, _times.last));
    } on Object {
      if (mounted) {
        setState(() {
          _busy = false;
          _failed = true;
        });
      }
    }
  }

  void _accept(int row) {
    if (_busy) return;
    if (row == _last - 1) {
      setState(() {
        _times[0] = _times[1] = 0;
        _row = _last;
        _failed = false;
      });
    } else if (_hasPosition && row == 2) {
      _adjust(0, widget.current - _times.first);
    } else {
      unawaited(_save());
    }
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (_busy || event is KeyUpEvent) return KeyEventResult.handled;
    final key = event.logicalKey;
    if (_selectKeys.contains(key)) {
      if (event is KeyDownEvent) _accept(_row);
    } else if (_backKeys.contains(key)) {
      if (event is KeyDownEvent) Navigator.pop(context);
    } else if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
      setState(() => _row = (_row + (key == LogicalKeyboardKey.arrowUp ? -1 : 1)).clamp(0, _last));
    } else if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
      if (_row < 2) {
        final step = event is KeyRepeatEvent ? 15 : 5;
        _adjust(_row, key == LogicalKeyboardKey.arrowLeft ? -step : step);
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Widget _line(int row, String label, IconData icon) {
    final lit = row == _row;
    final color = lit ? ink : Colors.white;
    final timing = row < 2;
    Widget adjust(int delta) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _adjust(row, delta),
      child: SizedBox(
        width: 42,
        height: 44,
        child: Icon(delta < 0 ? TvIcons.chevron_left_rounded : TvIcons.chevron_right_rounded, color: color, size: 22),
      ),
    );
    return Semantics(
      button: true,
      focused: lit,
      child: GestureDetector(
        onTap: () => _accept(row),
        child: TvLift(
          focused: lit,
          radius: 12,
          scale: 1.016,
          rim: false,
          child: Container(
            height: 44,
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.only(left: 16, right: 6),
            decoration: BoxDecoration(
              color: lit ? Colors.white : Colors.white.withValues(alpha: timing ? .08 : .035),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Icon(icon, color: color, size: 20),
                const SizedBox(width: 12),
                Expanded(child: Text(label, style: type(16, color: color, bold: lit))),
                if (timing) ...[
                  adjust(-5),
                  SizedBox(
                    width: 56,
                    child: Text(
                      _duration(_times[row]),
                      textAlign: TextAlign.center,
                      style: type(16, color: color, bold: lit),
                    ),
                  ),
                  adjust(5),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Dialog(
      child: Focus(
        autofocus: true,
        onKeyEvent: _key,
        child: SizedBox(
          width: 438,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 21, 22, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('片头片尾', style: type(23, bold: true)),
                const SizedBox(height: 7),
                Text('整部剧适用，续播时保留观看位置', style: type(14, color: muted)),
                const SizedBox(height: 10),
                _line(0, '跳过片头', TvIcons.first_page_rounded),
                _line(1, '连播时跳过片尾', TvIcons.last_page_rounded),
                if (_hasPosition) _line(2, '用当前进度 ${_duration(widget.current)} 设置片头', TvIcons.history_rounded),
                _line(_last - 1, '重置片头片尾', TvIcons.refresh_rounded),
                _line(_last, _busy ? '正在保存…' : '保存', TvIcons.check_rounded),
                const SizedBox(height: 15),
                Text(
                  _failed
                      ? '未保存，请按确定重试'
                      : _row < 2
                      ? '左右调节 5 秒，长按加速，确定保存'
                      : '返回取消本次修改',
                  style: type(13, color: _failed ? const Color(0xffffd1a4) : muted),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
