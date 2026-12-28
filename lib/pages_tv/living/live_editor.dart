import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'art.dart';
import 'live_data.dart';
import 'phone_input.dart';
import 'tv_icons.dart';

class LiveEditor extends StatefulWidget {
  const LiveEditor({super.key, this.initial, this.offerDemo = false});
  final bool offerDemo;
  final LiveSource? initial;

  @override
  State<LiveEditor> createState() => _LiveEditorState();
}

class _LiveEditorState extends State<LiveEditor> {
  late final _name = TextEditingController(text: widget.initial?.name);
  late final _url = TextEditingController(text: widget.initial?.url);
  late final _guide = TextEditingController(text: widget.initial?.guide);
  late bool _playlist = widget.initial?.playlist ?? true;
  bool _waiting = false;
  String? _error;
  final _save = FocusNode();

  @override
  void dispose() {
    _save.dispose();
    _name.dispose();
    _url.dispose();
    _guide.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_waiting) return;
    setState(() {
      _waiting = true;
      _error = null;
    });
    try {
      final source = LiveSource(
        id: widget.initial?.id ?? DateTime.now().microsecondsSinceEpoch.toString(),
        name: _name.text.trim().isEmpty ? (_playlist ? '我的频道' : '直播频道') : _name.text.trim(),
        url: liveUrl(_url.text).toString(),
        playlist: _playlist,
        guide: _guide.text.trim().isEmpty ? '' : liveUrl(_guide.text).toString(),
      );
      final result = _playlist ? await compute(loadLiveSource, source) : source.single();
      if (mounted) Navigator.pop(context, result);
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _waiting = false;
          _error = error is LiveError ? error.message : '读取失败，请检查地址后重试。';
        });
      }
    }
  }

  Future<void> _scan() async {
    if (_waiting) return;
    final text = await phoneInput(context, title: '发送公开直播地址，请勿包含密钥');
    if (!mounted || text == null) return;
    try {
      if (text.length > 4096 || text.contains(RegExp(r'\s'))) {
        throw const LiveError('请一次只填写一个完整的直播地址。');
      }
      final address = liveUrl(text);
      setState(() {
        _url.text = text;
        final path = address.path.toLowerCase();
        if (path.endsWith('.m3u8')) _playlist = false;
        if (path.endsWith('.m3u')) _playlist = true;
        _error = null;
      });
      // Leave the URL on screen for review. Never fetch just from a phone submission.
      _save.requestFocus();
    } on LiveError catch (e) {
      setState(() => _error = e.message);
    }
  }

  Widget _field(String label, TextEditingController controller, {bool address = false, bool last = false}) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: TextField(
      controller: controller,
      readOnly: _waiting,
      keyboardType: address ? TextInputType.url : TextInputType.text,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      autocorrect: false,
      style: type(15),
      textInputAction: last ? TextInputAction.done : TextInputAction.next,
      onSubmitted: last ? (_) => _save.requestFocus() : null,
      inputFormatters: [LengthLimitingTextInputFormatter(address ? 4096 : 80)],
      decoration: InputDecoration(
        labelText: label,
        labelStyle: type(14, color: muted),
        border: const OutlineInputBorder(),
        focusedBorder: const OutlineInputBorder(borderSide: BorderSide(color: Colors.white, width: 2)),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final hint = widget.initial?.suggestedGuide ?? '';
    return Dialog(
      insetPadding: const EdgeInsets.all(22),
      child: SizedBox(
        width: 620,
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 23),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.initial == null ? '添加直播源' : '编辑直播源', style: type(23, bold: true)),
              const SizedBox(height: 15),
              Row(
                children: [
                  _Button(
                    autofocus: true,
                    icon: _playlist ? TvIcons.radio_button_checked : TvIcons.radio_button_off,
                    title: 'M3U 频道列表',
                    onPressed: () => setState(() => _playlist = true),
                  ),
                  const SizedBox(width: 12),
                  _Button(
                    icon: !_playlist ? TvIcons.radio_button_checked : TvIcons.radio_button_off,
                    title: '单个频道',
                    onPressed: () => setState(() => _playlist = false),
                  ),
                  if (widget.offerDemo) ...[
                    const SizedBox(width: 12),
                    _Button(
                      icon: TvIcons.play_circle_outline,
                      title: '大雄兔点播测试',
                      onPressed: () {
                        if (_waiting) return;
                        final demo = LiveSource(
                          id: DateTime.now().microsecondsSinceEpoch.toString(),
                          name: '大雄兔 · 点播测试',
                          url: liveDemoUrl,
                          playlist: false,
                        );
                        Navigator.pop(context, demo.single());
                      },
                    ),
                  ],
                ],
              ),
              _field(_playlist ? 'M3U 订阅地址' : 'HLS 直播地址', _url, address: true),
              _field(_playlist ? '列表名称（选填）' : '频道名称（选填，建议与节目单一致）', _name),
              _field('XMLTV 节目单地址（选填，支持 .xml 和 .xml.gz）', _guide, address: true, last: true),
              if (_playlist && hint.isNotEmpty) ...[
                const SizedBox(height: 10),
                _Button(
                  icon: TvIcons.calendar_month_outlined,
                  title: '填入列表附带的节目单',
                  onPressed: () => _guide.text = hint,
                ),
              ],
              const SizedBox(height: 14),
              Text(
                _error ?? '仅添加获授权的来源。优先使用 HTTPS，避免在 HTTP 地址中携带密钥。',
                style: type(13, color: _error == null ? muted : const Color(0xffffc0ae)),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  _Button(
                    node: _save,
                    icon: TvIcons.check_rounded,
                    title: _waiting ? '正在读取…' : '保存',
                    onPressed: _submit,
                  ),
                  const SizedBox(width: 12),
                  _Button(icon: TvIcons.qr_code_rounded, title: '手机填写地址', onPressed: _scan),
                  const SizedBox(width: 12),
                  _Button(icon: TvIcons.close, title: '取消', onPressed: () => Navigator.pop(context)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Button extends StatefulWidget {
  const _Button({required this.icon, required this.title, required this.onPressed, this.autofocus = false, this.node});
  final IconData icon;
  final String title;
  final VoidCallback onPressed;
  final bool autofocus;
  final FocusNode? node;

  @override
  State<_Button> createState() => _ButtonState();
}

class _ButtonState extends State<_Button> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: widget.node,
    autofocus: widget.autofocus,
    onFocusChange: (f) => setState(() => _focused = f),
    onKeyEvent: (node, event) {
      if (![
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.numpadEnter,
        LogicalKeyboardKey.select,
        LogicalKeyboardKey.gameButtonA,
      ].contains(event.logicalKey)) {
        return KeyEventResult.ignored;
      }
      if (event is KeyDownEvent) widget.onPressed();
      return KeyEventResult.handled;
    },
    child: ActionPill(icon: widget.icon, label: widget.title, focused: _focused, onTap: widget.onPressed),
  );
}
