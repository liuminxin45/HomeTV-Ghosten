part of 'video_room.dart';

String videoTime(int sec) {
  if (sec <= 0) return '';
  final mm = (sec ~/ 60 % 60).toString().padLeft(2, '0');
  final ss = (sec % 60).toString().padLeft(2, '0');
  return sec >= 3600 ? '${sec ~/ 3600}:$mm:$ss' : '$mm:$ss';
}

String _age(int date, {int? now}) {
  if (date <= 0) return '';
  final days =
      (now == null ? DateTime.now() : DateTime.fromMillisecondsSinceEpoch(now * 1000))
          .difference(DateTime.fromMillisecondsSinceEpoch(date * 1000))
          .inDays;
  return days <= 0
      ? '今天'
      : days < 30
      ? '$days 天前'
      : days < 365
      ? '${days ~/ 30} 个月前'
      : '${days ~/ 365} 年前';
}

String _views(int n) =>
    n <= 0
        ? ''
        : n < 10000
        ? '$n 次播放'
        : '${(n / 10000).toStringAsFixed(1)} 万次播放';
String _line(List<String> parts) => parts.where((e) => e.isNotEmpty).join('  ·  ');

class _TubeScope extends InheritedWidget {
  const _TubeScope({required this.api, required super.child});
  final YouTubeVideo? api;
  @override
  bool updateShouldNotify(_TubeScope old) => api != old.api;
}

Widget videoArt(String path, {int pixels = 360, bool avatar = false}) {
  final fallback = ColoredBox(
    color: const Color(0xff222932),
    child: Center(
      child: Icon(
        avatar ? TvIcons.person_rounded : TvIcons.subscriptions_outlined,
        size: avatar ? 18 : 30,
        color: Colors.white38,
      ),
    ),
  );
  if (path.isEmpty) return fallback;
  final local = AiShorts.asset(path);
  if (local != null) {
    return Image.asset(
      local,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.low,
      excludeFromSemantics: true,
      errorBuilder: (_, e, s) => fallback,
    );
  }
  if (YouTubeVideo.image(path).isNotEmpty) {
    return Builder(
      builder: (context) {
        final api = context.dependOnInheritedWidgetOfExactType<_TubeScope>()?.api;
        if (api == null) return fallback;
        return FutureBuilder<Uint8List>(
          key: ValueKey((api, path)),
          future: api.artwork(path),
          builder:
              (context, state) =>
                  state.data == null
                      ? fallback
                      : Image.memory(
                        state.data!,
                        cacheWidth: pixels,
                        fit: BoxFit.cover,
                        filterQuality: FilterQuality.low,
                        excludeFromSemantics: true,
                        errorBuilder: (_, e, s) => fallback,
                      ),
        );
      },
    );
  }
  final portrait = HongGuoVideo.image(path).isNotEmpty;
  if (!portrait && BiliVideo.image(path).isEmpty) return fallback;
  final art = Image.network(
    path,
    headers: portrait ? HongGuoVideo.headers : BiliVideo.headers,
    fit: BoxFit.cover,
    cacheWidth: portrait ? (pixels > 900 ? 540 : 160) : pixels,
    excludeFromSemantics: true,
    filterQuality: FilterQuality.low,
    errorBuilder: (_, e, s) => fallback,
  );
  if (!portrait || pixels < 900) return art;
  return ColoredBox(
    color: const Color(0xff10121a),
    child: Stack(
      fit: StackFit.expand,
      children: [
        Opacity(
          opacity: .26,
          child: ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18), child: art),
        ),
        Center(child: AspectRatio(aspectRatio: .72, child: art)),
      ],
    ),
  );
}

Widget _caption(String s, double size, {bool bold = false, Color color = Colors.white, int lines = 1}) => Text(
  s,
  maxLines: lines,
  overflow: TextOverflow.ellipsis,
  style: type(size, color: color, bold: bold).copyWith(fontSize: size, height: 1.19),
);

class VideoTile extends StatefulWidget {
  const VideoTile({super.key, required this.post, required this.focused, this.mark, this.onTap, this.compact = false});
  final VideoPost post;
  final bool focused, compact;
  final VideoMark? mark;
  final VoidCallback? onTap;
  @override
  State<VideoTile> createState() => _VideoTileState();
}

