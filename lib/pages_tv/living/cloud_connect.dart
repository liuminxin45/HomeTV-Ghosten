import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'art.dart';
import 'cloud_connect_login.dart';
import 'cloud_dav.dart';
import 'motion.dart';

/// Both providers issue their own app passwords. Their QR codes link only to
/// setup instructions. Never collect credentials through the LAN text form.
Future<CloudAccount?> connectNutstore(BuildContext context) =>
    showDialog<CloudAccount>(context: context, builder: (_) => const _ConnectPanel());

Future<CloudAccount?> connectNextcloud(BuildContext context) =>
    showDialog<CloudAccount>(context: context, builder: (_) => const _ConnectPanel(nextcloud: true));

enum DrivePreset {
  pan(
    '123 云盘',
    'https://webdav.123pan.cn/webdav/',
    'https://www.weibo.com/ttarticle/p/show?id=2309405214103219339373',
    '在 123 云盘 App 打开「我的 → 第三方挂载」，添加应用。建议只给影视目录授予只读权限。',
  ),
  nutstore(
    '坚果云',
    'https://dav.jianguoyun.com/dav/',
    'https://help.jianguoyun.com/?p=2064',
    '在坚果云 App 打开「设置 → 第三方应用管理」，为客厅电视生成一个应用密码。',
  );

  const DrivePreset(this.label, this.address, this.guide, this.tip);
  final String label;
  final String address;
  final String guide;
  final String tip;
}

class _ConnectPanel extends StatefulWidget {
  const _ConnectPanel({this.nextcloud = false});
  final bool nextcloud;

  @override
  State<_ConnectPanel> createState() => _ConnectPanelState();
}

class _ConnectPanelState extends State<_ConnectPanel> with WidgetsBindingObserver {
  DrivePreset _provider = DrivePreset.pan;
  var _row = 0;
  final _fields = ['', ''];
  String _error = '';
  NextcloudLogin? _flow;
  Uri? _code;
  Timer? _expiry;

