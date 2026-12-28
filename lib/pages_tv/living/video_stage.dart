part of 'video_room.dart';

const _window = Rect.fromLTWH(332, 82, 600, 337.5);
const _settle = Duration(seconds: 1);

// The embedded YouTube activity can only start once eligibility and the proxy
// are ready. A second OK upgrades the same pending selection, never starts a
// second eligibility request. Other actions abandon it without locking input.
class _TubeStart {
  _TubeStart(this.key, this.full);
  final String key;
  bool full;
}

extension _VideoStage on VideoRoomState {
  bool get _canPreview =>
      _valid &&
      widget.panelFocus.hasFocus &&
      !_modal &&
      !_drama &&
      _network &&
      _zone == _Zone.grid &&
      _fault == null &&
      _vault.writable &&
      _shelf.error != VideoError.authorize &&
      _shelf.error != VideoError.signedOut &&
      !(_lane == VideoLane.following && _vault.current == null);

  void _cancelPreview({bool repaint = true}) {
    _dwell?.cancel();
    _dwell = null;
    if (_tubeStart != null) {
      _tubeStart = null;
      if (repaint) _paintStage(() {});
    }
  }

  void _afterScroll() {
    final post = _post;
    if (!_canPreview || post == null || post.collection.isNotEmpty) return;
    final shelf = _shelf, generation = _generation, account = _vault.generation;
    _dwell = Timer(_settle, () {
      _dwell = null;
      if (!_canPreview ||
          generation != _generation ||
          account != _vault.generation ||
          !identical(shelf, _shelf) ||
          _post?.key != post.key) {
        return;
      }
      _openStage(_post!, full: false);
    });
  }

  void _openStage(VideoPost p, {required bool full}) {
    _dwell?.cancel();
    if (!youtube || p.collection.isNotEmpty) {
      unawaited(_guard(() => _play(p, full: full)));
      return;
    }
    final current = _tubeStart;
    if (current != null && current.key == p.key) {
      if (full && !current.full) _paintStage(() => current.full = true);
      return;
    }
    final request = _TubeStart(p.key, full);
    _paintStage(() => _tubeStart = request);
    unawaited(_prepareTube(p, request));
  }

  Future<void> _prepareTube(VideoPost p, _TubeStart request) async {
    try {
      await _playTube(p, request: request);
    } catch (e) {
      if (identical(request, _tubeStart) && _valid && _post?.key == p.key) {
        _tell(VideoError.of(e).message);
      }
    } finally {
      if (identical(request, _tubeStart)) _cancelPreview();
    }
  }

  List<VideoPost> _queue(VideoPost selected) {
    if (!_shelf.items.any((p) => p.key == selected.key)) return [selected];
    return _shelf.items.where((p) => p.collection.isEmpty && p.service == selected.service).toList(growable: false);
  }

  // Hand the independent player only small, already visible images. Never
  // start a network fetch for the Binder handoff. Missing frames are optional.
  Future<Map<String, Uint8List>> _queueArtwork(YouTubeVideo api, List<VideoPost> items, VideoPost current) async {
    final selected = items.indexOf(current);
    final order = List.generate(items.length, (i) => i)
      ..sort((a, b) => (a - selected).abs().compareTo((b - selected).abs()));
    final timer = Stopwatch()..start();
    final result = <String, Uint8List>{};
    var size = 0;
    for (final i in order.take(9)) {
      if (!_valid || !_network || timer.elapsedMilliseconds >= 80) break;
      final cover = _shelf.items.where((p) => p.id == items[i].id).firstOrNull?.cover;
      final cache = api.cachedArtwork(cover ?? '');
      if (cache == null) continue;
      ui.Codec? codec;
      ui.Image? frame;
      try {
        final bytes = await cache.timeout(const Duration(milliseconds: 4));
        codec = await ui.instantiateImageCodec(bytes, targetWidth: 144, targetHeight: 81, allowUpscaling: false);
        frame = (await codec.getNextFrame()).image;
        final data = await frame.toByteData(format: ui.ImageByteFormat.png);
        if (data == null || size + data.lengthInBytes > 192 * 1024) continue;
        size += data.lengthInBytes;
        result['$i'] = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      } catch (_) {
        /* A missing thumbnail must never block playback. */
      } finally {
        frame?.dispose();
        codec?.dispose();
      }
    }
    return result;
  }