class _VideoTileState extends State<VideoTile> {
  Widget? _content;
  @override
  void didUpdateWidget(VideoTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.post != oldWidget.post ||
        widget.mark != oldWidget.mark ||
        widget.compact != oldWidget.compact ||
        widget.focused != oldWidget.focused) {
      _content = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    // A horizontal move must not rebind artwork and measure text on all 15 tiles.
    // The callback can change when the keyed tile moves to another grid position.
    return GestureDetector(onTap: widget.onTap, child: _content ??= RepaintBoundary(child: _card()));
  }

  Widget _card() {
    final post = widget.post, mark = widget.mark;
    final compact = widget.compact, focused = widget.focused;
    final time = videoTime(post.seconds);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TvLift(
          focused: focused,
          radius: 9,
          scale: 1.065,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(9),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  RepaintBoundary(child: videoArt(post.cover)),
                  if (time.isNotEmpty)
                    Positioned(
                      bottom: 6,
                      right: 6,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: .74),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                          child: _caption(time, 10, bold: true),
                        ),
                      ),
                    ),
                  if (mark != null)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        minHeight: 3,
                        value: mark.fraction,
                        backgroundColor: Colors.white38,
                        color: Colors.white,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        SizedBox(height: compact ? 5 : 9),
        _caption(post.title, compact ? 12 : 14, bold: true),
        if (!compact) ...[
          const SizedBox(height: 4),
          _caption(
            _line([
              if (post.collection == 'channel')
                '频道'
              else if (post.collection == 'playlist')
                '播放列表'
              else
                post.author.name,
              if (mark != null && !mark.finished) '看到 ${videoTime(mark.position)}' else _age(post.published),
            ]),
            12.5,
            color: const Color(0xffb9bec7),
          ),
        ],
      ],
    );
  }
}