  bool get _next => widget.nextcloud;
  int get _last => _next ? 1 : 3;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancel();
    super.dispose();
  }

  void _cancel() {
    _expiry?.cancel();
    _flow?.close();
    _flow = null;
    _code = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      _cancel();
      _fields[1] = '';
      if (mounted) setState(() => _error = '已取消连接，请重新操作');
    }
  }

  Future<void> _authorize() async {
    try {
      final flow = NextcloudLogin(_fields.first);
      setState(() => _flow = flow);
      _expiry = Timer(const Duration(minutes: 3), () {
        if (_flow == flow) {
          _cancel();
          setState(() => _error = '扫码已超时，请重新生成二维码');
        }
      });
      try {
        final code = await flow.start();
        if (_flow != flow) return;
        setState(() => _code = code);
        while (mounted && _flow == flow) {
          final account = await flow.poll();
          if (!mounted || _flow != flow) return;
          if (account != null) {
            Navigator.pop(context, account);
            return;
          }
          await Future<void>.delayed(const Duration(seconds: 1));
        }
      } catch (_) {
        if (_flow != flow) return;
        rethrow;
      } finally {
        if (_flow == flow) _cancel();
      }
    } on CloudFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = '未能完成扫码授权，请检查服务器地址后重试');
    }
  }

  void _switch(DrivePreset selection) {
    if (_provider == selection) return;
    setState(() {
      _row = 0;
      _fields.fillRange(0, _fields.length, '');
      _provider = selection;
      _error = '';
    });
  }

  String _label(int index) =>
      _next
          ? 'Nextcloud 站点地址'
          : index == 0
          ? '挂载账号'
          : '应用密码';

  Future<void> _activate(int row) async {
    if (_flow != null) return;
    setState(() {
      _row = row;
      _error = '';
    });
    if (row == _last) {
      if (_next) return _authorize();
      try {
        final account = CloudAccount(_provider.address, _fields.first, _fields.last);
        Navigator.pop(context, account);
      } on CloudFailure catch (e) {
        setState(() => _error = e.message);
      }
      return;
    }
    if (!_next && row == 0) {
      setState(() => _row = 1);
      return;
    }
    final index = _next ? 0 : row - 1;
    final value = await showDialog<String>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(_label(index), style: type(20, bold: true)),
            content: SizedBox(
              width: 490,
              child: TextFormField(
                initialValue: _fields[index],
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                obscureText: index == 1,
                style: type(18),
                keyboardType:
                    _next
                        ? TextInputType.url
                        : index == 1
                        ? TextInputType.visiblePassword
                        : TextInputType.text,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (text) => Navigator.pop(ctx, text),
              ),
            ),
          ),
    );
    if (!mounted || value == null) return;
    setState(() {
      if (index == 0 && _fields.first != value) _fields.last = '';
      _fields[index] = value.trim();
      if (_fields[index].isNotEmpty) _row++;
    });
    if (_next && _row == 1) await _authorize();
  }

  KeyEventResult _keys(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (const [LogicalKeyboardKey.goBack, LogicalKeyboardKey.browserBack, LogicalKeyboardKey.escape].contains(key)) {
      if (event is KeyDownEvent) Navigator.pop(context);
    } else if (_flow != null) {
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
      setState(() => _row = (_row + (key == LogicalKeyboardKey.arrowUp ? -1 : 1)).clamp(0, _last));
    } else if (!_next && _row == 0 && key == LogicalKeyboardKey.arrowLeft) {
      _switch(DrivePreset.pan);
    } else if (!_next && _row == 0 && key == LogicalKeyboardKey.arrowRight) {
      _switch(DrivePreset.nutstore);
    } else if (const [
      LogicalKeyboardKey.select,
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
      LogicalKeyboardKey.gameButtonA,
    ].contains(key)) {
      if (event is KeyDownEvent) unawaited(_activate(_row));
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Widget _option(int row, String label, {DrivePreset? provider}) {
    final selected = provider == null || _provider == provider;
    final focused = selected && _row == row;
    return Semantics(
      button: true,
      focused: focused,
      selected: provider == null ? null : selected,
      child: GestureDetector(
        onTap: () => provider == null ? _activate(row) : _switch(provider),
        child: Container(
          height: 43,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration:
              focused
                  ? const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.all(Radius.circular(18)))
                  : TvGlass.surface(
                    radius: 18,
                    tint: provider != null && selected ? const Color(0x33ffffff) : const Color(0x0dffffff),
                  ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: type(15, bold: selected, color: focused ? ink : Colors.white),
          ),
        ),
      ),
    );
  }

  Widget _qr(String url, String caption) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      RepaintBoundary(
        child: QrImageView(data: url, backgroundColor: Colors.white, size: 184, padding: const EdgeInsets.all(14)),
      ),
      const SizedBox(height: 10),
      Text(caption, style: type(13, color: muted)),
    ],
  );

  @override
  Widget build(BuildContext context) => PopScope<CloudAccount>(
    onPopInvokedWithResult: (popped, _) {
      if (popped) _cancel();
    },
    child: Focus(
      autofocus: true,
      onKeyEvent: _keys,
      child: Dialog(
        child: Container(
          padding: const EdgeInsets.all(28),
          width: 706,
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_next ? '连接 Nextcloud' : '连接网盘', style: type(25, bold: true)),
                    const SizedBox(height: 12),
                    if (_flow case final flow?) ...[
                      Text(flow.authority, maxLines: 1, overflow: TextOverflow.ellipsis, style: type(18)),
                      const SizedBox(height: 14),
                      Text('请先核对网址，再在手机上登录并授权。\n二维码三分钟内有效。', style: type(15, color: muted).copyWith(height: 1.6)),
                    ] else ...[
                      if (!_next)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Row(
                            children: [
                              Expanded(child: _option(0, DrivePreset.pan.label, provider: DrivePreset.pan)),
                              const SizedBox(width: 9),
                              Expanded(child: _option(0, DrivePreset.nutstore.label, provider: DrivePreset.nutstore)),
                            ],
                          ),
                        ),
                      Text(
                        _next ? '输入自己的 HTTPS 站点地址，例如 https://cloud.example.org。扫码后在手机浏览器中登录。' : _provider.tip,
                        style: type(14, color: muted).copyWith(height: 1.45),
                      ),
                      const SizedBox(height: 12),
                      for (var i = 0; i < (_next ? 1 : 2); i++) ...[
                        _option(
                          _next ? 0 : i + 1,
                          _fields[i].isEmpty
                              ? _label(i)
                              : i == 0
                              ? _fields[i]
                              : '应用密码已输入',
                        ),
                        const SizedBox(height: 8),
                      ],
                      _option(_last, _next ? '生成授权二维码' : '连接并选择目录'),
                    ],
                    if (_error.isNotEmpty || !_next) ...[
                      const SizedBox(height: 12),
                      Text(
                        _error.isEmpty ? '请使用应用密码，勿填登录密码。' : _error,
                        style: type(13, color: _error.isEmpty ? muted : const Color(0xffffc2a7)),
                      ),
                    ],
                  ],
                ),
              ),
              if (!_next || _flow != null) ...[
                const SizedBox(width: 32),
                if (!_next)
                  _qr(_provider.guide, '扫码查看官方设置说明')
                else if (_code case final code?)
                  _qr(code.toString(), '扫码授权此电视')
                else
                  SizedBox(width: 184, child: Text('正在申请授权…', style: type(15, color: muted))),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}
