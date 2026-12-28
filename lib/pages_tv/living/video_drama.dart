part of 'video_room.dart';

extension _Dramas on VideoRoomState {
  void _readDramas() {
    final key = _dramas.elementAtOrNull(_selectedDrama)?.edition.key;
    _dramas = dramaShelf(widget.library.agentWorks).where((v) => v.work != null).toList();
    if (_dramas.isEmpty) {
      _legacy = false;
      return;
    }
    _selectedDrama = _dramas.indexWhere((it) => it.edition.key == key).clamp(0, _dramas.length - 1);
  }

  void _dramaCommand(VideoIntent intent) {
    if (_lookup != null) return;
    final wasHere = _drama;
    final selected = _chapters ? _chapter : null;
    _paintDrama(() {
      _go(0);
      _legacy = true;
      _readDramas();
      _zone = _Zone.grid;
    });
    if (intent.action == VideoAction.dramaResume) {
      final next = _dramas.indexWhere((c) => c.continuing);
      if (next < 0) {
        _tell('还没有看过的短剧');
        return;
      }
      _paintDrama(() => _selectedDrama = next);
    } else if (intent.query.isNotEmpty) {
      final q = intent.query;
      final exact = _dramas.where((c) => c.edition.name == q);
      final found = exact.isEmpty ? _dramas.where((c) => c.matches(q)) : exact;
      if (found.isEmpty) {
        _tell('短剧中没有找到，试试影视搜索');
        return;
      }
      _paintDrama(() => _selectedDrama = _dramas.indexOf(found.first));
      if (found.length > 1) {
        _tell('找到多部短剧，请选择');
        return;
      }
    }
    if (intent.action == VideoAction.drama) return;
    final index =
        intent.index > 0
            ? intent.index - 1
            : (wasHere && intent.query.isEmpty && selected != null && intent.action != VideoAction.dramaResume
                ? selected
                : _featuredDrama.resume);
    if (index >= _featuredDrama.edition.count) {
      _tell('这部剧没有这一集');
      return;
    }
    _showChapters(index);
    unawaited(_startDrama());
  }

  void _dramaSearch() {
    if (!_valid || _modal || _lookup != null) return;
    unawaited(
      _guard(() async {
        final result = await showDialog<String>(
          context: context,
          builder: (ctx) => _DramaSearch(items: _dramas, global: widget.onFindDrama != null),
        );
        if (result == null || !_valid || !_drama) return;
        if (result.isEmpty) {
          widget.onFindDrama?.call();
          return;
        }
        final index = _dramas.indexWhere((c) => c.edition.key == result);
        if (index >= 0) {
          _paintDrama(() {
            _zone = _Zone.grid;
            _selectedDrama = index;
          });
          _showChapters(_featuredDrama.resume);
        }
      }),
    );
  }

  void _showChapters(int index) {
    _paintDrama(() {
      _zone = _Zone.grid;
      _chapters = true;
      _chapter = index;
      _chapterRow = -2;
      _note = null;
    });
  }

  void _dramaTap(bool hold) {
    if (_lookup != null || !_valid || _modal) return;
    if (_zone == _Zone.account) {
      _dramaSearch();
      return;
    }
    if (_zone == _Zone.tabs) {
      _dramaMove(0, 1);
      return;
    }
    if (!_chapters) {
      _showChapters(_featuredDrama.resume);
      if (!hold) return;
    }
    if (_chapterRow == -1) {
      _paintDrama(() => _chapterRow = (_chapter % 25) ~/ 5);
      return;
    }
    unawaited(_startDrama());
  }