  void _returnToTabs() {
    if (!_policy || _stack.isNotEmpty || _shelf.index != 0) return;
    _paintStage(() {
      _zone = _lane == VideoLane.following && _authors.isNotEmpty ? _Zone.authors : _Zone.tabs;
    });
  }

  void _selected(VideoPost p) {
    if (!_policy) return;
    final i = _shelf.items.indexWhere((v) => v.key == p.key);
    if (i >= 0) {
      _paintStage(() {
        _shelf.index = i;
        _zone = _Zone.grid;
      });
    }
  }

  void _searchPlatform() {
    _cancelPreview();
    if (!_short) {
      widget.onSearch();
      return;
    }
    if (!_network) {
      _tell('请在设置中开启联网搜索');
      return;
    }
    unawaited(
      _guard(() async {
        final request = await showDialog<String>(
          context: context,
          builder:
              (ctx) => Center(
                child: Material(
                  type: MaterialType.transparency,
                  child: SizedBox(
                    width: 460,
                    child: TvGlass(
                      radius: 22,
                      tint: const Color(0xf91b1c24),
                      padding: const EdgeInsets.all(24),
                      child: TextField(
                        autofocus: true,
                        maxLength: 32,
                        textInputAction: TextInputAction.search,
                        decoration: const InputDecoration(
                          hintText: '搜索红果短剧',
                          prefixIcon: Icon(TvIcons.search_rounded),
                          counterText: '',
                        ),
                        onSubmitted: (q) {
                          if (q.trim().isNotEmpty) Navigator.pop(ctx, q.trim());
                        },
                      ),
                    ),
                  ),
                ),
              ),
        );
        if (_valid && request != null) _push(VideoShelf(VideoLane.search, query: request));
      }),
    );
  }

  Future<void> _shortCommand(VideoIntent intent) async {
    final seq = ++_command;
    final token = _generation;
    bool valid() => _valid && _network && _short && _command == seq && _generation == token;
    if (intent.action == VideoAction.dramaResume) {
      final post = _vault.history.where((p) => _vault.mark(p)?.finished == false).firstOrNull;
      if (post == null) {
        _tell('还没有看过的短剧');
        return;
      }
      await _guard(() => _play(post));
      return;
    }
    final q = intent.query.trim();
    if (q.isEmpty && (intent.action == VideoAction.drama || _post == null)) {
      _paintStage(() {
        _go(0);
        _zone = _Zone.grid;
      });
    }
    VideoPost? p = _post;
    if (q.isNotEmpty) {
      final local = [for (final s in _shelves.values) ...s.items].where((p) => AiShorts.matches(p, q));
      final section = VideoShelf(VideoLane.search, query: q);
      if (local.isNotEmpty) _local(section, AiShorts.unique(local));
      if (!section.loaded) await _load(section);
      if (!valid()) return;
      if (section.error != null && section.items.isEmpty) {
        _tell(section.error!.message);
        return;
      }
      _push(section);
      p = section.current;
      if (p == null) {
        _tell('短剧库里没有找到这部作品');
        return;
      }
      if (section.items.length > 1 && p.title != q) {
        _tell('找到多部短剧，请选择');
        return;
      }
    }
    if (intent.action != VideoAction.dramaPlay || !valid()) return;
    final chosen = p;
    if (chosen == null) {
      _tell('请先选择一部短剧');
      return;
    }
    await _guard(() => _play(chosen, episode: intent.index > 0 ? intent.index - 1 : null));
  }
}