extension _Design on VideoRoomState {
  Widget _button(IconData icon, bool focused, {String label = '', VoidCallback? tap, bool leading = false}) {
    final color = focused ? ink : Colors.white;
    return GestureDetector(
      onTap: tap,
      child: TvLift(
        focused: focused,
        radius: 21,
        scale: 1.045,
        rim: false,
        child: TvGlass(
          radius: 22,
          bright: focused,
          tint: focused ? Colors.white : const Color(0x762a2d34),
          child: Container(
            height: 36,
            width: label.isEmpty ? 36 : null,
            alignment: leading ? Alignment.centerLeft : Alignment.center,
            padding: EdgeInsets.symmetric(horizontal: label.isEmpty ? 8 : 14),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, key: leading ? const ValueKey('video-platform-arrow') : null, color: color, size: 20),
                if (label.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Flexible(child: _caption(label, 14.5, bold: true, color: color)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _bar() {
    final here = _active && _zone == _Zone.tabs;
    if (_stack.isNotEmpty) {
      final title = switch (_lane) {
        VideoLane.search => '搜索  ·  ${_shelf.query}',
        VideoLane.creator => _shelf.author?.name ?? '创作者',
        VideoLane.related => youtube ? _shelf.post?.title ?? '播放列表' : '相关推荐  ·  ${_shelf.post?.title}',
        _ => _laneName(_lane),
      };
      return Row(
        children: [
          if (_shelf.author case final creator?) ...[
            ClipOval(child: SizedBox.square(dimension: 38, child: videoArt(creator.avatar, avatar: true, pixels: 100))),
            const SizedBox(width: 12),
          ],
          Expanded(child: _caption(title, 24, bold: true)),
        ],
      );
    }
    return Stack(
      alignment: Alignment.center,
      children: [
        if (!_drama)
          Align(
            alignment: Alignment.centerLeft,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _button(TvIcons.search_rounded, _active && _zone == _Zone.search, tap: _searchPlatform),
                const SizedBox(width: 12),
                SizedBox(
                  width: 132,
                  child: _button(
                    TvIcons.keyboard_arrow_down_rounded,
                    _active && _zone == _Zone.source,
                    label: _platform,
                    leading: true,
                    tap: () => unawaited(_guard(_choosePlatform)),
                  ),
                ),
              ],
            ),
          ),
        TvGlass(
          radius: 25,
          tint: const Color(0x9d1b1d24),
          padding: const EdgeInsets.all(4),
          child: SizedBox(
            width: _tabs.length * 76.0,
            height: 33,
            child: Stack(
              children: [
                TvTween(
                  value: _tab.toDouble(),
                  duration: const Duration(milliseconds: 170),
                  builder: (_, v, c) => Positioned(left: v * 76, top: 0, width: 76, height: 33, child: c!),
                  child: TvGlass(
                    tint: here ? Colors.white : const Color(0x38ffffff),
                    bright: here,
                    radius: 20,
                    child: const SizedBox.expand(),
                  ),
                ),
                Row(
                  children: [
                    for (final (i, l) in _tabs.indexed)
                      Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _changeTab(i),
                          child: Center(
                            child: _caption(
                              _laneName(l),
                              14.5,
                              bold: i == _tab,
                              color: here && i == _tab ? ink : Colors.white,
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
        if (_short || _drama)
          Align(
            alignment: Alignment.centerRight,
            child: SizedBox(
              width: 116,
              child: _button(
                _drama ? TvIcons.search_rounded : TvIcons.subscriptions_outlined,
                _active && _zone == _Zone.account,
                label: _drama ? '本地搜索' : '我的收藏',
                tap: _drama ? _dramaSearch : () => _push(_shelves[VideoLane.saved]!),
              ),
            ),
          )
        else
          Align(
            alignment: Alignment.centerRight,
            child: GestureDetector(
              onTap: () => unawaited(_guard(_openAccount)),
              child: TvLift(
                focused: _active && _zone == _Zone.account,
                radius: 24,
                rim: false,
                child: TvGlass(
                  tint: _zone == _Zone.account ? Colors.white : const Color(0x8025272e),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_vault.current case final user?)
                          _videoAvatar(user, 18, online: _network)
                        else
                          Icon(
                            TvIcons.account_circle_rounded,
                            size: 18,
                            color: _zone == _Zone.account ? ink : Colors.white,
                          ),
                        const SizedBox(width: 7),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 126),
                          child: _caption(
                            _vault.current?.name ?? '账号',
                            14,
                            bold: true,
                            color: _zone == _Zone.account ? ink : Colors.white,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          TvIcons.keyboard_arrow_down_rounded,
                          size: 16,
                          color: _zone == _Zone.account ? ink : Colors.white,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _channels() {
    final start = (_author - 6).clamp(0, 100000);
    return Row(
      children: [
        for (final (i, author) in _authors.indexed.skip(start).take(9))
          SizedBox(
            width: 97,
            child: Column(
              children: [
                TvLift(
                  focused: _active && _zone == _Zone.authors && i == _author,
                  radius: 40,
                  child: ClipOval(
                    child: SizedBox.square(dimension: 57, child: videoArt(author.avatar, avatar: true, pixels: 124)),
                  ),
                ),
                const SizedBox(height: 7),
                _caption(author.name, 12.5, bold: i == _author),
              ],
            ),
          ),
      ],
    );
  }

  Widget _board() {
    final current = _post;
    final idle = !_active && !_started;
    return Stack(
      fit: StackFit.expand,
      children: [
        const _StageWall(),
        if (!idle && _zone == _Zone.authors && _authors.isNotEmpty) ...[
          Positioned(left: 40, right: 40, top: 92, height: 96, child: _channels()),
          if (current != null)
            Positioned(
              left: 40,
              right: 40,
              top: 212,
              bottom: 36,
              child: Row(
                children: [
                  AspectRatio(
                    aspectRatio: 16 / 9,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: videoArt(current.cover, pixels: 1024),
                    ),
                  ),
                  const SizedBox(width: 24),
                  Expanded(child: _caption(current.title, 22, bold: true, lines: 4)),
                ],
              ),
            ),
        ] else if (!idle && current != null) ...[
          _VideoRail(
            items: _shelf.items,
            index: _shelf.index,
            vault: _vault,
            focused: _active && !_top,
            tap: _activateCard,
            hold: (i) {
              _shelf.index = i;
              _zone = _Zone.grid;
              _tap(hold: true);
            },
          ),
          Positioned.fromRect(
            rect: _window,
            child: GestureDetector(
              onTap: () => _activateCard(_shelf.index),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(15),
                child: RepaintBoundary(child: videoArt(current.cover, pixels: _shelf.index == 0 ? 1600 : 1024)),
              ),
            ),
          ),
          _StageCaption(current, vault: _vault, now: widget.shortClock, hint: _tubeStart != null ? '正在准备' : ''),
        ] else if (!idle)
          Center(child: _empty())
        else
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(TvIcons.subscriptions_outlined, size: 48, color: Colors.white60),
                const SizedBox(height: 14),
                _caption(_platform, 24, bold: true),
                const SizedBox(height: 8),
                _caption('向右浏览视频', 15, color: muted),
              ],
            ),
          ),
        Positioned(left: 40, right: 40, top: 22, height: 42, child: _bar()),
        if (_tubeStart?.full ?? false)
          Positioned.fill(
            key: const ValueKey('video-full-preparing'),
            child: AbsorbPointer(
              child: ColoredBox(
                color: ink,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (current != null) videoArt(current.cover, pixels: 1024),
                    const ColoredBox(
                      color: Color(0x51000000),
                      child: Center(
                        child: SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (_note != null)
          Positioned(
            left: 70,
            right: 70,
            bottom: 26,
            child: Center(
              child: TvGlass(
                tint: const Color(0xf1191d26),
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                child: _caption(_note!, 16),
              ),
            ),
          ),
      ],
    );
  }

  Widget _empty() {
    if (_fault == null && (!_vault.writable || _shelf.busy)) {
      return const SizedBox.square(dimension: 26, child: CircularProgressIndicator(strokeWidth: 2));
    }
    final prompt =
        _fault?.message ??
        (!_network
            ? '在设置中开启联网搜索后，即可浏览视频'
            : _shelf.error == VideoError.signedOut
            ? '登录已失效，按确定重新登录'
            : _shelf.error?.message ??
                switch (_lane) {
                  VideoLane.following =>
                    youtube
                        ? (_vault.current == null ? '按确定登录 YouTube，查看订阅频道' : '还没有订阅频道')
                        : _vault.current == null
                        ? '按确定登录哔哩哔哩，查看关注动态'
                        : '关注的创作者暂无更新',
                  VideoLane.later => '稍后看还是空的，长按视频即可添加',
                  VideoLane.history => '还没有观看记录',
                  VideoLane.saved => youtube ? '暂无播放列表' : '暂无收藏',
                  VideoLane.creator => '暂时没有找到该创作者的投稿',
                  VideoLane.search when _short => '短剧库里没有找到这部作品',
                  _ => '暂无视频，按确定刷新',
                });
    return GestureDetector(onTap: () => _tap(), child: _caption(prompt, 17, bold: true));
  }

  Widget _design() => AnimatedSwitcher(
    // Never crossfade a previous profile's library into the new session.
    key: ValueKey((_vault.service, _vault.generation)),
    duration: Duration(milliseconds: widget.library.motion && !MediaQuery.disableAnimationsOf(context) ? 210 : 0),
    child:
        _drama
            ? KeyedSubtree(key: const ValueKey('short-drama'), child: _dramaBoard())
            : KeyedSubtree(key: ObjectKey(_shelf), child: _board()),
  );
}

class _VideoSummary extends StatefulWidget {
  const _VideoSummary(this.post);
  final VideoPost post;
  @override
  State<_VideoSummary> createState() => _SummaryState();
}

class _SummaryState extends State<_VideoSummary> {
  final _scroll = ScrollController();
  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.post;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, e) {
          final key = e.logicalKey;
          if (e is KeyUpEvent) return KeyEventResult.ignored;
          if (_cancelKeys.contains(key) || _ok.contains(key)) {
            if (e is KeyDownEvent) Navigator.pop(context);
          } else if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.arrowUp) {
            _scroll.animateTo(
              (_scroll.offset + (key == LogicalKeyboardKey.arrowDown ? 125 : -125)).clamp(
                0.0,
                _scroll.position.maxScrollExtent,
              ),
              duration: TvLift.enter,
              curve: TvLift.easing,
            );
          } else {
            return KeyEventResult.ignored;
          }
          return KeyEventResult.handled;
        },
        child: TvGlass(
          tint: const Color(0xf1171a22),
          padding: const EdgeInsets.all(30),
          child: SizedBox(
            width: 625,
            height: 330,
            child: SingleChildScrollView(
              controller: _scroll,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(p.title, style: type(23, bold: true)),
                  const SizedBox(height: 12),
                  Text(
                    _line([
                      p.author.name,
                      _age(p.published),
                      _views(p.views),
                      videoTime(p.seconds),
                      if (p.parts.length > 1) '${p.parts.length} 个分集',
                    ]),
                    style: type(14, color: muted),
                  ),
                  const SizedBox(height: 20),
                  Text(p.description.isEmpty ? '暂无简介' : p.description, style: type(16).copyWith(height: 1.55)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
