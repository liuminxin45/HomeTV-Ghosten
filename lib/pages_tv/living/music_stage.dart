part of 'music_room.dart';

extension _MusicStage on MusicRoomState {
  bool get _hasWords =>
      _page == _Page.lyrics ||
      _page == _Page.immersive && _accounts.showLyrics && (_deck.stamps.isNotEmpty || _deck.plain.isNotEmpty);
  Rect get _heroRect {
    if (_page == _Page.album) return const Rect.fromLTWH(48, 48, 283, 283);
    if (_page == _Page.queue) return const Rect.fromLTWH(355, 112, 250, 250);
    if (_hasWords) return const Rect.fromLTWH(84, 68, 334, 334);
    if (_page == _Page.immersive) return const Rect.fromLTWH(302, 51, 356, 356);
    return const Rect.fromLTWH(337, 64, 286, 286);
  }

  // A single composited cover survives page changes. Its child is rasterised
  // at a fixed size, including during an interrupted or reversed flight.
  Widget _sharedCover() {
    final album = _page == _Page.album ? _album : null;
    final queue = _page == _Page.queue;
    final track = _deck.current;
    final target = _heroRect;
    final status =
        _player && !queue && _page != _Page.immersive && (_deck.error != null || _deck.waiting || !_deck.wants);
    final art =
        album != null
            ? _cover(_cardTitle(album), album.cover, 356, id: album.id, radius: 19)
            : queue
            ? _carousel()
            : _songArt(track!, 356);
    return Positioned.fill(
      key: const ValueKey('music-hero'),
      child: IgnorePointer(
        child: TweenAnimationBuilder<Rect?>(
          tween: RectTween(begin: album != null && _motion ? _opening ?? target : target, end: target),
          duration: _ease(420),
          curve: Curves.easeInOutCubic,
          builder:
              (_, bounds, child) => Transform.translate(
                offset: bounds!.topLeft,
                child: Transform.scale(scale: bounds.width / 356, alignment: Alignment.topLeft, child: child),
              ),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox.square(
              key: const ValueKey('music-artwork'),
              dimension: 356,
              child: Stack(
                clipBehavior: Clip.none,
                fit: StackFit.expand,
                children: [
                  AnimatedSwitcher(
                    // The queue already owns the centre cover. Compositing
                    // the old player over it would double every outline.
                    key: ValueKey(queue),
                    duration: _ease(290),
                    switchInCurve: Curves.easeOutCubic,
                    layoutBuilder:
                        (current, previous) => Stack(
                          clipBehavior: Clip.none,
                          fit: StackFit.expand,
                          children: [if (previous.isNotEmpty) previous.last, if (current != null) current],
                        ),
                    child: KeyedSubtree(
                      key: ValueKey(
                        queue
                            ? 'carousel'
                            : album == null
                            ? 'song:${track!.key}'
                            : 'shelf:${album.id}',
                      ),
                      child: art,
                    ),
                  ),
                  if (status)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        child: _pill(
                          _deck.error?.message ?? (_deck.waiting ? '正在连接' : ''),
                          _band == _Band.main,
                          icon:
                              _deck.error != null
                                  ? _Mark.refresh
                                  : _deck.waiting
                                  ? _Mark.wave
                                  : _Mark.play,
                          background: const Color(0xb51c1921),
                          motion: _motion,
                          pressed: _pressed && _band == _Band.main,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _stage(MusicSong s) {
    if (_page == _Page.queue) return _queuePage(s);
    final cinema = _page == _Page.immersive, words = _hasWords;
    final rect = _heroRect;
    return Stack(
      children: [
        SizedBox.shrink(key: ValueKey(cinema ? 'music-immersive' : 'music-playing')),
        AnimatedPositioned(
          duration: _ease(420),
          curve: Curves.easeInOutCubic,
          left: words ? rect.left : 155,
          width: words ? rect.width : 650,
          top: rect.bottom + (words || cinema ? 19 : 15),
          child: Column(
            children: [
              AnimatedAlign(
                alignment: words ? Alignment.centerLeft : Alignment.center,
                duration: _ease(420),
                curve: Curves.easeInOutCubic,
                child: _label(
                  s.title,
                  words
                      ? 24
                      : cinema
                      ? 26
                      : 22,
                  bold: true,
                ),
              ),
              const SizedBox(height: 4),
              if (s.artist.isNotEmpty)
                AnimatedAlign(
                  alignment: words ? Alignment.centerLeft : Alignment.center,
                  duration: _ease(420),
                  curve: Curves.easeInOutCubic,
                  child: _label(s.artist, words || cinema ? 18 : 16.8, color: _soft),
                ),
            ],
          ),
        ),
        if (words)
          Positioned(
            left: 506,
            right: 48,
            top: 22,
            bottom: 22,
            child: TvTween(
              begin: 0,
              value: 1,
              duration: _ease(452),
              // Clear the right edge of the moving cover before text enters.
              curve: const Interval(.53, 1, curve: Curves.easeOutCubic),
              builder:
                  (_, v, child) => Transform.translate(
                    offset: Offset(22 * (1 - v), 0),
                    child: Opacity(opacity: v.clamp(0, 1), child: child),
                  ),
              child: _words(),
            ),
          ),
        if (_page == _Page.now && _sheet == _Sheet.none) ...[
          if (_band == _Band.top) Positioned(left: 0, right: 0, top: 13, child: _options()),
          Positioned(left: 170, right: 170, top: 433, child: _progress()),
          if (_band == _Band.bottom)
            Positioned(
              top: 478,
              left: 0,
              right: 0,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (final (i, option)
                      in const [('歌词', _Mark.lyrics), ('队列', _Mark.queue), ('信息', _Mark.info)].indexed) ...[
                    if (i != 0) const SizedBox(width: 13),
                    _pill(option.$1, _item == i, icon: option.$2, pressed: _pressed && _item == i, motion: _motion),
                  ],
                ],
              ),
            ),
        ],
      ],
    );
  }

  Widget _options() {
    final liked = _hearts.contains(_deck.current?.id);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (_canLike) ...[
          _pill(
            liked ? '已喜欢' : '喜欢',
            _item == 0,
            motion: _motion,
            pressed: _pressed && _item == 0,
            icon: liked ? _Mark.liked : _Mark.heart,
            selected: liked,
          ),
          const SizedBox(width: 12),
        ],
        _pill(
          '随机',
          _item == 1,
          motion: _motion,
          pressed: _pressed && _item == 1,
          icon: _Mark.shuffle,
          selected: _deck.shuffled,
        ),
        const SizedBox(width: 12),
        _pill(
          switch (_deck.repeat) {
            MusicRepeat.none => '重复',
            MusicRepeat.all => '全部循环',
            MusicRepeat.one => '单曲循环',
          },
          _item == 2,
          motion: _motion,
          pressed: _pressed && _item == 2,
          icon: _deck.repeat == MusicRepeat.one ? _Mark.once : _Mark.repeat,
          selected: _deck.repeat != MusicRepeat.none,
        ),
        const SizedBox(width: 12),
        _pill('更多', _item == 3, motion: _motion, pressed: _pressed && _item == 3, icon: _Mark.more),
      ],
    );
  }

  Widget _progress() => RepaintBoundary(
    child: ValueListenableBuilder<Duration>(
      valueListenable: _deck.position,
      builder: (_, value, _) {
        final at = _seek ?? value, total = _deck.duration;
        final focused = _band == _Band.timeline;
        final p = total.inMilliseconds < 1 ? 0.0 : (at.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
        return Column(
          children: [
            SizedBox(
              height: 15,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Container(
                    height: focused ? 6 : 3.4,
                    decoration: BoxDecoration(color: _glass, borderRadius: BorderRadius.circular(9)),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: p,
                      child: Container(
                        height: focused ? 6 : 3.4,
                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(9)),
                      ),
                    ),
                  ),
                  if (focused)
                    Align(
                      alignment: Alignment(p * 2 - 1, 0),
                      child: const DecoratedBox(
                        decoration: BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                        child: SizedBox.square(dimension: 14),
                      ),
                    ),
                ],
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _label(_clock(at.inSeconds), 13, color: focused ? Colors.white : _soft),
                if (total > Duration.zero) _label('−${_clock(math.max(0, (total - at).inSeconds))}', 13, color: _soft),
              ],
            ),
          ],
        );
      },
    ),
  );
  // Animate the relative position of each visible song. A move through
  // the centre keeps its decoded artwork and only changes its transform.
  Widget _carousel() {
    final songs = _deck.songs;
    final i = _cursor.clamp(0, songs.length - 1);
    final visible = [
      for (int j = math.max(0, i - 2); j <= math.min(i + 2, songs.length - 1); j++)
        if (j != i) j,
      i,
    ];
    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.expand,
      children: [
        for (final j in visible)
          TvTween(
            key: ValueKey(('queue-art', j, songs[j].key)),
            value: (j - i).toDouble(),
            duration: _ease(255),
            curve: _settle,
            builder: (_, v, child) {
              final d = v.abs().clamp(0.0, 1.0);
              return Transform.translate(
                offset: Offset(v * 265 * 356 / 250, 0),
                child: Transform.scale(scale: 1 - .192 * d, child: Opacity(opacity: 1 - .36 * d, child: child)),
              );
            },
            child: TvLift(
              focused: i == j,
              pressed: _pressed && i == j,
              scale: 1.018,
              radius: 19,
              motion: _motion,
              child: TvTween(
                begin: 0,
                value: 1,
                duration: _ease(225),
                builder: (_, v, child) => Opacity(opacity: j == i ? 1 : v.clamp(0, 1), child: child),
                child: _songArt(songs[j], 356),
              ),
            ),
          ),
      ],
    );
  }

  Widget _queuePage(MusicSong s) {
    final songs = _deck.songs;
    final i = _cursor.clamp(0, songs.length - 1);
    final selected = songs[i];
    return Stack(
      children: [
        Positioned(left: 44, top: 36, child: _label('播放队列', 26, bold: true)),
        Positioned(
          right: 44,
          top: 42,
          width: 480,
          child: _label(
            i == _deck.index
                ? ''
                : _deck.playing
                ? '播放中   ${s.title}'
                : '当前曲目   ${s.title}',
            15.4,
            color: _soft,
            align: TextAlign.right,
          ),
        ),
        Positioned(
          top: 394,
          left: 110,
          right: 110,
          child: Column(
            children: [
              _label(selected.title, 24, bold: true),
              const SizedBox(height: 5),
              _label(selected.artist, 17, color: _soft),
              const SizedBox(height: 17),
              _Symbol(i == _deck.index && _deck.playing ? _Mark.wave : _Mark.play, color: _soft),
            ],
          ),
        ),
      ],
    );
  }
}
