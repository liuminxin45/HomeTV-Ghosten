part of 'video_room.dart';

enum _AccountAction { history, saved, refresh }

extension _Accounts on VideoRoomState {
  Future<void> _accounts() async {
    if (!_vault.writable) return;
    final generation = _generation;
    final profile = _vault.generation;
    bool valid() => _active && generation == _generation;
    final motion = widget.library.motion && !MediaQuery.disableAnimationsOf(context);
    final selected = await showGeneralDialog<_AccountAction>(
      context: context,
      barrierColor: const Color(0x9802050c),
      transitionDuration: motion ? TvLift.leave : Duration.zero,
      transitionBuilder: (_, a, b, child) {
        if (profile != _vault.generation || !_policy) return const SizedBox.shrink();
        final entry = a.drive(CurveTween(curve: TvLift.easing));
        return FadeTransition(
          opacity: entry,
          child: ScaleTransition(scale: entry.drive(Tween(begin: .96, end: 1.0)), child: child),
        );
      },
      pageBuilder:
          (_, a, b) => _VideoAccounts(
            api: _api,
            vault: _vault,
            library: widget.library,
            valid: valid,
            expired: _shelves.values.any((v) => v.error == VideoError.signedOut),
          ),
    );
    if (selected == null || !valid() || profile != _vault.generation) return;
    if (selected == _AccountAction.refresh) {
      await _load(_shelf, refresh: true);
    } else {
      _push(_shelves[selected == _AccountAction.history ? VideoLane.history : VideoLane.saved]!);
    }
  }
}

// Avatar requests use the public image origin only, never session headers.
Widget _videoAvatar(VideoSession user, double size, {required bool online}) {
  const swatches = [
    (Color(0xff839dc7), Color(0xff354469)),
    (Color(0xffd89775), Color(0xff80495a)),
    (Color(0xff72afa4), Color(0xff325462)),
    (Color(0xffad96cd), Color(0xff52456f)),
    (Color(0xff89acc8), Color(0xff4f5f86)),
  ];
  final pair = swatches[user.uid % swatches.length];
  final monogram = DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [pair.$1, pair.$2]),
    ),
    child: Center(
      child: Text(
        user.name.characters.first,
        textScaler: TextScaler.noScaling,
        style: type(size * .45, bold: true).copyWith(fontSize: size * .45, height: 1),
      ),
    ),
  );
  return ClipOval(
    child: SizedBox.square(
      dimension: size,
      child:
          online && !user.google && BiliVideo.image(user.avatar).isNotEmpty
              ? Image.network(
                user.avatar,
                headers: BiliVideo.headers,
                cacheWidth: (size * 2).ceil(),
                fit: BoxFit.cover,
                excludeFromSemantics: true,
                errorBuilder: (_, e, s) => monogram,
                frameBuilder: (_, image, frame, synced) => frame == null ? monogram : image,
              )
              : monogram,
    ),
  );
}

class _VideoAccounts extends StatefulWidget {
  const _VideoAccounts({
    required this.api,
    required this.vault,
    required this.library,
    required this.valid,
    required this.expired,
  });
  final VideoSource api;
  final VideoVault vault;
  final LivingLibrary library;
  final bool Function() valid;
  final bool expired;
  @override
  State<_VideoAccounts> createState() => _VideoAccountsState();
}