  Future<void> _startDrama() async {
    if (!_valid || _modal || _lookup != null || !_chapters) return;
    final item = _featuredDrama;
    final index = _chapter;
    final lookup = DramaLookup();
    _paintDrama(() {
      _lookup = lookup;
      _note = null;
    });
    bool valid() =>
        _valid &&
        _drama &&
        identical(_lookup, lookup) &&
        _chapters &&
        _featuredDrama.edition.key == item.edition.key &&
        index == _chapter;
    try {
      if (item.work == null && _network && widget.library.providers.every((s) => !s.cms)) {
        final sites = await DramaLookup.options(widget.library);
        if (!valid() || !_network) return;
        if (sites.isNotEmpty) {
          final choice = await _menu('为当前成员启用搜索站点', ['取消', '启用下列全部站点', for (final s in sites) s.name]);
          if (!valid() || !_network || choice == null || choice == 0) return;
          final chosen = choice == 1 ? sites : [sites[choice - 2]];
          if (!await DramaLookup.enable(widget.library, chosen, valid) || !valid()) return;
        }
      }
      final work = await lookup.resolve(widget.library, item, index, valid);
      if (!valid()) return;
      if (work == null || work.online == null || !item.edition.matches(work.online!)) {
        _tell(
          !_network
              ? '联网搜索已关闭'
              : widget.library.providers.every((s) => !s.cms || !s.searchable)
              ? '请先在影视订阅中添加可搜索的片源'
              : lookup.unavailable
              ? '暂时连不上片源，按确定重试'
              : '暂时没有找到完整分集，按确定重试',
        );
        return;
      }
      final play = widget.onPlayDrama;
      if (play == null) {
        _tell('播放暂不可用');
        return;
      }
      _paintDrama(() => _lookup = null);
      await _guard(() async {
        await play(work, index);
        if (!_policy || !_drama) return;
        _paintDrama(() {
          _readDramas();
          if (_featuredDrama.edition.key != item.edition.key) {
            _chapters = false;
            return;
          }
          if (_featuredDrama.stamp > item.stamp || _featuredDrama.continuing) {
            _chapter = _featuredDrama.resume;
            _chapterRow = -2;
          }
        });
      });
    } on Object {
      if (valid()) _tell('未能加载分集，按确定重试');
    } finally {
      lookup.cancel();
      if (mounted && identical(lookup, _lookup)) _paintDrama(() => _lookup = null);
    }
  }

  int get _range => _chapter ~/ 25;
  int get _lastRange => (_featuredDrama.edition.count - 1) ~/ 25;
  int get _end => (_range * 25 + 24).clamp(0, _featuredDrama.edition.count - 1);
  void _dramaMove(int dx, int dy) {
    if (_lookup != null || _modal) return;
    if (!_chapters && _zone == _Zone.grid && dx < 0 && _selectedDrama % 5 == 0) {
      widget.onHeader();
      return;
    }
    _paintDrama(() {
      _note = null;
      if (_chapters) {
        if (_chapterRow == -2) {
          if (dy > 0) {
            _chapterRow = _lastRange > 0 ? -1 : (_chapter % 25) ~/ 5;
          } else if (dy < 0) {
            _chapters = false;
          }
          return;
        }
        if (_chapterRow == -1) {
          if (dy < 0) {
            _chapterRow = -2;
          } else if (dy > 0) {
            _chapterRow = (_chapter % 25) ~/ 5;
          } else {
            final group = (_range + dx).clamp(0, _lastRange);
            if (group != _range) _chapter = group * 25;
          }
          return;
        }
        final start = _range * 25;
        if (dy < 0 && _chapterRow == 0) {
          _chapterRow = _lastRange > 0 ? -1 : -2;
        } else if (dx != 0) {
          _chapter = (_chapter + dx).clamp(0, _featuredDrama.edition.count - 1);
          _chapterRow = (_chapter % 25) ~/ 5;
        } else if (dy < 0 || start + (_chapterRow + 1) * 5 <= _end) {
          _chapter = (_chapter + dy * 5).clamp(start, _end);
          _chapterRow = (_chapter % 25) ~/ 5;
        } else if (_range < _lastRange) {
          _chapter = start + 25;
          _chapterRow = 0;
        }
        return;
      }
      if (_top) {
        if (dy > 0) {
          _zone = _Zone.grid;
        } else if (dx < 0 && _zone == _Zone.tabs) {
          _go(0);
        } else if (dx < 0) {
          _zone = _Zone.tabs;
        } else {
          _zone = _Zone.account;
        }
        return;
      }
      if (dy < 0 && _selectedDrama < 5) {
        _zone = _Zone.tabs;
        return;
      }
      if (dy > 0 && (_selectedDrama ~/ 5 + 1) * 5 >= _dramas.length) return;
      _selectedDrama = (_selectedDrama + dx + dy * 5).clamp(0, _dramas.length - 1);
    });
  }