/// The Android SurfaceView is beneath Flutter. Paint only the surround, never
/// the video aperture. Browse, resolve, play and failure all use the same box.
class _StageWall extends StatelessWidget {
  const _StageWall({this.hole = false});
  final bool hole;
  @override
  Widget build(BuildContext context) => ClipPath(
    clipper: hole ? const _Aperture() : null,
    child: const DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(.18, -1.22),
          radius: 1.17,
          colors: [Color(0xff263646), Color(0xff10141c), Color(0xff090a0e)],
          stops: [0, .52, 1],
        ),
      ),
    ),
  );
}

class _Aperture extends CustomClipper<Path> {
  const _Aperture();
  @override
  Path getClip(Size size) =>
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRect(_window);
  @override
  bool shouldReclip(_Aperture oldClipper) => false;
}

class _VideoRail extends StatelessWidget {
  const _VideoRail({
    required this.items,
    required this.index,
    required this.vault,
    required this.focused,
    required this.tap,
    this.hold,
  });
  final List<VideoPost> items;
  final int index;
  final VideoVault vault;
  final bool focused;
  final ValueChanged<int> tap;
  final ValueChanged<int>? hold;
  @override
  Widget build(BuildContext context) {
    final first = (index - 2).clamp(0, (items.length - 5).clamp(0, items.length));
    return Positioned(
      left: 28,
      top: 79,
      width: 283,
      height: 440,
      child: Column(
        children: [
          for (final (i, p) in items.indexed.skip(first).take(5))
            Padding(
              key: ValueKey(p.key),
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: GestureDetector(
                onTap: () => tap(i),
                onLongPress: hold == null ? null : () => hold!(i),
                child: TvLift(
                  focused: focused && i == index,
                  scale: 1.018,
                  rim: false,
                  radius: 13,
                  child: Container(
                    height: 80,
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(13),
                      color:
                          i != index
                              ? Colors.transparent
                              : focused
                              ? Colors.white
                              : const Color(0x24ffffff),
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: p.service == 'short' ? 48 : 108,
                          height: p.service == 'short' ? 64 : 61,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                RepaintBoundary(child: videoArt(p.cover)),
                                if (p.seconds > 0)
                                  Positioned(
                                    right: 3,
                                    bottom: 3,
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: Colors.black.withAlpha(185),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                                        child: _caption(videoTime(p.seconds), 10, bold: true),
                                      ),
                                    ),
                                  ),
                                if (vault.mark(p) case final mark?)
                                  Align(
                                    alignment: Alignment.bottomLeft,
                                    child: FractionallySizedBox(
                                      widthFactor: mark.fraction.clamp(0.0, 1.0),
                                      child: const ColoredBox(
                                        color: Color(0xff60b5ff),
                                        child: SizedBox(height: 2, width: double.infinity),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _caption(
                                p.title,
                                14,
                                lines: 2,
                                bold: true,
                                color: focused && i == index ? ink : Colors.white,
                              ),
                              const SizedBox(height: 6),
                              _caption(p.author.name, 11.5, color: focused && i == index ? Colors.black54 : muted),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _StageCaption extends StatelessWidget {
  const _StageCaption(this.post, {required this.vault, this.hint = '', this.now});
  final VideoPost post;
  final VideoVault vault;
  final int? now;
  final String hint;
  @override
  Widget build(BuildContext context) {
    final mark = vault.mark(post);
    return Positioned(
      left: _window.left + 2,
      top: _window.bottom + 15,
      width: _window.width - 4,
      height: 92,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _caption(post.title, 21, bold: true, lines: 2),
          const SizedBox(height: 9),
          Row(
            children: [
              Expanded(
                child: _caption(
                  _line([post.author.name, _views(post.views), _age(post.published, now: now)]),
                  13,
                  color: muted,
                ),
              ),
              const SizedBox(width: 12),
              _caption(
                hint.isNotEmpty
                    ? hint
                    : post.collection.isNotEmpty
                    ? '打开'
                    : mark != null && !mark.finished
                    ? '全屏续播'
                    : '确定全屏',
                14,
                bold: true,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