class _VideoAccountsState extends State<_VideoAccounts> with WidgetsBindingObserver {
  final _hold = RemoteHold();
  late final _users = widget.vault.accounts;
  late final _current = widget.vault.current;
  late final _online = widget.library.networkSearch;
  late int _index = _current == null ? _users.length : _users.indexWhere((v) => v.key == _current.key);
  // The last two positions are Add and Guest. A first visit focuses Add.
  int _action = -1, _serial = 0;
  bool _busy = false, _scan = false, _remove = false, _confirm = false;
  VideoSession? _renew;
  VideoError? _error;
  VideoSession? get _target => _users.elementAtOrNull(_index);
  bool get _here => mounted && (ModalRoute.isCurrentOf(context) ?? false);
  bool get _valid => _here && widget.valid() && widget.library.networkSearch == _online;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.library.addListener(_policy);
  }

  @override
  void dispose() {
    _serial++;
    _hold.cancel();
    widget.library.removeListener(_policy);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _policy() {
    if (!_valid && _here) _exit();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _exit();
  }

  void _exit([_AccountAction? selected]) {
    _hold.cancel();
    _serial++;
    if (_here) Navigator.pop(context, selected);
  }

  void _back() {
    if (_busy || !_remove && !_scan) {
      _exit();
    } else {
      _hold.cancel();
      setState(() {
        _scan = _remove = _confirm = false;
        _renew = null;
        _error = null;
      });
    }
  }

  void _startScan([VideoSession? target]) {
    _hold.cancel();
    setState(() {
      _busy = false;
      _error = null;
      _renew = target;
      _scan = true;
    });
  }

  Future<void> _change(VideoSession? user, {bool verified = false, VideoSession? forget}) async {
    if (!_valid || _busy) return;
    final request = ++_serial;
    bool valid() => _valid && request == _serial;
    setState(() {
      _busy = true;
      _error = null;
      _remove = _confirm = _scan = false;
    });
    try {
      var next = user;
      if (!verified && user != null && forget == null) {
        next = await widget.api.verify(user);
        if (!valid()) return;
        if (next.key != user.key) throw VideoError.mismatch;
      }
      if (verified && _renew != null && user?.key != _renew!.key) throw VideoError.mismatch;
      await widget.vault.select(next, valid, remove: forget);
      if (valid()) _exit();
    } catch (e) {
      if (!valid()) return;
      final error = VideoError.of(e);
      if (error == VideoError.signedOut && !verified && user != null && forget == null) {
        _startScan(user);
        return;
      }
      setState(() {
        _busy = false;
        _error = error;
      });
    }
  }

  void _activate({bool hold = false}) {
    if (!_valid || _busy || _scan) return;
    if (_remove) {
      if (hold) return;
      if (!_confirm) return _back();
      final remove = _target!;
      unawaited(_change(remove.key == _current?.key ? null : _current, forget: remove));
      return;
    }
    if (_action >= 0) {
      if (!hold) _exit(_AccountAction.values[_action]);
      return;
    }
    final target = _target;
    final add = _index == _users.length;
    if (hold) {
      if (target != null) {
        setState(() {
          _remove = true;
          _confirm = false;
          _error = null;
        });
      }
      return;
    }
    if (!add && target == null && _current == null) return _exit();
    if (target != null && target.key == _current?.key && !widget.expired && _renew == null) return _exit();
    if (!_online && (target != null || add)) {
      setState(() => _error = VideoError.offline);
      return;
    }
    if (add || target != null && (target == _renew || target.key == _current?.key && widget.expired)) {
      _startScan(target);
      return;
    }
    unawaited(_change(target));
  }

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    final k = e.logicalKey;
    if (_cancelKeys.contains(k)) {
      _hold.cancel();
      if (e is KeyDownEvent) _back();
      return KeyEventResult.handled;
    }
    if (_busy || _scan) return KeyEventResult.handled;
    if (_hold.handle(
      e,
      target: (_index, _action, _remove, _confirm),
      onTap: _activate,
      onHold: () => _activate(hold: true),
    )) {
      return KeyEventResult.handled;
    }
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.contextMenu) {
      if (e is KeyDownEvent) {
        if (_remove) {
          _back();
        } else {
          _activate(hold: true);
        }
      }
      return KeyEventResult.handled;
    }
    final dx =
        k == LogicalKeyboardKey.arrowRight
            ? 1
            : k == LogicalKeyboardKey.arrowLeft
            ? -1
            : 0;
    if (dx == 0 && k != LogicalKeyboardKey.arrowDown && k != LogicalKeyboardKey.arrowUp) return KeyEventResult.ignored;
    setState(() {
      _error = null;
      if (_remove) {
        if (dx != 0) _confirm = dx > 0;
      } else if (dx == 0) {
        if (k == LogicalKeyboardKey.arrowUp) _action = -1;
        if (k == LogicalKeyboardKey.arrowDown && _action < 0) _action = 0;
      } else if (_action >= 0) {
        _action = (_action + dx).clamp(0, _AccountAction.values.length - 1);
      } else {
        _index = (_index + dx).clamp(0, _users.length + 1);
        _renew = null;
      }
    });
    return KeyEventResult.handled;
  }

  String _label(VideoSession entry) {
    if (_users.where((e) => e.name == entry.name).length < 2) return entry.name;
    final digits = entry.uid.toString();
    final suffix = digits.length <= 4 ? digits : digits.substring(digits.length - 4);
    return '${entry.name.characters.take(5)} · $suffix';
  }

  Widget _profile(int i) {
    final user = _users.elementAtOrNull(i);
    final add = i == _users.length;
    final label =
        add
            ? '扫码添加账号'
            : user == null
            ? '访客'
            : _label(user);
    final current = !add && _current?.key == user?.key;
    final focus = _action < 0 && i == _index;
    final color = focus ? Colors.white : const Color(0xd9ffffff);
    void choose(bool hold) {
      if (!_valid || _busy) return;
      setState(() {
        _action = -1;
        _index = i;
        _renew = null;
        _error = null;
      });
      _activate(hold: hold);
    }

    return Semantics(
      key: ValueKey(i),
      selected: current,
      button: true,
      focused: focus,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => choose(false),
        onLongPress: () => choose(true),
        child: SizedBox(
          width: 136,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TvLift(
                focused: focus,
                motion: widget.library.motion,
                scale: 1.085,
                radius: 55,
                rim: false,
                shadow: false,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(width: 2.3, color: focus ? Colors.white : Colors.transparent),
                  ),
                  child:
                      user != null
                          ? _videoAvatar(user, 82, online: _online)
                          : Container(
                            width: 82,
                            height: 82,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: add ? const Color(0x25ffffff) : const Color(0x16ffffff),
                            ),
                            child: Icon(add ? TvIcons.add_rounded : TvIcons.person_rounded, size: 37, color: color),
                          ),
                ),
              ),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 5),
                child: _caption(label, 15.6, bold: focus, color: color),
              ),
              const SizedBox(height: 5),
              SizedBox(
                height: 19,
                child:
                    current
                        ? Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(TvIcons.check_rounded, size: 14, color: Colors.white70),
                            const SizedBox(width: 3),
                            _caption('使用中', 12.8, color: Colors.white70),
                          ],
                        )
                        : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _button(String title, bool active, VoidCallback tap, {IconData? icon}) {
    final c = active ? ink : const Color(0xe6ffffff);
    return GestureDetector(
      onTap: _busy ? null : tap,
      child: TvLift(
        focused: active,
        radius: 21,
        rim: false,
        motion: widget.library.motion,
        child: TvGlass(
          radius: 21,
          tint: active ? Colors.white : const Color(0x10ffffff),
          bright: active,
          child: SizedBox(
            height: 39,
            width: 146,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon != null) ...[Icon(icon, size: 17, color: c), const SizedBox(width: 7)],
                _caption(title, 14.5, bold: active, color: c),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _chooser() {
    final length = _users.length + 2;
    final start = length <= 5 ? 0 : (_index - 2).clamp(0, length - 5);
    final message =
        _busy
            ? '正在切换账号'
            : !_online && _error == VideoError.offline
            ? '请在设置中开启联网搜索'
            : _error?.message ??
                (_action >= 0
                    ? (_current == null ? '访客' : '当前账号  ·  ${_label(_current)}')
                    : _index == _users.length
                    ? widget.vault.youtube
                        ? '用手机扫码，在 Google 页面输入电视上的代码'
                        : '用哔哩哔哩手机客户端扫码登录'
                    : _target == null
                    ? '访客记录仅保存在这台电视'
                    : _target == _current && widget.expired
                    ? '登录已过期，按确定重新扫码'
                    : '长按确定可从电视移除账号');
    final actions = [
      ('观看历史', TvIcons.history_rounded),
      (widget.vault.youtube ? '播放列表' : '我的收藏', TvIcons.bookmark_outline_rounded),
      ('刷新当前列表', TvIcons.refresh_rounded),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _caption(widget.vault.youtube ? '选择 YouTube 账号' : '选择哔哩哔哩账号', 24.5, bold: true),
        const SizedBox(height: 30),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 22,
              child: start > 0 ? const Icon(TvIcons.chevron_left_rounded, size: 20, color: Colors.white60) : null,
            ),
            for (var i = start; i < length && i < start + 5; i++) _profile(i),
            SizedBox(
              width: 22,
              child:
                  start + 5 < length
                      ? const Icon(TvIcons.chevron_right_rounded, size: 20, color: Colors.white60)
                      : null,
            ),
          ],
        ),
        const SizedBox(height: 14),
        SizedBox(height: 23, child: Center(widthFactor: 1, child: _caption(message, 14, color: Colors.white70))),
        const SizedBox(height: 23),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (i, pair) in actions.indexed) ...[
              if (i > 0) const SizedBox(width: 14),
              _button(pair.$1, _action == i, () => _exit(_AccountAction.values[i]), icon: pair.$2),
            ],
          ],
        ),
      ],
    );
  }

  Widget _confirmation() => SizedBox(
    width: 456,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _caption('移除「${_label(_target!)}」？', 22, bold: true),
        const SizedBox(height: 15),
        _caption(
          widget.vault.youtube ? '仅清除本机登录、稍后看和续看记录，保留 YouTube 上的数据。' : '仅清除本机登录和续看记录，保留哔哩哔哩上的数据。',
          14,
          color: Colors.white70,
          lines: 2,
        ),
        const SizedBox(height: 30),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _button('取消', !_confirm, _back),
            const SizedBox(width: 16),
            _button('从本机移除', _confirm, () {
              _confirm = true;
              _activate();
            }),
          ],
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (_scan) {
      return _Scan(
        api: widget.api,
        renew: _renew,
        onCancel: _back,
        onLogin: (user) => unawaited(_change(user, verified: true)),
      );
    }
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: Focus(
        autofocus: true,
        onKeyEvent: _key,
        onFocusChange: (v) {
          if (!v) _hold.cancel();
        },
        child: TvGlass(
          radius: 31,
          tint: const Color(0xe1161a22),
          padding: const EdgeInsets.symmetric(vertical: 30, horizontal: 34),
          child: _remove ? _confirmation() : _chooser(),
        ),
      ),
    );
  }
}

