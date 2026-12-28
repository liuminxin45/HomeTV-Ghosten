part of 'music_room.dart';

String _clock(int seconds) => '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';

class _MusicQuery extends StatefulWidget {
  const _MusicQuery({required this.initial});
  final String initial;
  @override
  State<_MusicQuery> createState() => _MusicQueryState();
}

class _MusicQueryState extends State<_MusicQuery> {
  late final _text = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);
  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Dialog(
    backgroundColor: Colors.transparent,
    elevation: 0,
    child: _Pane(
      modal: true,
      child: SizedBox(
        width: 440,
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: TextField(
            controller: _text,
            autofocus: true,
            maxLength: 80,
            style: _musicType(21),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              counterText: '',
              hintText: '歌曲、专辑、歌单或歌手',
              hintStyle: _musicType(17, color: _soft),
              prefixIcon: const Center(widthFactor: 1, child: _Symbol(_Mark.search)),
              border: InputBorder.none,
            ),
            onSubmitted: (s) => Navigator.pop(context, s),
          ),
        ),
      ),
    ),
  );
}

extension _RoomView on MusicRoomState {
  Widget _avatar(MusicAccount? a, double size, {bool add = false, IconData? icon}) {
    final color = a == null ? 0 : a.id % 4;
    const palettes = [
      [Color(0xff89badf), Color(0xff304d80)],
      [Color(0xffffbe94), Color(0xffd54a67)],
      [Color(0xff80dccf), Color(0xff126482)],
      [Color(0xffbcadff), Color(0xff7957b9)],
    ];
    final fallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: add ? const [Color(0x3dffffff), Color(0x14ffffff)] : palettes[color],
        ),
      ),
      child: Center(
        child:
            a == null
                ? (icon == null
                    ? _Symbol(add ? _Mark.plus : _Mark.note, size: size * .45)
                    : Icon(icon, size: size * .45, color: Colors.white))
                : _label(a.name.characters.first, size * .414, bold: true),
      ),
    );
    return SizedBox.square(
      dimension: size,
      child: ClipOval(
        child:
            a?.avatar == null
                ? fallback
                : Image.network(
                  a!.avatar!,
                  cacheWidth: 184,
                  fit: BoxFit.cover,
                  frameBuilder: (_, child, frame, _) => frame == null ? fallback : child,
                  errorBuilder: (_, _, _) => fallback,
                ),
      ),
    );
  }

  String _cardTitle(MusicShelf p) => p.id == 'local' && _locals.isNotEmpty ? _locals.first.title : p.title;
  String _songTitle(MusicSong s) => s.local?.title ?? (s.album.isEmpty ? s.title : s.album);
  Widget _cover(
    String title,
    String? image,
    double size, {
    String id = '',
    bool focus = false,
    double radius = 9.8,
    bool interactive = false,
  }) {
    final fallback = _PrintArt(title, id);
    final large = size > 220 && _page != _Page.queue;
    final resource = _coverResource(image, large: large);
    final preview =
        resource == image
            ? fallback
            : Image.network(
              image!,
              fit: BoxFit.cover,
              cacheWidth: 480,
              frameBuilder: (_, child, frame, _) => frame == null ? fallback : child,
              errorBuilder: (_, _, _) => fallback,
            );
    // Keep the existing shelf image during the flight. No extra request for
    // off-screen thumbnails when opening a song directly or via voice.
    final placeholder = large && _opening != null && _page == _Page.album ? preview : fallback;
    final art =
        resource == null
            ? fallback
            : Image.network(
              resource,
              fit: BoxFit.cover,
              cacheWidth: large ? 720 : 480,
              frameBuilder:
                  (_, child, frame, sync) =>
                      frame == null
                          ? placeholder
                          : sync || !_motion
                          ? child
                          : TweenAnimationBuilder<double>(
                            duration: _ease(195),
                            tween: Tween(begin: 0, end: 1),
                            builder:
                                (_, v, _) =>
                                    v == 1
                                        ? child
                                        : Stack(
                                          fit: StackFit.expand,
                                          children: [placeholder, Opacity(opacity: v, child: child)],
                                        ),
                          ),
              errorBuilder: (_, _, _) => preview,
            );
    final border = BorderRadius.circular(radius);
    final decorated = RepaintBoundary(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: border,
          boxShadow:
              size < 70
                  ? null
                  : [
                    BoxShadow(
                      color: Color(size > 220 ? 0x58000000 : 0x37000000),
                      blurRadius: size > 220 ? 29 : 12,
                      spreadRadius: size > 220 ? -6 : -3,
                      offset: Offset(0, size > 220 ? 15 : 7),
                    ),
                  ],
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: border,
          border: Border.all(color: const Color(0x21ffffff), width: .55),
        ),
        child: ClipRRect(borderRadius: border, child: art),
      ),
    );
    if (!interactive) return decorated;
    return TvLift(
      focused: focus,
      pressed: focus && _pressed,
      motion: _motion,
      radius: radius,
      scale: 1.06,
      child: decorated,
    );
  }

  Widget _songArt(MusicSong s, double size, {bool focus = false}) =>
      _cover(_songTitle(s), s.cover, size, focus: focus, radius: size < 70 ? 4.6 : size * .054, interactive: focus);

  Widget _sidebar() {
    final a = _accounts.current, track = _deck.current;
    final active = _sheet == _Sheet.none && _rail;
    final item = _nav;
    double start(int i) => switch (i) {
      0 => 15,
      5 => 415,
      _ => 78 + (i - 1) * 43.0,
    };
    return _Pane(
      radius: 30,
      child: Stack(
        children: [
          if (active)
            AnimatedPositioned(
              duration: _ease(173),
              curve: _settle,
              top: start(item),
              left: 10,
              right: 10,
              height:
                  item == 0
                      ? 48
                      : item == 5
                      ? 61
                      : 40,
              child: AnimatedScale(
                duration: _ease(_pressed ? 72 : 158),
                scale: _pressed && _motion ? .959 : 1,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xffffffff), Color(0xffe8e9ec)],
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    ),
                    borderRadius: BorderRadius.circular(27),
                    boxShadow: const [BoxShadow(color: Color(0x30000000), offset: Offset(0, 4), blurRadius: 13)],
                  ),
                ),
              ),
            ),
          Positioned(
            top: start(0),
            left: 20,
            right: 19,
            height: 48,
            child: Row(
              children: [
                _avatar(a, 31),
                const SizedBox(width: 10),
                Expanded(
                  child: _label(a?.name ?? '连接网易云', 15.5, bold: true, color: active && item == 0 ? _ink : Colors.white),
                ),
                _Symbol(_Mark.chevron, size: 15, color: active && item == 0 ? _ink : _soft),
              ],
            ),
          ),
          for (final (i, mark) in const [_Mark.search, _Mark.home, _Mark.grid, _Mark.library].indexed)
            Positioned(
              left: 24,
              right: 14,
              height: 40,
              top: start(i + 1),
              child: Builder(
                builder: (_) {
                  final current = active && item == i + 1;
                  final c = current ? _ink : Colors.white;
                  return Row(
                    children: [
                      _Symbol(mark, size: 20, color: c),
                      const SizedBox(width: 13),
                      _label(_sections[i + 1], 16.3, bold: current, color: c),
                    ],
                  );
                },
              ),
            ),
          if (track != null) ...[
            const Positioned(top: 262, left: 24, right: 24, child: Divider(color: _glass, height: 1)),
            Positioned(
              top: start(5),
              left: 19,
              right: 21,
              height: 61,
              child: Row(
                children: [
                  _songArt(track, 37),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _label(track.title, 14.6, bold: true, color: active && item == 5 ? _ink : Colors.white),
                        const SizedBox(height: 3),
                        _label(
                          _deck.playing
                              ? '播放中'
                              : _deck.waiting
                              ? '正在连接'
                              : '继续收听',
                          12.8,
                          color: active && item == 5 ? Colors.black54 : _soft,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 5),
                  _Symbol(
                    _deck.playing ? _Mark.wave : _Mark.play,
                    size: 16,
                    color: active && item == 5 ? _ink : Colors.white,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _browser(List<_ShelfRow> rows) {
    final expanded = widget.active && _rail;
    final offset = expanded || !widget.active ? 246.0 : 40.0;
    final count = offset > 100 ? 4 : 5;
    final notice =
        _directoryError?.message ??
        (_loadingDirectory
            ? '正在同步…'
            : _dir.partial || _section == 1 && _searchPartial
            ? '部分内容暂不可用'
            : null);
    return Stack(
      children: [
        AnimatedPositioned(
          duration: _ease(225),
          curve: _settle,
          left: offset,
          top: 27,
          right: 40,
          height: 44,
          child: Row(
            children: [
              _label(_sections[_section], 29.5, bold: true),
              const SizedBox(width: 18),
              if (notice != null) Expanded(child: _label(notice, 14, color: _soft)) else const Spacer(),
              if (!expanded && widget.active) _avatar(_accounts.current, 32),
            ],
          ),
        ),
        Positioned.fill(
          top: 78,
          child: ClipRect(
            child: Stack(
              children: [
                for (int i = _row; i < math.min(_row + 2, rows.length); i++)
                  ..._cardRow(rows[i], i, offset, 12.0 + 262 * (i - _row), count),
              ],
            ),
          ),
        ),
        if (widget.active)
          AnimatedPositioned(
            duration: _ease(215),
            curve: _settle,
            top: 23,
            bottom: 23,
            width: 192,
            left: expanded ? 20 : -225,
            child: IgnorePointer(ignoring: !expanded, child: ExcludeSemantics(excluding: !expanded, child: _sidebar())),
          ),
      ],
    );
  }

  List<Widget> _cardRow(_ShelfRow row, int i, double left, double top, int count) {
    final current = i == _row;
    final first = current ? (_col - count + 1).clamp(0, row.cards.length - 1) : 0;
    return [
      AnimatedPositioned(
        duration: _ease(232),
        curve: _settle,
        left: left,
        top: top,
        key: ValueKey(('row', _section, row.title)),
        child: _label(row.title, 20.2, bold: true),
      ),
      for (int j = first; j < math.min(row.cards.length, first + count + 1); j++)
        AnimatedPositioned(
          key: ValueKey(('music', _section, row.title, row.cards[j].id, j)),
          duration: _ease(218),
          curve: _settle,
          top: top + 38,
          left: left + 180 * (j - first),
          width: 160,
          height: 218,
          child: _card(row.cards[j], current && j == _col && !_rail && _sheet == _Sheet.none && widget.active),
        ),
    ];
  }

  Widget _card(MusicShelf card, bool focus) {
    final sub = switch (card.id) {
      'daily' || 'fm' || 'likes' => '',
      _ => card.subtitle,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _cover(_cardTitle(card), card.cover, 160, id: card.id, focus: focus, interactive: true),
        const SizedBox(height: 11),
        AnimatedSlide(
          duration: _ease(165),
          curve: _settle,
          offset: focus && _motion ? const Offset(0, .15) : Offset.zero,
          child: _label(card.title, 15.4, bold: focus, color: focus ? Colors.white : const Color(0xf0ffffff)),
        ),
        if (sub.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 3), child: _label(sub, 13.1, color: _dim)),
      ],
    );
  }

  Widget _details() {
    final p = _album!, songs = _songs;
    final first = math.max(0, math.min(_line - 2, songs.length + (_hasMore ? 1 : 0) - 7));
    final info =
        p.id == 'likes'
            ? ''
            : p.id == 'query'
            ? '返回查看专辑、歌手与歌单'
            : p.subtitle;
    final visible = _sheet == _Sheet.none && _line < 0;
    return Stack(
      children: [
        Positioned(
          left: 25,
          width: 329,
          top: 348,
          bottom: 38,
          child: Column(
            children: [
              _label(p.title, 22.5, bold: true, lines: 2, align: TextAlign.center),
              if (info.isNotEmpty) ...[
                const SizedBox(height: 5),
                _label(info, 14.8, color: _soft, align: TextAlign.center),
              ],
              const Spacer(),
              if (songs.isNotEmpty)
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: songs.length == 1 ? 183 : 128,
                      child: _pill('播放', visible && _button == 0, icon: _Mark.play, pressed: _pressed, motion: _motion),
                    ),
                    if (songs.length > 1) ...[
                      const SizedBox(width: 11),
                      SizedBox(
                        width: 144,
                        child: _pill(
                          '随机播放',
                          visible && _button == 1,
                          icon: _Mark.shuffle,
                          pressed: _pressed,
                          motion: _motion,
                        ),
                      ),
                    ],
                  ],
                )
              else if (!_loading)
                _pill(
                  _error == null && p.id == 'query' ? '重新搜索' : '重试',
                  visible,
                  icon: _Mark.refresh,
                  pressed: _pressed,
                  motion: _motion,
                ),
            ],
          ),
        ),
        Positioned(
          left: 384,
          top: 39,
          right: 37,
          bottom: 25,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 12, right: 12),
                child: Row(
                  children: [
                    _label('歌曲', 20.2, bold: true),
                    const Spacer(),
                    if (_error != null && songs.isNotEmpty)
                      _label('部分内容未加载', 13.8, color: _soft)
                    else if (_loading)
                      _label('正在载入…', 13.8, color: _soft),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              if (songs.isEmpty)
                Expanded(
                  child: Center(
                    child: _label(_loading ? '正在检查可播放的歌曲…' : _error?.message ?? '没有可播放的歌曲', 16, color: _soft),
                  ),
                )
              else
                Expanded(
                  child: ClipRect(
                    child: Stack(
                      children: [
                        if (_line >= 0 && _line < songs.length && _sheet == _Sheet.none)
                          AnimatedPositioned(
                            duration: _ease(145),
                            curve: _settle,
                            top: (_line - first) * 61.0 + 2,
                            height: 57,
                            left: 0,
                            right: 0,
                            child: AnimatedScale(
                              scale: _pressed && _motion ? .978 : 1,
                              duration: _ease(_pressed ? 72 : 152),
                              child: DecoratedBox(
                                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(13)),
                              ),
                            ),
                          ),
                        for (int i = first; i < math.min(first + 7, songs.length + (_hasMore ? 1 : 0)); i++)
                          AnimatedPositioned(
                            key: ValueKey(('track', i)),
                            duration: _ease(195),
                            curve: _settle,
                            top: 61.0 * (i - first),
                            height: 61,
                            left: 0,
                            right: 0,
                            child:
                                i == songs.length
                                    ? Center(
                                      child: _pill(
                                        _loading ? '正在载入…' : _error?.message ?? '载入更多',
                                        _line == i,
                                        motion: _motion,
                                      ),
                                    )
                                    : _trackRow(songs[i], i),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _trackRow(MusicSong song, int i) {
    final focus = _line == i && _sheet == _Sheet.none,
        c = focus ? _ink : Colors.white,
        muted = focus ? Colors.black54 : _soft;
    return DecoratedBox(
      decoration: BoxDecoration(
        border:
            i == 0 || focus || _line == i - 1
                ? null
                : const Border(top: BorderSide(width: .55, color: Color(0x20ffffff))),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            SizedBox(
              width: 30,
              child:
                  _deck.current?.key == song.key
                      ? Align(alignment: Alignment.centerLeft, child: _Symbol(_Mark.wave, size: 17, color: c))
                      : _label('${i + 1}', 13.2, color: muted),
            ),
            _songArt(song, 42),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _label(song.title, 15.8, bold: focus, color: c),
                  if (song.artist.isNotEmpty) ...[const SizedBox(height: 2.5), _label(song.artist, 13.1, color: muted)],
                ],
              ),
            ),
            if (_hearts.contains(song.id))
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 14),
                child: _Symbol(_Mark.liked, size: 13.6, color: _rose),
              ),
            if (song.ms > 0) _label(_clock(song.seconds), 13.1, color: muted),
          ],
        ),
      ),
    );
  }

  Widget _overlay() {
    final accounts = _accounts.accounts;
    final entries = accounts.length + 3;
    final start = (_user - 2).clamp(0, math.max<int>(0, entries - 5));
    final a = _actionSong;
    final qr = _pair;
    final children = <Widget>[];
    switch (_sheet) {
      case _Sheet.users:
        children.addAll([
          _label('选择音乐账号', 25, bold: true),
          const SizedBox(height: 31),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (start > 0) const RotatedBox(quarterTurns: 2, child: _Symbol(_Mark.chevron, color: _soft)),
              for (int i = start; i < math.min(start + 5, entries); i++) _profile(accounts.elementAtOrNull(i), i),
              if (start + 5 < entries) const _Symbol(_Mark.chevron, color: _soft),
            ],
          ),
          const SizedBox(height: 24),
          _label(
            _accountHint ??
                _authError?.message ??
                (_switching
                    ? '正在验证账号…'
                    : _user < accounts.length
                    ? '长按确定可从电视移除账号'
                    : _user == accounts.length + 1
                    ? '用手机相机扫码，遥控电视上的登录页'
                    : _user == accounts.length + 2
                    ? '打开独立应用，用网易云音乐扫码。账号单独管理'
                    : '确定用手机号登录，长按确定扫码'),
            14,
            color: _soft,
          ),
        ]);
      case _Sheet.qr:
        children.addAll([
          _label(_target == null ? (_phone ? '手机号登录' : '连接网易云音乐') : '重新登录 ${_target!.name}', 24, bold: true),
          const SizedBox(height: 18),
          SizedBox(
            height: _authError == null ? 215 : 136,
            child: Center(
              child:
                  !_scanned && _authError == null && qr?.qrUrl != null
                      ? RepaintBoundary(
                        child: ExcludeSemantics(
                          child: QrImageView(
                            data: qr!.qrUrl!,
                            size: 215,
                            padding: const EdgeInsets.all(20),
                            backgroundColor: Colors.white,
                            errorCorrectionLevel: QrErrorCorrectLevel.M,
                          ),
                        ),
                      )
                      : _Symbol(
                        _scanned
                            ? _Mark.confirmed
                            : _phone
                            ? _Mark.addUser
                            : _Mark.scan,
                        size: 75,
                        color: _soft,
                      ),
            ),
          ),
          const SizedBox(height: 18),
          _label(
            _authError == MusicFault.expired
                ? (_phone ? '登录已超时，请重新打开' : '二维码已过期')
                : _authError?.message ??
                    (_switching
                        ? '正在登录…'
                        : _retries > 0
                        ? ((qr?.confirmed ?? false) ? '正在重新核验账号…' : '正在重新连接…')
                        : (qr?.confirmed ?? false)
                        ? '正在核验账号…'
                        : _scanned
                        ? '请在手机上确认'
                        : (qr?.formReady ?? false)
                        ? (_phone ? '请在网易云页面完成登录' : '请用网易云音乐 App 扫码')
                        : '正在连接网易云音乐…'),
            16,
            color: _soft,
          ),
          if (_authError != null) ...[
            const SizedBox(height: 15),
            _pill(
              _authStopped
                  ? '返回'
                  : _authError!.reopen
                  ? '重新打开'
                  : qr == null
                  ? (_phone ? '重新打开' : '刷新二维码')
                  : '继续登录',
              true,
              motion: _motion,
              pressed: _pressed,
              icon: _authStopped ? null : _Mark.refresh,
            ),
          ],
        ]);
      case _Sheet.forget:
        children.addAll([
          _label('移除 ${_target?.name}？', 22, bold: true),
          const SizedBox(height: 12),
          _label('只从这台电视移除，云端歌单不受影响', 15, color: _soft),
          const SizedBox(height: 24),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _pill('取消', _option == 0, motion: _motion),
              const SizedBox(width: 14),
              _pill('移除', _option == 1, motion: _motion),
            ],
          ),
        ]);
      case _Sheet.actions:
        children.addAll([
          _label(a?.title ?? _actionList!.title, 21, bold: true),
          const SizedBox(height: 19),
          for (final (i, action) in _actions.indexed)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: SizedBox(width: 246, child: _pill(action, i == _option, pressed: _pressed, motion: _motion)),
            ),
        ]);
      case _Sheet.info:
        if (a != null) {
          children.addAll([
            _songArt(a, 164),
            const SizedBox(height: 18),
            _label(a.title, 24, bold: true),
            if (a.artist.isNotEmpty || a.seconds > 0)
              _label(
                [if (a.artist.isNotEmpty) a.artist, if (a.seconds > 0) _clock(a.seconds)].join('  ·  '),
                16,
                color: _soft,
              ),
            if (a.album.trim().isNotEmpty && a.album.trim() != a.title.trim()) ...[
              const SizedBox(height: 5),
              _label(a.album, 15, color: _dim),
            ],
            const SizedBox(height: 18),
            _pill('完成', true, pressed: _pressed, motion: _motion),
          ]);
        }
      case _Sheet.none:
        break;
    }

    return TweenAnimationBuilder<double>(
      key: const ValueKey('music-overlay'),
      tween: Tween(begin: _motion ? 0 : 1, end: 1),
      duration: _ease(185),
      curve: _settle,
      builder:
          (_, v, child) => ColoredBox(
            color: Color.fromRGBO(6, 5, 10, .6 * v),
            child: Center(child: Transform.scale(scale: .93 + .07 * v, child: child)),
          ),
      child: _Pane(
        modal: true,
        radius: 32,
        child: Container(
          constraints: BoxConstraints(maxWidth: _sheet == _Sheet.users ? 861 : 496, maxHeight: 493),
          padding: const EdgeInsets.symmetric(horizontal: 34, vertical: 29),
          child: Column(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    );
  }

  Widget _profile(MusicAccount? a, int i) {
    final focus = _user == i;
    final offset = i - _accounts.accounts.length;
    final extraIcon = switch (offset) {
      1 => TvIcons.qr_code_rounded,
      2 => TvIcons.tv_rounded,
      _ => null,
    };
    final selected = a != null && a == _accounts.current;
    return SizedBox(
      width: 139,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TvLift(
            focused: focus,
            pressed: _pressed && focus,
            scale: 1.08,
            radius: 55,
            rim: false,
            shadow: false,
            motion: _motion,
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: focus ? Colors.white : Colors.transparent, width: 2.2),
              ),
              child: _avatar(a, 84, add: a == null, icon: extraIcon),
            ),
          ),
          const SizedBox(height: 16),
          _label(
            a?.name ??
                switch (offset) {
                  1 => '手机触控',
                  2 => '网易云 TV 版',
                  _ => '添加账号',
                },
            15.7,
            bold: focus,
            color: focus ? Colors.white : _soft,
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 18,
            child:
                selected
                    ? Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const _Symbol(_Mark.check, size: 13, color: _soft),
                        const SizedBox(width: 3),
                        _label('使用中', 12.5, color: _soft),
                      ],
                    )
                    : null,
          ),
        ],
      ),
    );
  }
}