  Widget _dramaPoster(DramaCard c, {bool large = false}) {
    final ed = c.edition;
    return ClipRRect(
      borderRadius: BorderRadius.circular(large ? 14 : 8),
      child: RepaintBoundary(
        child:
            ed.poster < 0
                ? OnlineArt(c.work!)
                : Image.asset(
                  'assets/living/drama_${ed.poster}.jpg',
                  fit: BoxFit.cover,
                  filterQuality: FilterQuality.low,
                  excludeFromSemantics: true,
                  errorBuilder:
                      (_, e, s) => ColoredBox(
                        color: Color(ed.tint),
                        child: Center(child: _caption(ed.name, 15, bold: true, lines: 2)),
                      ),
                ),
      ),
    );
  }

  Widget _dramaBoard() {
    final item = _featuredDrama;
    final ed = item.edition;
    final duration = Duration(
      milliseconds: widget.library.motion && !MediaQuery.disableAnimationsOf(context) ? 210 : 0,
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        AnimatedContainer(
          duration: duration,
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(-.78, -.82),
              radius: 1.22,
              colors: [Color(ed.tint), const Color(0xff181922), const Color(0xff090a0d)],
              stops: const [0, .58, 1],
            ),
          ),
        ),
        if (!_chapters) Positioned(left: 40, right: 40, top: 22, height: 42, child: _bar()),
        Positioned.fill(
          child: AnimatedSwitcher(
            duration: duration,
            child: _chapters ? _episodeBoard(item) : _dramaGallery(item, duration),
          ),
        ),
        if (_note != null)
          Positioned(
            bottom: 26,
            left: 54,
            right: 54,
            child: Center(
              child: TvGlass(
                tint: const Color(0xfa202028),
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
                child: _caption(_note!, 15, bold: true),
              ),
            ),
          ),
      ],
    );
  }

  Widget _dramaGallery(DramaCard item, Duration duration) {
    final ed = item.edition;
    final start = (_selectedDrama ~/ 5 - 1).clamp(0, 99999) * 5;
    return Stack(
      key: const ValueKey('posters'),
      fit: StackFit.expand,
      children: [
        Positioned(
          left: 43,
          top: 101,
          bottom: 48,
          width: 245,
          child: AnimatedSwitcher(
            duration: duration,
            child: Column(
              key: ValueKey(ed.key),
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _caption(
                  item.continuing ? '继续观看   ·   第 ${item.resume + 1} 集' : ed.genre,
                  14.5,
                  bold: true,
                  color: const Color(0xffe4dce0),
                ),
                const SizedBox(height: 10),
                Text(
                  ed.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: type(34, bold: true).copyWith(
                    fontWeight: FontWeight.w700,
                    fontSize: ed.name.length > 7 ? 29 : 35,
                    height: 1.16,
                    letterSpacing: -.75,
                  ),
                ),
                const SizedBox(height: 10),
                _caption(
                  [if (ed.year > 0) '${ed.year}', '全 ${ed.count} 集'].join('    ·    '),
                  14,
                  color: Colors.white70,
                ),
                if (ed.summary.isNotEmpty) ...[
                  const SizedBox(height: 22),
                  Text(
                    ed.summary,
                    maxLines: 5,
                    overflow: TextOverflow.ellipsis,
                    style: type(15).copyWith(fontSize: 15, height: 1.52, color: const Color(0xffe3e0e2)),
                  ),
                ],
                if (ed.cast.isNotEmpty) ...[const SizedBox(height: 16), _caption(ed.cast, 13.5, color: Colors.white60)],
              ],
            ),
          ),
        ),
        for (final (slot, c) in _dramas.skip(start).take(10).indexed)
          Positioned(
            key: ValueKey(c.edition.key),
            left: 316 + (slot % 5) * 123.0,
            top: 96 + (slot ~/ 5) * 209.0,
            width: 108,
            height: 191,
            child: GestureDetector(
              onTap: () {
                if (!_valid || _lookup != null || _modal) return;
                _paintDrama(() {
                  _selectedDrama = start + slot;
                  _zone = _Zone.grid;
                });
                _dramaTap(false);
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TvLift(
                    radius: 8,
                    scale: 1.058,
                    focused: _active && _zone == _Zone.grid && _selectedDrama == start + slot,
                    child: SizedBox(
                      width: 108,
                      height: 155,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          _dramaPoster(c),
                          if (c.continuing)
                            Positioned(
                              left: 6,
                              right: 6,
                              bottom: 6,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(2),
                                child: LinearProgressIndicator(
                                  value: (c.resume + 1) / c.edition.count,
                                  minHeight: 3,
                                  color: Colors.white,
                                  backgroundColor: Colors.black54,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _caption(
                    c.edition.name,
                    c.edition.name.length >= 8 ? 12.8 : 13.6,
                    bold: _selectedDrama == start + slot,
                    color: _selectedDrama == start + slot ? Colors.white : const Color(0xffc6c7cc),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _episodeBoard(DramaCard item) {
    final ed = item.edition;
    final firstGroup = (_range - 2).clamp(0, (_lastRange - 4).clamp(0, 20));
    final playFocus = _chapterRow == -2;
    final busy = _lookup != null;
    final action =
        busy
            ? '正在准备'
            : item.continuing && item.resume == _chapter
            ? '继续观看'
            : '播放';
    return Stack(
      key: const ValueKey('chapters'),
      fit: StackFit.expand,
      children: [
        Positioned(left: 66, top: 52, width: 244, height: 348, child: _dramaPoster(item, large: true)),
        Positioned(
          left: 66,
          top: 423,
          width: 244,
          height: 46,
          child: GestureDetector(
            onTap: () => unawaited(_startDrama()),
            child: TvLift(
              focused: playFocus && _active,
              radius: 25,
              rim: false,
              scale: 1.035,
              child: TvGlass(
                radius: 25,
                bright: playFocus,
                tint: playFocus ? Colors.white : const Color(0x38ffffff),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (busy)
                      SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: playFocus ? ink : Colors.white),
                      )
                    else
                      Icon(TvIcons.play_arrow_rounded, size: 25, color: playFocus ? ink : Colors.white),
                    const SizedBox(width: 6),
                    _caption(
                      busy ? action : '$action 第 ${_chapter + 1} 集',
                      16,
                      bold: true,
                      color: playFocus ? ink : Colors.white,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned(left: 375, top: 54, right: 60, height: 43, child: _caption(ed.name, 30, bold: true)),
        Positioned(
          left: 375,
          top: 101,
          right: 60,
          child: _caption(
            [
              if (ed.year > 0) '${ed.year}',
              ed.genre,
              '全 ${ed.count} 集',
              if (ed.cast.isNotEmpty) ed.cast,
            ].join('    ·    '),
            14,
            color: Colors.white70,
          ),
        ),
        if (_lastRange > 0)
          Positioned(
            left: 375,
            top: 149,
            height: 36,
            width: 516,
            child: Row(
              children: [
                for (int g = firstGroup; g <= _lastRange && g < firstGroup + 5; g++)
                  SizedBox(
                    width: 101,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: GestureDetector(
                        onTap: () {
                          if (busy) return;
                          _paintDrama(() {
                            _chapterRow = 0;
                            _chapter = g * 25;
                          });
                        },
                        child: TvGlass(
                          radius: 20,
                          bright: _chapterRow == -1 && _range == g,
                          tint:
                              _range == g
                                  ? (_chapterRow == -1 ? Colors.white : const Color(0x36ffffff))
                                  : const Color(0x13ffffff),
                          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 9),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: _caption(
                              '${g * 25 + 1}–${((g + 1) * 25).clamp(1, ed.count)}',
                              14,
                              bold: true,
                              color: _chapterRow == -1 && _range == g ? ink : Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          )
        else
          Positioned(left: 375, top: 152, right: 60, child: _caption('选集', 17, bold: true)),
        for (int i = _range * 25; i <= _end; i++)
          Positioned(
            key: ValueKey('episode-$i'),
            left: 375 + (i % 5) * 101.0,
            top: 205 + (i % 25 ~/ 5) * 55.0,
            width: 89,
            height: 43,
            child: GestureDetector(
              onTap: () {
                if (busy) return;
                _paintDrama(() {
                  _chapter = i;
                  _chapterRow = (i % 25) ~/ 5;
                });
                unawaited(_startDrama());
              },
              child: _numberTile(i, item),
            ),
          ),
      ],
    );
  }

  Widget _numberTile(int i, DramaCard c) {
    final focused = i == _chapter && _chapterRow >= 0;
    final episode = c.title?.episodes.elementAtOrNull(i);
    final progress =
        episode == null || episode.duration <= 0 ? 0.0 : (episode.position / episode.duration).clamp(0.0, 1.0);
    return TvLift(
      focused: focused && _active,
      rim: false,
      radius: 12,
      scale: 1.063,
      child: TvGlass(
        radius: 12,
        bright: focused,
        tint:
            focused
                ? Colors.white
                : i == _chapter
                ? const Color(0x45ffffff)
                : const Color(0x19ffffff),
        child: Stack(
          alignment: Alignment.center,
          children: [
            _caption('${i + 1}', 17, bold: true, color: focused ? ink : Colors.white),
            if (progress > 0)
              Positioned(
                bottom: 3,
                width: 55,
                child: LinearProgressIndicator(
                  minHeight: 2,
                  value: progress,
                  color: focused ? ink : Colors.white,
                  backgroundColor: Colors.white12,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _DramaSearch extends StatefulWidget {
  const _DramaSearch({required this.items, required this.global});
  final List<DramaCard> items;
  final bool global;
  @override
  State<_DramaSearch> createState() => _DramaSearchState();
}

class _DramaSearchState extends State<_DramaSearch> {
  String _query = '';
  @override
  Widget build(BuildContext context) {
    final matches = widget.items.where((c) => c.matches(_query)).toList();
    return Center(
      child: Material(
        type: MaterialType.transparency,
        child: SizedBox(
          width: 440,
          child: TvGlass(
            tint: const Color(0xf91b1c24),
            radius: 23,
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  autofocus: true,
                  maxLength: 32,
                  textInputAction: TextInputAction.search,
                  decoration: const InputDecoration(
                    hintText: '片名或拼音首字母',
                    prefixIcon: Icon(TvIcons.search_rounded),
                    counterText: '',
                  ),
                  onChanged: (q) => setState(() => _query = q),
                  onSubmitted: (_) {
                    if (matches.length == 1) {
                      Navigator.pop(context, matches.first.edition.key);
                    } else {
                      FocusScope.of(context).nextFocus();
                    }
                  },
                ),
                const SizedBox(height: 12),
                if (matches.isEmpty)
                  Padding(padding: const EdgeInsets.all(14), child: _caption('短剧中没有找到', 15, color: Colors.white70)),
                if (matches.isNotEmpty)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 235),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final c in matches)
                          TextButton(
                            onPressed: () => Navigator.pop(context, c.edition.key),
                            child: _caption(c.edition.name, 16, bold: true),
                          ),
                      ],
                    ),
                  ),
                if (widget.global)
                  TextButton(onPressed: () => Navigator.pop(context, ''), child: _caption('前往影视搜索', 15)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