class _Scan extends StatefulWidget {
  const _Scan({required this.api, required this.renew, required this.onLogin, required this.onCancel});
  final VideoSession? renew;
  final ValueChanged<VideoSession> onLogin;
  final VoidCallback onCancel;
  final VideoSource api;
  @override
  State<_Scan> createState() => _ScanState();
}

class _ScanState extends State<_Scan> {
  VideoQr? _qr;
  VideoError? _error;
  int _token = 0;
  bool _transient = false;
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  void _stop() {
    _token++;
    _timer?.cancel();
    _qr?.cancel();
  }

  bool _okToCommit(int t) => mounted && t == _token && (ModalRoute.isCurrentOf(context) ?? false);
  Future<void> _start() async {
    _stop();
    final t = _token;
    setState(() {
      _qr = null;
      _error = null;
      _transient = false;
    });
    try {
      final qr = await widget.api.login();
      if (!_okToCommit(t)) {
        qr.cancel();
        return;
      }
      setState(() => _qr = qr);
      _schedule(t);
    } catch (e) {
      if (_okToCommit(t)) setState(() => _error = VideoError.of(e));
    }
  }

  void _schedule(int t) {
    _timer = Timer(
      Duration(milliseconds: _transient ? (_qr!.interval * 2).clamp(3600, 120000) : _qr!.interval),
      () => unawaited(_check(t)),
    );
  }

