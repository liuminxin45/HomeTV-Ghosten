part of 'vod.dart';

class _Choices extends StatefulWidget {
  const _Choices(this.title, this.items, this.start, {this.checked});
  final Set<int>? checked;
  final String title;
  final List<String> items;
  final int start;
  @override
  State<_Choices> createState() => _ChoiceState();
}

class _ChoiceState extends State<_Choices> {
  late int _index = widget.start;
  void _choose(int index) {
    final checked = widget.checked;
    if (checked == null || index == 0) {
      if (checked == null || checked.isNotEmpty) Navigator.pop(context, index);
      return;
    }
    setState(() {
      _index = index;
      if (!checked.add(index)) checked.remove(index);
    });
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    switch (e.logicalKey) {
      case LogicalKeyboardKey.arrowUp:
      case LogicalKeyboardKey.arrowDown:
        setState(
          () =>
              _index = (_index + (e.logicalKey == LogicalKeyboardKey.arrowUp ? -1 : 1)).clamp(
                0,
                widget.items.length - 1,
              ),
        );
      case LogicalKeyboardKey.arrowLeft when widget.checked != null:
        setState(() => _index = 0);
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.select:
      case LogicalKeyboardKey.numpadEnter:
      case LogicalKeyboardKey.gameButtonA:
        if (e is KeyDownEvent) _choose(_index);
      case LogicalKeyboardKey.goBack:
      case LogicalKeyboardKey.escape:
      case LogicalKeyboardKey.browserBack:
        if (e is KeyDownEvent) Navigator.pop(context);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    autofocus: true,
    onKeyEvent: _key,
    child: AlertDialog(
      title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: type(22, bold: true)),
      content: SizedBox(
        width: widget.checked == null ? 425 : 525,
        child: RowWindow(
          first: math.max(0, _index - 3),
          total: widget.items.length,
          visible: math.min(6, widget.items.length),
          stride: 49,
          spacing: 4,
          rowBuilder:
              (i) => Semantics(
                checked: widget.checked != null && i > 0 ? widget.checked!.contains(i) : null,
                button: true,
                focused: i == _index,
                enabled: widget.checked == null || i > 0 || widget.checked!.isNotEmpty,
                child: GestureDetector(
                  onTap: () => _choose(i),
                  child: Container(
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.symmetric(horizontal: 17),
                    decoration: BoxDecoration(
                      color: i == _index ? Colors.white : Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        if (widget.checked != null && i > 0) ...[
                          Icon(
                            widget.checked!.contains(i) ? TvIcons.check_circle_rounded : TvIcons.circle_outlined,
                            size: 18,
                            color: i == _index ? ink : Colors.white,
                          ),
                          const SizedBox(width: 12),
                        ],
                        Expanded(
                          child: Text(
                            widget.checked == null || i != 0
                                ? widget.items[i]
                                : (widget.checked!.isEmpty ? '选好后按左键返回此处' : '确认订阅 ${widget.checked!.length} 个搜索站'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type(16, color: i == _index ? ink : Colors.white, bold: i == _index),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
        ),
      ),
    ),
  );
}

enum _Mode { movie, source, search, box }

class _Editor extends StatefulWidget {
  const _Editor({this.mode = _Mode.movie});
  final _Mode mode;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  final _text = TextEditingController();
  final _save = FocusNode();
  late final _input = FocusNode(
    onKeyEvent: (_, event) {
      if (event.logicalKey != LogicalKeyboardKey.arrowDown) return KeyEventResult.ignored;
      if (event is KeyDownEvent) _save.requestFocus();
      return KeyEventResult.handled;
    },
  );
  String? _error;
  bool get _box => widget.mode == _Mode.box;
  bool get _source => widget.mode == _Mode.source || _box;
  bool get _search => widget.mode == _Mode.search;
  String get _label =>
      _search
          ? '搜索片名'
          : _box
          ? 'TVBox 搜索订阅'
          : _source
          ? '添加订阅地址'
          : '添加影片';

  @override
  void dispose() {
    _input.dispose();
    _save.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _phone() async {
    final value = await phoneInput(context, title: _label);
    if (!mounted || value == null) return;
    _text.text = value;
    setState(() => _error = null);
    _save.requestFocus();
  }

  void _submit() {
    try {
      if (_box && (_text.text.trimLeft().startsWith('{') || _text.text.trimLeft().startsWith('['))) {
        Navigator.pop(context, _text.text.trim());
      } else if (_source) {
        Navigator.pop(context, parseVodSourceAddress(_text.text));
      } else if (_search) {
        final text = _text.text.trim();
        if (text.isEmpty || text.length > 100) throw const FormatException('请输入 1 到 100 个字符。');
        Navigator.pop(context, text);
      } else {
        Navigator.pop(context, parseVod(_text.text));
      }
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(_label, style: type(23, bold: true)),
    content: SizedBox(
      width: 520,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _search
                ? '输入片名或拼音首字母'
                : _box
                ? '输入 HTTPS 订阅地址，也可扫码粘贴 TVBox JSON。勾选的站点将收到搜索词，不会自动加载站点首页。'
                : _source
                ? '支持公开 HTTPS 的 TVBox 单仓、多仓、苹果 CMS 和 JSON 片单。只导入可直接播放的内容，不运行插件。'
                : '电影用一行填写片名和 HTTPS 地址，中间用空格隔开。\n剧集首行写剧名，之后每行写集名和地址。可另起一行填写“海报 地址”。',
            style: type(14, color: muted).copyWith(height: 1.5),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _text,
            focusNode: _input,
            minLines: _search || _source ? 1 : 3,
            maxLines: _search || _source ? 1 : 4,
            maxLength:
                _box
                    ? 10000
                    : _source
                    ? 2048
                    : _search
                    ? 100
                    : 10000,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            keyboardType:
                _source
                    ? TextInputType.url
                    : _search
                    ? TextInputType.text
                    : TextInputType.multiline,
            style: type(15),
            decoration: InputDecoration(
              hintText:
                  _search
                      ? '片名或首字母'
                      : _source
                      ? 'https://example.org/cinema.json'
                      : '片名 https://example.org/movie.mp4',
              hintStyle: type(14, color: muted),
              border: const OutlineInputBorder(),
              focusedBorder: const OutlineInputBorder(borderSide: BorderSide(color: Colors.white, width: 2)),
              counterText: '',
            ),
          ),
          const SizedBox(height: 12),
          Text(_error ?? '手机输入请勿发送密码或私密链接。', style: type(13, color: _error == null ? muted : const Color(0xffffc0ae))),
        ],
      ),
    ),
    actions: [
      FilledButton(autofocus: true, onPressed: _input.requestFocus, child: const Text('手动输入')),
      FilledButton(onPressed: _phone, child: const Text('手机扫码')),
      FilledButton(
        focusNode: _save,
        onPressed: _submit,
        child: Text(
          _search
              ? '搜索'
              : _box
              ? '选择站点'
              : _source
              ? '订阅'
              : '保存',
        ),
      ),
      FilledButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
    ],
  );
}
