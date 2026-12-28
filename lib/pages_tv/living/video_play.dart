part of 'video_room.dart';

enum _VideoOrder { feed, parts, season }

class _VideoPlayer extends StatefulWidget {
  const _VideoPlayer({
    required this.post,
    required this.full,
    required this.onTop,
    required this.items,
    required this.selected,
    required this.hasMore,
    required this.more,
    this.episode,
    required this.api,
    required this.vault,
    required this.valid,
    required this.mark,
  });
  final VideoPost post;
  final bool full;
  final VoidCallback onTop;
  final List<VideoPost> items;
  final ValueChanged<VideoPost> selected;
  final bool Function() hasMore;
  final Future<List<VideoPost>> Function() more;
  final int? episode;
  final VideoSource api;
  final VideoVault vault;
  final bool Function() valid;
  final Future<String> Function(VideoPost post, bool later) mark;
  @override
  State<_VideoPlayer> createState() => _VideoPlayerState();
}

class _VideoPlayerState extends State<_VideoPlayer> with WidgetsBindingObserver {
  late final _user = widget.vault.current;
  late VideoPost _playingPost = widget.post;
  late int _cursor = widget.items.indexWhere((p) => p.key == widget.post.key);
  late bool _full = widget.full;
  bool _deferred = false;
  Timer? _settling;
  int? _choice;
  bool _pickParts = false;
  _VideoOrder _order = _VideoOrder.feed;
  List<VideoPost>? _season;
  Future<void>? _paging;
  bool _endPending = false;
  int _navigation = 0;
  bool get _multi => (_detail?.parts.length ?? 0) > 1;
  bool get _collection => (_season ?? _detail?.siblings ?? const []).length > 1;
  List<VideoPost> get _group => _collection ? (_season ?? _detail!.siblings) : widget.items;
  int get _groupIndex => _collection ? _group.indexWhere((p) => p.key == _playingPost.key) : _cursor;
  int get _count => _pickParts ? _detail!.parts.length : _group.length;
  String get _kind =>
      _pickParts
          ? (_playingPost.service == 'short' ? '选集' : '分 P')
          : _collection
          ? '合集'
          : '播放列表';
  String _label(int i) => _pickParts ? _detail!.parts[i].title : _group[i].title;
  int? _initial;
  VideoPost? _detail;
  VideoStream? _stream;
  VideoError? _error;
  int _index = -1, _rev = 0, _edge = 0, _quality = 80;
  bool _background = false, _paused = false, _verified = false, _loading = false;
  int? _requested;
  Duration _start = Duration.zero;
  TrialSpan? _render;
  VideoMark? _waiting;
  bool _sending = false;
  VideoMark? _last;
  String? _notice;
  Timer? _clearNotice;
  void _expireNotice() {
    _clearNotice?.cancel();
    _clearNotice = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _notice = null);
    });
  }

  bool get _valid => mounted && widget.valid() && _user == widget.vault.current;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initial = widget.episode;
    unawaited(_resolve());
    _prefetch();
  }

  @override
  void dispose() {
    _rev++;
    _settling?.cancel();
    _clearNotice?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _render?.end(status: 'cancel');
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _background = state != AppLifecycleState.resumed;
    if (_background) {
      _navigation++;
      _endPending = false;
    }
    if (_background && (_loading || (_settling?.isActive ?? false))) {
      _settling?.cancel();
      _rev++;
      _loading = false;
      _error = VideoError.cancelled;
    } else if (!_background && _error == VideoError.cancelled && mounted) {
      setState(() {});
    }
  }

  // A collection can start halfway through a season or contain trailers.
  // Spoken episode numbers are absolute. A highlighted row is positional.
  int? _number(String title) {
    final m = RegExp(r'第([零〇一二两三四五六七八九十百0-9]+)[集话]').firstMatch(title);
    return m == null ? null : mediaOrdinal(m[1]);
  }

  Future<void> _resolve({int? index, int? quality, bool paused = false, bool backup = false}) async {
    if (!_valid || _loading || _background) return;
    final rev = ++_rev;
    _endPending = false;
    final old = _stream;
    _requested = index;
    _render?.end(status: 'cancel');
    _render = null;
    setState(() {
      _loading = true;
      _error = null;
      _stream = null;
      _verified = false;
      _notice = null;
    });
    bool active() => rev == _rev && _valid && !_background;
    try {
      var post = _detail ?? await widget.api.detail(_playingPost, _user);
      if (!active()) return;
      if (_initial case final start?) {
        if (post.service == 'short' && start >= post.episodeCount) throw VideoError.invalid;
        if (post.service == 'short' && start >= post.parts.length) {
          _detail = post;
          _initial = null;
          _index = 0;
          _requested = 0;
          throw post.parts.firstOrNull?.id == HongGuoVideo.combinedId
              ? VideoError.shortCombined
              : VideoError.shortMissing;
        }
        if (post.parts.length > 1) {
          final exact = post.parts.indexWhere((part) => _number(part.title) == start + 1);
          if (exact < 0 && (start >= post.parts.length || post.parts.any((p) => _number(p.title) != null))) {
            throw VideoError.invalid;
          }
          index = exact < 0 ? start : exact;
          _order = _VideoOrder.parts;
        } else if (post.siblings.length > 1) {
          _order = _VideoOrder.season;
          _season = post.siblings;
          final matches = post.siblings.where((v) => _number(v.title) == start + 1);
          if (matches.length != 1) {
            _detail = post;
            _initial = null;
            _loading = false;
            _index = 0;
            _pick(parts: false);
            return;
          }
          final item = matches.single;
          if (item.key != post.key) {
            post = await widget.api.detail(item, _user);
            if (!active()) return;
            _playingPost = post;
          }
          index = 0;
        } else if (start != 0) {
          throw VideoError.invalid;
        }
        _initial = null;
        _requested = index;
      }
      if (!active()) return;
      _detail = post;
      final last = widget.vault.mark(post);
      final previous = post.parts.indexWhere((p) => p.id == last?.cid);
      final target = index ?? (previous < 0 ? 0 : previous);
      if (target < 0 || target >= post.parts.length) throw VideoError.invalid;
      final part = post.parts[target];
      final next = backup && old != null ? old : await widget.api.resolve(post, part, _user, quality ?? _quality);
      if (!active()) return;
      _edge = backup ? _edge + 1 : 0;
      if (_edge >= next.urls.length) throw VideoError.offline;
      _index = target;
      final local = widget.vault.mark(post, part.id);
      final seconds = next.previousSeconds;
      _start =
          local?.resume ??
          (next.previousCid == part.id && seconds > 0 && seconds < part.seconds - 3
              ? Duration(seconds: seconds)
              : Duration.zero);
      if (part.seconds > 0 && _start.inSeconds >= part.seconds - 2) _start = Duration.zero;
      if (quality != null && quality != next.level) _notice = '当前可用清晰度为 ${next.qualities[next.level]}';
      if (_notice != null) _expireNotice();
      _quality = next.level;
      _paused = paused;
      _last = null;
      _render = Trial.start('video', 'render');
      setState(() {
        _stream = next;
        _loading = false;
      });
    } catch (e) {
      if (active()) {
        setState(() {
          _error = VideoError.of(e);
          _loading = false;
        });
      }
    }
  }

  void _record(Duration pos, Duration total, {bool force = false}) {
    if (!_valid || !_verified || total.inSeconds <= 0 || _index < 0) return;
    final post = _detail!;
    final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (!force && _last != null && at - _last!.at < 30) return;
    final next = VideoMark(post, post.parts[_index].id, pos.inSeconds, total.inSeconds, at);
    if (_last?.position == next.position && _last?.total == next.total) return;
    _last = next;
    unawaited(
      widget.vault.record(next).catchError((Object _) {
        Trial.event('video', 'resume', status: 'error');
      }),
    );
    if (_user != null) {
      _waiting = next;
      unawaited(_report());
    }
  }

  Future<void> _report() async {
    if (_sending) return;
    _sending = true;
    final api = widget.api;
    try {
      while (_waiting != null && _valid) {
        final mark = _waiting!;
        _waiting = null;
        try {
          await api.history(_user!, mark);
        } catch (_) {
          /* A failed write is never replayed. */
        }
      }
    } finally {
      _sending = false;
    }
  }

  Future<void> _save(bool later) async {
    final rev = _rev;
    final message = await widget.mark(_detail ?? _playingPost, later);
    if (!mounted || !_valid || _background || _rev != rev || !(ModalRoute.isCurrentOf(context) ?? false)) return;
    setState(() => _notice = message);
    _expireNotice();
  }

  // Only a confirmed episode selection (including a spoken episode) changes
  // the natural end order. Discovering parts is not a selection.
  void _chooseOrder(bool parts) {
    _order =
        parts
            ? _VideoOrder.parts
            : _collection
            ? _VideoOrder.season
            : _VideoOrder.feed;
    if (_order == _VideoOrder.season) _season = _group;
  }

  bool get _hasNext => switch (_order) {
    _VideoOrder.parts => _index >= 0 && _index + 1 < (_detail?.parts.length ?? 0),
    _VideoOrder.season => _groupIndex >= 0 && _groupIndex + 1 < _group.length,
    _VideoOrder.feed => _cursor + 1 < widget.items.length || widget.hasMore(),
  };

  void _prefetch() {
    if (_cursor + 3 >= widget.items.length && widget.hasMore()) unawaited(_extend());
  }

  Future<void> _extend() => _paging ??= _loadMore().whenComplete(() => _paging = null);

  Future<void> _loadMore() async {
    try {
      final added = await widget.more();
      if (!_valid || _background || added.isEmpty) return;
      setState(() => widget.items.addAll(added));
    } catch (_) {
      // Leave the existing rail playable. A failed page can be retried on down.
      if (_valid && !_background) {
        setState(() => _notice = '下一页加载失败，下键重试');
        _expireNotice();
      }
    }
  }

  Future<void> _advance(int revision) async {
    if (!_valid ||
        _background ||
        revision != _rev ||
        !_verified ||
        _loading ||
        (_settling?.isActive ?? false) ||
        !(ModalRoute.isCurrentOf(context) ?? false)) {
      return;
    }
    if (_choice != null) {
      _endPending = true;
      return;
    }
    _endPending = false;
    final ticket = ++_navigation;
    if (_order == _VideoOrder.feed && _cursor + 1 >= widget.items.length && widget.hasMore()) {
      await _extend();
      if (!mounted ||
          !_valid ||
          revision != _rev ||
          ticket != _navigation ||
          _background ||
          _choice != null ||
          !(ModalRoute.isCurrentOf(context) ?? false)) {
        return;
      }
    }
    if (!_hasNext) return;
    switch (_order) {
      case _VideoOrder.parts:
        unawaited(_resolve(index: _index + 1));
      case _VideoOrder.season:
        _switchVideo(_group[_groupIndex + 1], season: true);
      case _VideoOrder.feed:
        if (_cursor + 1 < widget.items.length) _switchVideo(widget.items[_cursor + 1]);
    }
  }

  void _next(int step) {
    if (!_valid || _loading || _choice != null || (_settling?.isActive ?? false)) return;
    final post = _detail!;
    if (post.parts.length > 1) {
      final n = _index + step;
      if (n >= 0 && n < post.parts.length) {
        _chooseOrder(true);
        unawaited(_resolve(index: n));
      }
    } else if (_collection) {
      final n = _groupIndex + step;
      if (n >= 0 && n < _group.length) {
        _chooseOrder(false);
        _switchVideo(_group[n], season: true);
      }
    }
  }

  void _switchVideo(VideoPost p, {bool season = false}) {
    if (!_valid || _background) return;
    _navigation++;
    if (!season) {
      _order = _VideoOrder.feed;
      _season = null;
    }
    _settling?.cancel();
    _rev++;
    _render?.end(status: 'cancel');
    _render = null;
    _loading = false;
    _verified = false;
    _detail = null;
    _choice = null;
    _index = -1;
    _initial = null;
    _deferred = false;
    _playingPost = p;
    final idx = widget.items.indexWhere((v) => v.key == p.key);
    if (idx >= 0) _cursor = idx;
    widget.selected(p);
    unawaited(_resolve());
    if (!season) _prefetch();
  }

  void _moveTo(int i) {
    if (i < 0 || i >= widget.items.length || _background) return;
    _navigation++;
    _endPending = false;
    _order = _VideoOrder.feed;
    _season = null;
    _settling?.cancel();
    setState(() {
      _full = false;
      _cursor = i;
      _choice = null;
    });
    widget.selected(widget.items[i]);
    _prefetch();
    final target = widget.items[i];
    if (target.key == _playingPost.key && !_deferred) return;
    if (_loading) {
      // An old in-flight detail/stream must not start while browsing away.
      _rev++;
      _loading = false;
      _deferred = true;
    }
    _settling = Timer(_settle, () {
      if (!_valid || _background || _choice != null || _cursor != i || !(ModalRoute.isCurrentOf(context) ?? false)) {
        return;
      }
      _switchVideo(target);
    });
  }

  void _pick({bool? parts}) {
    _navigation++;
    _settling?.cancel();
    setState(() {
      _full = false;
      _pickParts = parts ?? _multi;
      _choice = (_pickParts ? _index : _groupIndex).clamp(0, _count - 1);
    });
  }

  void _collapse() => setState(() {
    if (_choice != null) {
      _choice = null;
    } else {
      _full = false;
    }
  });
  void _dismiss() {
    final needExit = _choice != null && _stream == null && !_loading && _error == null;
    _collapse();
    if (needExit) {
      Navigator.of(context).pop();
    } else if (_endPending) {
      unawaited(_advance(_rev));
    }
  }

  KeyEventResult _remote(KeyEvent e, VoidCallback checkpoint, bool failed) {
    final k = e.logicalKey;
    final down = e is KeyDownEvent;
    final up = k == LogicalKeyboardKey.arrowUp;
    final vertical = up || k == LogicalKeyboardKey.arrowDown;
    final back = _cancelKeys.contains(k);
    final ok = _ok.contains(k);
    if (e is KeyUpEvent || !_valid || _background) return KeyEventResult.ignored;
    if (back && (_choice != null || _full)) {
      if (down) _dismiss();
    } else if (_choice case final i?) {
      if (k == LogicalKeyboardKey.arrowLeft) {
        if (down) _dismiss();
      } else if (vertical || k == LogicalKeyboardKey.arrowRight) {
        final step = vertical ? (up ? -1 : 1) : 5;
        setState(() => _choice = (i + step).clamp(0, _count - 1));
      } else if (down && ok) {
        final parts = _pickParts;
        setState(() => _chooseOrder(parts));
        _collapse();
        if (_stream == null && _error == null && !parts && _group[i].key == _playingPost.key) {
          unawaited(_resolve());
        } else if (parts && (i != _index || _error != null)) {
          checkpoint();
          unawaited(_resolve(index: i));
        } else if (!parts && _group[i].key != _playingPost.key) {
          checkpoint();
          _switchVideo(_group[i], season: _order == _VideoOrder.season);
        } else if (_endPending) {
          unawaited(_advance(_rev));
        }
      } else if (down && k == LogicalKeyboardKey.contextMenu && _multi && _collection) {
        _pick(parts: !_pickParts);
      }
    } else if (vertical) {
      checkpoint();
      if (_full && up && _cursor == 0) {
        if (down) setState(() => _full = false);
      } else if (!_full && up && _cursor == 0) {
        if (down) {
          _settling?.cancel();
          widget.onTop();
          Navigator.of(context).pop();
        }
      } else {
        final target = _cursor + (up ? -1 : 1);
        if (target == widget.items.length && widget.hasMore()) {
          final ticket = ++_navigation;
          unawaited(
            _extend().then((_) {
              if (_valid && !_background && _navigation == ticket && _choice == null && target < widget.items.length) {
                _moveTo(target);
              }
            }),
          );
        } else if (target >= 0 && target < widget.items.length) {
          _moveTo(target);
        }
      }
    } else if (!_full && k == LogicalKeyboardKey.arrowLeft) {
      if (down) {
        _settling?.cancel();
        Navigator.of(context).maybePop();
      }
    } else if (!_full &&
        (ok || k == LogicalKeyboardKey.arrowRight) &&
        ((_settling?.isActive ?? false) || !failed || !ok && (_multi || _collection))) {
      if (down) {
        if (_settling?.isActive ?? false) {
          checkpoint();
          _full = ok;
          _switchVideo(widget.items[_cursor]);
        } else if (!ok && !_loading && (_multi || _collection || widget.items.length > 1)) {
          _pick();
        } else {
          setState(() => _full = true);
        }
      }
    } else {
      if (back && down) _settling?.cancel();
      if (down && k == LogicalKeyboardKey.contextMenu && (_settling?.isActive ?? false)) {
        _settling?.cancel();
        final current = widget.items.indexWhere((p) => p.key == _playingPost.key);
        if (current >= 0) {
          setState(() => _cursor = current);
          widget.selected(_playingPost);
        }
        if (_deferred) _switchVideo(_playingPost);
      }
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Future<bool> _choose(bool paused) async {
    final stream = _stream;
    if (stream == null) return false;
    final ids = stream.qualities.keys.toList();
    final i = await showPlaybackMenu(
      context,
      title: '清晰度',
      rows: [for (final q in ids) (label: stream.qualities[q]!, current: q == _quality)],
      initial: ids.indexOf(_quality).clamp(0, ids.length - 1),
    );
    if (i == null || !_valid || _background || stream != _stream || ids[i] == _quality) return false;
    unawaited(_resolve(index: _index, quality: ids[i], paused: paused));
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final choice = _choice;
    final cursor = widget.items[_cursor];
    final title =
        choice != null
            ? _kind
            : (_settling?.isActive ?? false)
            ? '正在切换'
            : _error != null
            ? '播放列表'
            : _stream == null
            ? '正在准备'
            : '正在播放';
    final active = choice ?? _cursor;
    final total = choice == null ? widget.items.length : _count;
    final first = (active - 2).clamp(0, (total - 5).clamp(0, total));
    final hint =
        _multi && _collection
            ? '右键选集 · 菜单切换合集'
            : _multi || _collection
            ? '右键选集'
            : total > 1
            ? '右键列表'
            : '';
    return PopScope(
      canPop: !_full && choice == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && (_full || _choice != null)) _dismiss();
      },
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (!_full) ...[
              const _StageWall(hole: true),
              Positioned(
                left: 34,
                top: 26,
                right: 34,
                child: Row(
                  children: [
                    _caption(title, 21, bold: true),
                    const SizedBox(width: 12),
                    _caption('${active + 1} / $total', 14, color: muted),
                    const Spacer(),
                    _caption(
                      choice != null
                          ? (_multi && _collection ? '菜单切换合集 · 确定播放' : '确定播放 · 返回收起')
                          : _line(['确定全屏', hint]),
                      14,
                      color: muted,
                    ),
                  ],
                ),
              ),
              if (choice == null)
                _VideoRail(items: widget.items, index: _cursor, vault: widget.vault, focused: true, tap: _moveTo)
              else
                Positioned(
                  left: 28,
                  width: 283,
                  top: 79,
                  child: Column(
                    children: [
                      for (var i = first; i < total && i < first + 5; i++)
                        Container(
                          height: 80,
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            color: i == choice ? Colors.white : const Color(0x0fffffff),
                          ),
                          child: Row(
                            children: [
                              if (!_pickParts || _playingPost.service != 'short')
                                SizedBox(width: 38, child: _caption('${i + 1}', 16, color: i == choice ? ink : muted)),
                              Expanded(
                                child: _caption(
                                  _label(i),
                                  15,
                                  bold: true,
                                  lines: 3,
                                  color: i == choice ? ink : Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              _StageCaption(
                (_settling?.isActive ?? false) ? cursor : _detail ?? _playingPost,
                vault: widget.vault,
                hint:
                    (_settling?.isActive ?? false)
                        ? videoTime(cursor.seconds)
                        : _multi && _index >= 0
                        ? (_playingPost.service == 'short'
                            ? '第${_index + 1}集'
                            : 'P${_index + 1} / ${_detail!.parts.length}')
                        : _detail?.parts.firstOrNull?.id == HongGuoVideo.combinedId
                        ? '全集版'
                        : _collection
                        ? '合集 ${_groupIndex + 1} / ${_group.length}'
                        : videoTime((_detail ?? _playingPost).seconds),
              ),
            ],
            Positioned.fromRect(
              key: const ValueKey('video-player-window'),
              rect: _full ? Offset.zero & MediaQuery.sizeOf(context) : _window,
              child: _player(context),
            ),
          ],
        ),
      ),
    );
  }

  Widget _poster() => Stack(
    fit: StackFit.expand,
    children: [
      videoArt(_playingPost.cover, pixels: 1024),
      if (_choice == null)
        const ColoredBox(
          color: Color(0x51000000),
          child: Center(child: SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2))),
        ),
    ],
  );

  Widget _player(BuildContext context) {
    final stream = _stream;
    final post = _detail;
    if (stream == null || post == null) {
      final combined = _error == VideoError.shortCombined;
      void retry() {
        if (_error == VideoError.shortSource) {
          Navigator.of(context).pop();
          return;
        }
        unawaited(_resolve(index: _requested));
      }

      return Material(
        color: ink,
        child: Focus(
          autofocus: true,
          onKeyEvent: (_, e) {
            if (_remote(e, () {}, _error != null) == KeyEventResult.handled) return KeyEventResult.handled;
            if (_cancelKeys.contains(e.logicalKey)) {
              if (e is KeyDownEvent) Navigator.maybePop(context);
              return KeyEventResult.handled;
            }
            if (e is KeyDownEvent && _ok.contains(e.logicalKey) && _error != null) {
              retry();
            }
            return KeyEventResult.handled;
          },
          child:
              _error == null
                  ? _poster()
                  : Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 64),
                          child: Text(
                            _playingPost.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: type(24, bold: true),
                            textAlign: TextAlign.center,
                          ),
                        ),
                        const SizedBox(height: 20),
                        ...[
                          Text(_error!.message, style: type(16)),
                          const SizedBox(height: 16),
                          if (_choice == null)
                            ExcludeFocus(
                              child: TextButton(
                                onPressed: retry,
                                child: _caption(
                                  combined
                                      ? '播放全集版'
                                      : _error == VideoError.shortSource
                                      ? '返回列表'
                                      : '重试',
                                  16,
                                  bold: true,
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
        ),
      );
    }
    final revision = _rev;
    final part = post.parts[_index];
    bool owns() => _valid && revision == _rev;
    final multi = post.parts.length > 1;
    return ClipPlayer(
      key: ValueKey(revision),
      asset: stream.urls[_edge],
      headers: stream.headers,
      title:
          post.service == 'short'
              ? '${post.title}  ${part.title}'
              : multi
              ? 'P${_index + 1}  ${part.title}'
              : post.title,
      synopsis: post.description,
      start: _start,
      initiallyPaused: _paused,
      sessionActive: owns,
      videoParts: true,
      preparing: _poster(),
      videoWindow: _window,
      videoSplit: !_full,
      onVideoKey: _remote,
      notice: _notice,
      onProgress: (p, t) {
        if (owns()) _record(p, t, force: true);
      },
      onVerified: () {
        if (owns()) {
          _verified = true;
          _render?.end();
          _render = null;
        }
      },
      onCheckpoint: (p, t) {
        if (owns()) _record(p, t);
      },
      onFailure: (issue) {
        if (!owns()) return false;
        _render?.end(status: issue == ClipProblem.timeout ? 'timeout' : 'error');
        _render = null;
        final api = widget.api;
        if (!_background && issue != ClipProblem.unsupported && api is BiliVideo) {
          api.reportEdgeFailure(stream.urls[_edge]);
        }
        if (_edge + 1 < stream.urls.length && _edge < 2 && !_background && issue != ClipProblem.unsupported) {
          scheduleMicrotask(() {
            if (owns()) unawaited(_resolve(index: _index, backup: true));
          });
          return true;
        }
        return false;
      },
      onRetry: () => _resolve(index: _index),
      onChannel: multi || _collection ? _next : null,
      playbackList:
          multi
              ? () => PlaybackList(
                _index,
                [for (final (i, p) in post.parts.indexed) post.service == 'short' ? p.title : 'P${i + 1}  ${p.title}'],
                progress: [for (final p in post.parts) widget.vault.mark(post, p.id)?.fraction ?? 0],
              )
              : _collection
              ? () => PlaybackList(
                _groupIndex,
                [for (final p in _group) p.title],
                progress: [for (final p in _group) widget.vault.mark(p)?.fraction ?? 0],
              )
              : null,
      onEnded: _hasNext ? () => unawaited(_advance(revision)) : null,
      routeLabel: stream.qualities[_quality],
      onRoute: stream.qualities.length > 1 ? _choose : null,
      actions: [
        if (_multi) (label: post.service == 'short' ? '选集' : '选择分 P', select: () => _pick(parts: true)),
        if (_collection) (label: '选择合集', select: () => _pick(parts: false)),
        (label: '加入稍后看', select: () => unawaited(_save(true))),
        (label: '收藏', select: () => unawaited(_save(false))),
      ],
    );
  }
}