  Future<void> _check(int t) async {
    if (!_okToCommit(t)) return;
    final qr = _qr!;
    final previous = qr.scanned;
    try {
      final result = await widget.api.poll(qr);
      if (!mounted || !_okToCommit(t)) return;
      if (result != null) {
        _stop();
        widget.onLogin(result);
        return;
      }
      if (_transient || previous != qr.scanned) setState(() => _transient = false);
    } catch (e) {
      if (!_okToCommit(t)) return;
      if (![VideoError.offline, VideoError.proxy, VideoError.computer].contains(VideoError.of(e)) ||
          qr.age.elapsed.inSeconds >= qr.expiry) {
        setState(() => _error = qr.age.elapsed.inSeconds >= qr.expiry ? VideoError.expired : VideoError.of(e));
        return;
      }
      if (!_transient) setState(() => _transient = true);
    }
    _schedule(t);
  }

  @override
  Widget build(BuildContext context) {
    final qr = _qr;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, e) {
          if (_cancelKeys.contains(e.logicalKey)) {
            if (e is KeyDownEvent) {
              _stop();
              widget.onCancel();
            }
            return KeyEventResult.handled;
          }
          if (_ok.contains(e.logicalKey)) {
            if (e is KeyDownEvent && _error != null) unawaited(_start());
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: TvGlass(
          tint: const Color(0xff1b1c21),
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: 350,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _caption(
                  widget.renew == null
                      ? widget.api.service == 'youtube'
                          ? '登录 YouTube'
                          : '登录哔哩哔哩'
                      : '重新登录 ${widget.renew!.name}',
                  22,
                  bold: true,
                ),
                const SizedBox(height: 18),
                if (qr != null && _error == null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: QrImageView(
                      data: qr.url,
                      size: qr.code.isEmpty ? 230 : 174,
                      padding: const EdgeInsets.all(16),
                      backgroundColor: Colors.white,
                    ),
                  )
                else if (_error == null)
                  const SizedBox.square(dimension: 28, child: CircularProgressIndicator(strokeWidth: 2)),
                if (qr != null && _error == null && qr.code.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  _caption(qr.code, 23, bold: true),
                  _caption(qr.url, 14, color: Colors.white70),
                ],
                const SizedBox(height: 16),
                Text(
                  _error?.message ??
                      (_transient
                          ? '连接中，保留本次扫码'
                          : qr == null
                          ? '正在获取二维码'
                          : qr.code.isNotEmpty
                          ? '扫码或打开上方网址，输入代码并授权'
                          : qr.scanned
                          ? '请在手机上确认登录'
                          : '请用哔哩哔哩手机客户端扫码'),
                  style: type(16),
                  textAlign: TextAlign.center,
                ),
                if (_error != null) TextButton(onPressed: _start, child: const Text('重新获取二维码')),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
