part of 'cinema.dart';

/// Keep the provider's original episode index when moving between seasons.
/// A missing episode is not a placeholder another version could play by mistake.
class _Episode {
  const _Episode(this.index, this.season, this.number, this.name);
  final int index;
  final int season;
  final int? number;
  final String name;

  static _Episode parse(String name, int index) {
    final slot = EpisodeInventory.numberOf(name);
    return _Episode(index, slot?.season ?? 1, slot?.number, name.trim());
  }

  String get label {
    if (number != null) return '第 $number 集';
    if (name.isEmpty) return '条目 ${index + 1}';
    if (name.runes.length > 8) return '${String.fromCharCodes(name.runes.take(7))}…';
    return name;
  }

  bool sameSlot(_Episode other) => number == other.number && (number != null || name == other.name);
}

/// The source and candidate title distinguish alternate matches even when
/// neither row has a year or cast. Never show a provider ID or image URL.
String metadataChoiceLabel(VodTitle source, int index) {
  final catalog = source.info['catalog']?.trim() ?? '';
  final actors = source.info['actors']?.trim() ?? '';
  return [
    if (catalog.isNotEmpty) catalog else '资料 ${index + 1}',
    if (source.name.trim().isNotEmpty) source.name,
    if (source.year.isNotEmpty) source.year,
    if (actors.isNotEmpty) actors else if (source.description.isNotEmpty) source.description,
  ].join(' · ');
}

class CinemaDetail extends StatefulWidget {
  const CinemaDetail({
    super.key,
    required this.library,
    required this.item,
    required this.onPlay,
    required this.onFavorite,
    this.onRestart,
    this.onSkip,
    this.onSample,
    this.onSearch,
    this.onRelated,
    this.onSnapshot,
  });
  final LivingLibrary library;
  final Work item;
  final Future<void> Function(int episode, int? route) onPlay;
  final Future<void> Function() onFavorite;
  final Future<void> Function(int episode)? onRestart;
  final Future<void> Function(int introSeconds, int endingSeconds)? onSkip;
  final VoidCallback? onSample;
  final VoidCallback? onSearch;
  final ValueChanged<Work>? onRelated;
  // Episode and route indices belong to the displayed work, not necessarily
  // the work which opened the route (other sites can fill earlier gaps).
  final ValueChanged<Work>? onSnapshot;
  @override
  State<CinemaDetail> createState() => _CinemaDetailState();
}

typedef _Action = ({String label, IconData icon, VoidCallback tap});

enum _DetailLane { synopsis, overview, episodes, numbers, information, cast, related }

class _CinemaDetailState extends State<CinemaDetail> {
  static const _columns = 12;
  static const _page = 24;
  final _hold = RemoteHold();
  final _seasons = <int, List<_Episode>>{};
  late Work _item;
  late FeatureScene _background, _compactBackground;
  Widget? _metadata;
  final _tiles = <(int, bool, bool), Widget>{};
  // Reuse inactive neighbours across rapid left/right events. Cache only a
  // few viewports and discard on every work, metadata or position change.
  final _stills = <(int, bool), Widget>{};
  int? _tileStart;
  int _season = 1;
  int _cursor = 0;
  int _button = 0;
  _DetailLane _lane = _DetailLane.overview;
  _DetailLane _beforeGrid = _DetailLane.overview;
  bool get _grid => _lane == _DetailLane.numbers;
  bool get _rail => _lane == _DetailLane.episodes;
  bool get _credits => _lane == _DetailLane.information || _lane == _DetailLane.cast || _lane == _DetailLane.related;
  bool get _overview => _lane == _DetailLane.overview;
  bool get _onSynopsis => _lane == _DetailLane.synopsis;
  bool _hasMoreText = false;
  static const _previewWidth = 410.0;
  static const _previewLines = 3;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _metadata = null;
  }

  void _focusSummary(bool focus) {
    _lane = focus ? _DetailLane.synopsis : _DetailLane.overview;
    _metadata = null;
  }

  void _readSummary() {
    if (_item.summary.isNotEmpty) unawaited(_read(_item.displayTitle, _item.summary));
  }

  int _infoIndex = 0;
  int _castIndex = 0;
  int _relatedIndex = 0;
  List<Work>? _related;
  late List<String> _cast;
  bool get _motion => widget.library.motion && !MediaQuery.disableAnimationsOf(context);
  int? _previewIndex;
  int _mainIndex = 0;
  bool _pending = false;
  int _selection = 0;
  Completer<void>? _cancelWait;
  bool _pressed = false;
  String? _missing;
  EpisodeInventory? _inventory;

  List<_Episode> get _entries => _seasons[_season]!;
  _Episode get _entry => _entries[_cursor];
  bool get _series => _seasons.isNotEmpty;
  bool get _movieCategory => const {'电影', '影片', '电影片'}.contains(_item.online?.category);
  bool get _canFollow => _series && !widget.library.kids && !_movieCategory;
  int get _index => _series ? _entry.index : _mainIndex;
  VodEpisode? get _current => _item.online?.episodes.elementAtOrNull(_index);
  Duration get _position => _current?.resume ?? widget.library.position(_item);
  bool get _versions => (_current?.routes.length ?? 0) > 1;
  int get _start => _cursor ~/ _page * _page;

  @override
  void initState() {
    super.initState();
    _load();
    widget.library.addListener(_refresh);
  }

  @override
  void didUpdateWidget(CinemaDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.library != oldWidget.library) {
      oldWidget.library.removeListener(_refresh);
      widget.library.addListener(_refresh);
    }
    if (widget.item != oldWidget.item || widget.library != oldWidget.library) {
      _cancelSelection();
      _load();
    }
  }

  @override
  void dispose() {
    _cancelSelection();
    widget.library.removeListener(_refresh);
    _hold.cancel();
    super.dispose();
  }

  // A station may reorder episodes or remove the one the user is holding.
  // Compare the season and slot, not the station-specific array index.
  Object get _target {
    if (_onSynopsis) return (_lane, _item.id, _item.summary);
    if (_overview) return (_lane, _actions.elementAtOrNull(_button)?.label);
    if (_rail || _grid) return (_lane, _season, _entry.number ?? _entry.name);
    if (_lane == _DetailLane.cast) return (_lane, _cast.elementAtOrNull(_castIndex));
    if (_lane == _DetailLane.related) return (_lane, _related?.elementAtOrNull(_relatedIndex)?.id);
    return (_lane, _informationActions.elementAtOrNull(_infoIndex)?.label);
  }

  void _refresh() {
    if (_pending) return;
    setState(() {
      final held = _pressed ? _target : null;
      final action = _overview ? _actions.elementAtOrNull(_button)?.label : null;
      _load(keep: true);
      if (action != null) {
        final newIndex = _actions.indexWhere((entry) => entry.label == action);
        if (newIndex >= 0) _button = newIndex;
      }
      if (held != null && held != _target) {
        _hold.cancel();
        _pressed = false;
      }
    });
  }

  void _load({bool keep = false}) {
    final selected = keep && _series ? _entry : null;
    if (!keep) {
      _hold.cancel();
      _pressed = false;
    }
    final item = widget.library.resolve(widget.item) ?? widget.item;
    final lib = widget.library;
    _background = FeatureScene(item: item, member: lib.member, motion: lib.motion);
    _compactBackground = FeatureScene(item: item, member: lib.member, motion: lib.motion, compact: true);
    // A new primary station can change the id of the same resolved work.
    if (!keep) {
      _lane = _DetailLane.overview;
      _beforeGrid = _DetailLane.overview;
      _button = _castIndex = _relatedIndex = _infoIndex = 0;
    }
    _item = item;
    widget.onSnapshot?.call(item);
    _related = null;
    final selectedActor = keep && _lane == _DetailLane.cast ? _cast.elementAtOrNull(_castIndex) : null;
    _cast = item.castNames;
    if (selectedActor != null && _cast.contains(selectedActor)) _castIndex = _cast.indexOf(selectedActor);
    if (_onSynopsis && item.summary.isEmpty) _focusSummary(false);
    if (_lane == _DetailLane.cast && _cast.isEmpty) _lane = _DetailLane.information;
    _castIndex = _castIndex.clamp(0, math.max(0, _cast.length - 1));
    if (_lane == _DetailLane.related) {
      final matches = _related ??= _similar();
      if (matches.isEmpty) _lane = _cast.isEmpty ? _DetailLane.information : _DetailLane.cast;
      _relatedIndex = _relatedIndex.clamp(0, math.max(0, matches.length - 1));
    }
    _previewIndex = null;
    _mainIndex = 0;
    _metadata = null;
    _stills.clear();
    _tiles.clear();
    _seasons.clear();
    final title = item.online;
    _inventory = null;
    if (title != null) {
      final i = title.episodes.indexWhere(
        (e) => _previewName.hasMatch(e.name.trim()) && e.routes.any((r) => r.url.trim().isNotEmpty),
      );
      if (i >= 0) _previewIndex = i;
      _mainIndex = math.max(0, title.episodes.indexWhere((e) => !_previewName.hasMatch(e.name.trim())));
    }
    // A movie and a trailer are two playable files, not a two-part series.
    final movie =
        title != null &&
        _movieCategory &&
        title.episodes.where((e) => !_previewName.hasMatch(e.name.trim())).length == 1;
    if (title == null || movie || !_show(item) || title.episodes.isEmpty) {
      if (_grid || _rail) _lane = _DetailLane.overview;
      return;
    }
    _inventory = EpisodeInventory.fromTitle(title, item.info);
    int? resume;
    // Keep provider indices even when a trailer precedes the first episode.
    final hasMain = title.episodes.any((e) => !_previewName.hasMatch(e.name.trim()));
    final resumeIndex = title.resumeIndex;
    for (var i = 0; i < title.episodes.length; i++) {
      if (hasMain && _previewName.hasMatch(title.episodes[i].name.trim())) continue;
      final e = _Episode.parse(title.episodes[i].name, i);
      (_seasons[e.season] ??= []).add(e);
      if (i == resumeIndex) resume = e.season;
    }
    final restore = selected != null && _seasons.containsKey(selected.season);
    _season = restore ? selected.season : resume ?? _seasons.keys.first;
    _cursor = math.max(0, _entries.indexWhere((e) => restore ? e.sameSlot(selected) : e.index == resumeIndex));
    _findGaps();
  }

  void _findGaps() {
    _missing = _inventory?.gapLabel(_season);
  }

  Future<void> _run(Future<void> Function() callback) async {
    if (_pending) return;
    _pending = true;
    final ticket = ++_selection;
    try {
      final lib = widget.library;
      if (lib.pendingSearch(widget.item) case final first?) {
        final member = lib.member;
        try {
          final cancel = _cancelWait = Completer<void>();
          await Future.any([first, cancel.future]).timeout(const Duration(seconds: 8));
        } on Object {
          if (mounted && ticket == _selection && lib.member == member && (ModalRoute.isCurrentOf(context) ?? false)) {
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('影片资料未就绪，请重试')));
          }
          return;
        }
        if (!mounted ||
            ticket != _selection ||
            lib.member != member ||
            ModalRoute.isCurrentOf(context) != true ||
            WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
          return;
        }
      }
      if (widget.onSnapshot != null && _item.online != null && lib.resolve(widget.item) == null) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('影片暂不可用，请返回重新搜索')));
        return;
      }
      await callback();
    } finally {
      if (ticket == _selection) {
        _cancelWait = null;
        _pending = false;
        if (mounted) _refresh();
      }
    }
  }

  // An explicit "自动选择" bypasses a previously saved pin for this play.
  void _play({int? selection}) {
    final current = _current;
    final pinned = current != null && current.pinned ? current.route : null;
    final route = selection == null ? pinned : (selection == 0 ? null : selection - 1);
    unawaited(_run(() => widget.onPlay(_index, route)));
  }

  String get _playLabel {
    if (!_series && _item.online == null && _item.movie == null) return '播放片段';
    if (_series && (_current?.watched ?? false)) return '重看 · ${_entry.label}';
    final started = _position > Duration.zero || (_series && _item.continuing && _index == _item.online!.resumeIndex);
    if (_series) return '${started ? "继续播放" : "播放"} · ${_entry.label}';
    return started ? '继续播放' : '播放正片';
  }

  static final _previewName = RegExp(r'^(?:官方|先导|终极|正式)?(?:预告片?|trailer|teaser)(?:$|[\s：:0-9])', caseSensitive: false);

  void _toGrid() => setState(() {
    _beforeGrid = _rail ? _DetailLane.episodes : _DetailLane.overview;
    _lane = _DetailLane.numbers;
  });

  List<_Action> get _actions {
    final saved = widget.library.saved(_item);
    final following = _canFollow && widget.library.following(_item);
    return [
      (label: _playLabel, icon: TvIcons.play_arrow_rounded, tap: () => _play()),
      if (_series) (label: '选集', icon: TvIcons.view_list_outlined, tap: _toGrid),
      if (_seasons.length > 1) (label: '第 $_season 季', icon: TvIcons.layers_outlined, tap: _pickSeason),
      if (_canFollow)
        (
          label: following ? '已追剧' : '追剧',
          icon: following ? TvIcons.check_rounded : TvIcons.notifications_none_rounded,
          tap: _follow,
        ),
      (
        label: saved ? '已收藏' : '收藏',
        icon: saved ? TvIcons.bookmark_rounded : TvIcons.add_rounded,
        tap: () => unawaited(_run(widget.onFavorite)),
      ),
      if (_previewIndex case final i? when i != _index)
        (label: '预告', icon: TvIcons.movie_outlined, tap: () => unawaited(_run(() => widget.onPlay(i, null)))),
      if (_item.online != null || widget.onSample != null || _position > Duration.zero && widget.onRestart != null)
        (label: '更多', icon: TvIcons.more_horiz_rounded, tap: _more),
    ];
  }

  String _section(int start) {
    final end = math.min(start + _page, _entries.length) - 1;
    final first = _entries[start].number, last = _entries[end].number;
    if (first == null || last == null) return '条目 ${start + 1}–${end + 1}';
    return '$first–$last 集';
  }

  Future<int?> _pick(String heading, List<String> labels, int initial) => showDialog<int>(
    context: context,
    barrierColor: const Color(0x99000000),
    builder: (_) => _Choice(heading, labels, initial, widget.library.motion),
  );

  Future<void> _save(Future<void> Function() operation) async {
    final name = widget.library.member;
    try {
      await _run(operation);
    } on Object {
      if (mounted && name == widget.library.member) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('暂时无法保存，请重试')));
      }
    }
  }

  void _follow() => unawaited(_save(() => widget.library.setFollowing(_item, !widget.library.following(_item))));

  Future<void> _metadataPicker() async {
    final w = _item, lib = widget.library;
    final choices = lib.metadataChoices(w);
    final locked = lib.metadataSelection(w);
    final pick = await _pick(
      '影片资料',
      ['自动匹配资料', '隐藏影片资料', for (final (i, source) in choices.indexed) metadataChoiceLabel(source, i)],
      locked == null
          ? 0
          : locked.isEmpty
          ? 1
          : choices.indexWhere((v) => v.id == locked) + 2,
    );
    if (!mounted || pick == null || _item != w) return;
    await _save(
      () => lib.chooseMetadata(
        w,
        pick == 0
            ? null
            : pick == 1
            ? ''
            : choices[pick - 2].id,
      ),
    );
  }

  Future<void> _more() async {
    final lib = widget.library, w = _item, index = _index;
    final seen = w.online != null && lib.watched(w, index);
    final single = _series ? _entry.label : '本片';
    final through = _series && _cursor > 0 && episodeNumber(_current!.name) != null;
    final choices = <(String, VoidCallback)>[
      if (_series && widget.onSkip != null) ('片头片尾', _editSkip),
      if (_position > Duration.zero && widget.onRestart != null)
        ('从头播放', () => unawaited(_run(() => widget.onRestart!(index)))),
      if (_versions) ('选择版本', _pickVersion),
      if (_series && _entries.length > _page) ('选择集数区间 · ${_section(_start)}', _pickSection),
      if (_series && _missing != null && widget.onSearch != null) ('搜索', widget.onSearch!),
      if (widget.onSample case final sample?) ('离线片段', sample),
      if (_canFollow) (lib.following(w) ? '取消追剧' : '追剧', _follow),
      if (w.online != null)
        ('${seen ? "撤销已看" : "标记已看"} · $single', () => unawaited(_save(() => lib.setWatched(w, index, !seen)))),
      if (through)
        (
          '已看到$single',
          () async {
            final ok = await _pick('第 $_season 季 · 已看到$single', ['取消', '标记本季至第 ${_entry.number} 集的已收录正片'], 0);
            if (!mounted || ok != 1 || _item != w) return;
            await _save(() => lib.setWatched(w, index, true, through: true));
          },
        ),
      if (w.online != null && lib.unread(w).isNotEmpty)
        ('标记更新已读', () => unawaited(_save(() => lib.markUpdatesRead(w)))),
      if (lib.hidden(w))
        ('恢复继续观看', () => unawaited(_save(() => lib.setHidden(w, false))))
      else if (lib.position(w) > Duration.zero || w.continuing)
        ('移出继续观看', () => unawaited(_save(() => lib.setHidden(w, true)))),
      if (w.online != null && lib.metadataChoices(w).isNotEmpty) ('影片资料', _metadataPicker),
      for (final (label, action) in WatchHub.of(lib).actions(w, index))
        (label, () => unawaited(WatchHub.of(lib).act(w, index, action))),
    ];
    if (choices.isEmpty) return;
    final selected = await _pick(_series ? _entry.label : '更多', choices.map((c) => c.$1).toList(), 0);
    if (!mounted || selected == null || _item != w) return;
    choices[selected].$2();
  }

  Future<void> _pickSeason() async {
    final seasons = _seasons.keys.toList()..sort();
    final chosen = await _pick('选择季', [for (final n in seasons) '第 $n 季'], seasons.indexOf(_season));
    if (!mounted || chosen == null || !_seasons.containsKey(seasons[chosen])) return;
    setState(() {
      _tiles.clear();
      _season = seasons[chosen];
      final resume = _item.online!.resumeIndex;
      _cursor = math.max(0, _entries.indexWhere((e) => e.index == resume));
      _findGaps();
      _lane = _DetailLane.episodes;
    });
  }

  Future<void> _pickSection() async {
    final sections = [for (var start = 0; start < _entries.length; start += _page) _section(start)];
    final selected = await _pick('选择集数', sections, _cursor ~/ _page);
    if (!mounted || selected == null || !_series || selected * _page >= _entries.length) return;
    setState(() {
      _cursor = selected * _page;
      if (!_grid) _beforeGrid = _rail ? _DetailLane.episodes : _DetailLane.overview;
      _lane = _DetailLane.numbers;
    });
  }

  Future<void> _pickVersion() async {
    final episode = _current;
    if (episode == null || episode.routes.isEmpty) return;
    final routes = episode.routes;
    final selected = await _pick(_series ? '${_entry.label} · 选择版本' : '选择版本', [
      '自动选择',
      for (var i = 0; i < routes.length; i++) CinemaQuality.versionLabel(routes[i], i),
    ], episode.pinned ? episode.route + 1 : 0);
    if (!mounted || selected == null || _current != episode) return;
    _play(selection: selected);
  }

  Future<void> _editSkip() async {
    final title = _item.online;
    final save = widget.onSkip;
    if (!_series || title == null || save == null || _pending) return;
    final member = widget.library.member;
    final values = await showDialog<(int, int)>(
      context: context,
      barrierColor: const Color(0x99000000),
      builder:
          (_) => _SkipEditor(
            intro: title.introSeconds,
            ending: title.endingSeconds,
            current: _position.inSeconds,
            save: (intro, ending) async {
              if (!mounted || widget.library.member != member || _item.online != title) {
                throw StateError('影片已更改');
              }
              await save(intro, ending);
            },
          ),
    );
    if (!mounted || values == null || widget.library.member != member) return;
    title
      ..introSeconds = values.$1
      ..endingSeconds = values.$2;
    _refresh();
  }

  void _menu() {
    if (_series && _entries.length > _page && (_overview || !_versions)) {
      unawaited(_pickSection());
    } else if (_versions) {
      unawaited(_pickVersion());
    } else if (_seasons.length > 1) {
      unawaited(_pickSeason());
    } else if (_series && widget.onSkip != null) {
      unawaited(_editSkip());
    } else if (_current != null) {
      unawaited(_pickVersion());
    } else {
      unawaited(_more());
    }
  }

  void _accept() {
    if (_onSynopsis) {
      _readSummary();
    } else if (_credits) {
      if (_lane == _DetailLane.cast) {
        unawaited(_actorDetails(_cast[_castIndex]));
      } else if (_lane == _DetailLane.related) {
        _selectRelated(_relatedIndex);
      } else {
        _informationActions[_infoIndex].tap();
      }
    } else if (_grid || _rail) {
      _play();
    } else {
      _actions[_button].tap();
    }
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (_pending) {
      if (event is KeyDownEvent && _backKeys.contains(event.logicalKey)) _back();
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent || event is KeyUpEvent && _selectKeys.contains(event.logicalKey)) {
      final held = event is KeyDownEvent && _selectKeys.contains(event.logicalKey);
      if (_pressed != held) setState(() => _pressed = held);
    }
    if (_hold.handle(
      event,
      onTap: _accept,
      onHold: () {
        if (!mounted || !_pressed) return;
        setState(() => _pressed = false);
        if (_credits || _onSynopsis) {
          _accept();
        } else if (_versions) {
          unawaited(_pickVersion());
        } else {
          _menu();
        }
      },
    )) {
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (_backKeys.contains(key)) {
      if (event is KeyDownEvent) _back();
    } else if (key == LogicalKeyboardKey.contextMenu) {
      if (event is KeyDownEvent) _menu();
    } else if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
      if (_onSynopsis) return KeyEventResult.handled;
      final change = key == LogicalKeyboardKey.arrowLeft ? -1 : 1;
      setState(() {
        if (_grid || _rail) {
          _cursor = (_cursor + change).clamp(0, _entries.length - 1);
        } else if (_lane == _DetailLane.cast) {
          _castIndex = (_castIndex + change).clamp(0, _cast.length - 1);
        } else if (_lane == _DetailLane.related) {
          _relatedIndex = (_relatedIndex + change).clamp(0, _related!.length - 1);
        } else if (_credits) {
          _infoIndex = (_infoIndex + change).clamp(0, _informationActions.length - 1);
        } else {
          _button = (_button + change).clamp(0, _actions.length - 1);
        }
      });
    } else if (key == LogicalKeyboardKey.arrowDown) {
      setState(() {
        if (_onSynopsis) {
          _focusSummary(false);
        } else if (_grid) {
          if ((_cursor ~/ _columns + 1) * _columns < _entries.length) {
            _cursor = math.min(_entries.length - 1, _cursor + _columns);
          }
        } else if (_overview && _series) {
          _lane = _DetailLane.episodes;
        } else if (!_credits) {
          _lane = _DetailLane.information;
        } else if (_lane == _DetailLane.information && _cast.isNotEmpty) {
          _lane = _DetailLane.cast;
        } else if (_related?.isNotEmpty ?? false) {
          _lane = _DetailLane.related;
        }
      });
    } else if (key == LogicalKeyboardKey.arrowUp) {
      if (_onSynopsis) return KeyEventResult.handled;
      if (_overview && _hasMoreText && event is KeyDownEvent) {
        setState(() => _focusSummary(true));
      } else if (!_overview) {
        setState(() {
          if (_grid && _cursor >= _columns) {
            _cursor -= _columns;
          } else {
            _up();
          }
        });
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _up() {
    if (_onSynopsis) return _focusSummary(false);
    _lane = switch (_lane) {
      _DetailLane.numbers => _beforeGrid,
      _DetailLane.related when _cast.isNotEmpty => _DetailLane.cast,
      _DetailLane.cast || _DetailLane.related => _DetailLane.information,
      _DetailLane.information when _series => _DetailLane.episodes,
      _ => _DetailLane.overview,
    };
    if (_overview) _button = 0;
  }

  void _cancelSelection() {
    _selection++;
    _cancelWait?.complete();
    _cancelWait = null;
    _pending = false;
  }

  void _back() {
    _cancelSelection();
    _hold.cancel();
    _pressed = false;
    if (_overview) {
      unawaited(Navigator.maybePop(context));
    } else {
      setState(_up);
    }
  }

  Widget _buttons() {
    final actions = _actions;
    _button = math.min(_button, actions.length - 1);
    return SizedBox(
      height: 42,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < actions.length; i++) ...[
              if (i != 0) const SizedBox(width: 14),
              ActionPill(
                icon: actions[i].icon,
                label: actions[i].label,
                iconOnly: i > 0 && (actions[i].label == '收藏' || actions[i].label == '更多' || actions[i].label == '已收藏'),
                focused: _overview && _button == i,
                pressed: _pressed && _overview && _button == i,
                primary: i == 0,
                onTap: actions[i].tap,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _episodeButton(int i) {
    if (i >= _entries.length) return const SizedBox.shrink();
    final focused = _grid && i == _cursor;
    final resume = !_grid && i == _cursor;
    if (focused && _pressed) return _buildEpisode(i, focused, resume, pressed: true);
    return _tiles.putIfAbsent((i, focused, resume), () => _buildEpisode(i, focused, resume));
  }

  Widget _buildEpisode(int i, bool focused, bool resume, {bool pressed = false}) {
    final entry = _entries[i];
    final episode = _item.online!.episodes[entry.index];
    final fg = focused ? ink : Colors.white;
    return Semantics(
      button: true,
      focused: focused,
      label: '${entry.label}，${episode.status}',
      child: GestureDetector(
        onTap: () {
          setState(() {
            _cursor = i;
            _lane = _DetailLane.numbers;
          });
          _play();
        },
        onLongPress: () {
          setState(() {
            _cursor = i;
            _lane = _DetailLane.numbers;
          });
          _menu();
        },
        child: TvLift(
          focused: focused,
          pressed: pressed,
          motion: widget.library.motion,
          scale: 1.07,
          radius: 12,
          rim: false,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              color:
                  focused
                      ? Colors.white
                      : resume
                      ? Colors.white24
                      : const Color(0x17ffffff),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Text(
                  entry.number?.toString() ?? entry.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type(entry.number == null ? 13 : 17, color: fg, bold: focused),
                ),
                if (episode.watched)
                  Positioned(right: 4, top: 4, child: Icon(TvIcons.check_rounded, size: 11, color: fg))
                else if (episode.progress > 0)
                  Positioned(bottom: 6, left: 13, right: 13, child: _Progress(episode.progress, color: fg)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _episodes() {
    if (_tileStart != _start) {
      _tileStart = _start;
      _tiles.clear();
    }
    final title = _item.online!;
    final key = '$_season.${_entry.number}';
    final hints = [
      if (_item.info['episode.$key'] case final label?) label,
      if (_item.info['summary.$key'] case final text?) text,
      if (title.introSeconds > 0) '跳片头 ${_stamp(Duration(seconds: title.introSeconds))}',
      if (title.endingSeconds > 0) '连播跳片尾 ${_stamp(Duration(seconds: title.endingSeconds))}',
    ];
    final resume = _current!.resume;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text('选集', style: type(19, bold: true)),
            if (_inventory!.catalogueLabel.isNotEmpty)
              Text('    ${_inventory!.collectionLabel}', style: type(14, color: muted)),
            if (_seasons.length > 1) Text('    第 $_season 季', style: type(14, color: muted)),
            if (_entries.length > _page) Text('    ${_section(_start)}', style: type(14, color: muted)),
            if (_missing != null)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 295),
                child: Text(
                  '    $_missing',
                  style: type(14, color: const Color(0xffffd1a4)),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            if (resume > Duration.zero) ...[
              const Spacer(),
              Text('已看 ${_stamp(resume)}', style: type(14, color: muted)),
            ],
          ],
        ),
        const SizedBox(height: 12),
        for (var start = _start; start < _start + _page && start < _entries.length; start += _columns) ...[
          SizedBox(
            height: 49,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var col = 0; col < _columns; col++) ...[
                  if (col > 0) const SizedBox(width: 9),
                  Expanded(child: _episodeButton(start + col)),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],
        if (hints.isNotEmpty)
          Text(hints.join('     '), maxLines: 1, overflow: TextOverflow.ellipsis, style: type(12, color: muted)),
      ],
    );
  }

  // Keep the original, translator-independent episode index for all actions.
  // A still is only accepted for an actual numbered slot in this season.
  Widget _episodeTile(int i) {
    final active = _rail && i == _cursor;
    if (active && _pressed) return _buildStill(i, active);
    if (_stills.length >= 24) _stills.removeWhere((key, _) => (key.$1 - _entry.index).abs() > 5);
    return _stills.putIfAbsent((_entries[i].index, active), () => _buildStill(i, active));
  }

  Widget _buildStill(int i, bool active) {
    final entry = _entries[i];
    final episode = _item.online!.episodes[entry.index];
    final key = '$_season.${entry.number}';
    final title = _item.info['episode.$key']?.trim() ?? '';
    final still = entry.number == null ? '' : _item.episodeStill(_season, entry.number!);
    final label = entry.number?.toString();
    final placeholder = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [Color.lerp(const Color(0xff304058), const Color(0xff423f55), i % 5 / 4)!, const Color(0xff191d26)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child:
              label == null
                  ? const Icon(TvIcons.play_circle_outline_rounded, color: muted, size: 31)
                  : Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type(31, color: const Color(0xffd9dfeb), bold: true),
                  ),
        ),
      ),
    );
    void select(bool menu) {
      setState(() {
        _lane = _DetailLane.episodes;
        _cursor = i;
      });
      if (menu) {
        _menu();
      } else {
        _play();
      }
    }

    return Semantics(
      label: '${entry.label}，${episode.status}',
      focused: active,
      button: true,
      child: GestureDetector(
        onTap: () => select(false),
        onLongPress: () => select(true),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 90,
              child: TvLift(
                focused: active,
                pressed: active && _pressed,
                motion: widget.library.motion,
                scale: 1.08,
                radius: 10,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (still.isNotEmpty) const ColoredBox(color: ink),
                      if (still.isEmpty)
                        placeholder
                      else
                        Image(
                          image: visualProvider(still, width: 320),
                          fit: BoxFit.contain,
                          filterQuality: FilterQuality.low,
                          excludeFromSemantics: true,
                          frameBuilder: (_, image, frame, sync) => frame == null ? placeholder : image,
                          errorBuilder: (_, _, _) => placeholder,
                        ),
                      if (episode.watched)
                        const Positioned(
                          right: 8,
                          bottom: 8,
                          child: CircleAvatar(
                            radius: 10,
                            backgroundColor: Colors.black54,
                            child: Icon(TvIcons.check_rounded, size: 16, color: Colors.white),
                          ),
                        )
                      else if (episode.progress > 0)
                        Positioned(left: 10, right: 10, bottom: 9, child: _Progress(episode.progress)),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 7),
            Text(
              [entry.label, if (title.isNotEmpty && title != entry.label) title].join('  '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type(12.5, bold: active, color: active ? Colors.white : muted),
            ),
          ],
        ),
      ),
    );
  }

  String get _episodeHints {
    final key = '$_season.${_entry.number}';
    final t = _item.online!;
    return [
      if (_item.info['summary.$key'] case final note?) note,
      if (t.introSeconds > 0) '跳片头 ${_stamp(Duration(seconds: t.introSeconds))}',
      if (t.endingSeconds > 0) '连播跳片尾 ${_stamp(Duration(seconds: t.endingSeconds))}',
    ].join('    ');
  }

  Widget _episodeStrip() {
    final count = _inventory!;
    final railLabel = _seasons.length > 1 || _season > 1 ? '第 $_season 季' : '剧集';
    final resume = _current!.resume;
    final hints = _episodeHints;
    final countVisible = count.catalogueLabel.isNotEmpty && !count.complete;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(railLabel, style: type(16, bold: true)),
            const SizedBox(width: 12),
            if (countVisible) Text(count.collectionLabel, style: type(12, color: muted)),
            if (_missing != null)
              Flexible(
                child: Text(
                  '  ·  $_missing',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type(14, color: const Color(0xffffd1a4)),
                ),
              ),
            if (_rail && resume > Duration.zero) ...[
              const Spacer(),
              Text('已看 ${_stamp(resume)}', style: type(12, color: muted)),
            ],
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 130,
          child: RowWindow(
            key: ValueKey('episodes.${widget.item.id}.$_season'),
            first: math.max(0, _cursor - 4),
            total: _entries.length,
            visible: 5,
            axis: Axis.horizontal,
            stride: 180,
            spacing: 20,
            bleed: 10,
            motion: widget.library.motion,
            rowBuilder: _episodeTile,
          ),
        ),
        if (hints.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(hints, maxLines: 2, overflow: TextOverflow.ellipsis, style: type(14, color: muted)),
        ],
      ],
    );
  }

  List<Work> _similar({String? person}) {
    final lib = widget.library;
    if (widget.onRelated == null || lib.kids) return const [];
    final cast = person == null ? _cast.toSet() : {person};
    final director = _item.info['director']?.trim() ?? '';
    if (cast.isEmpty && director.isEmpty) return const [];
    final seen = {_item.displayTitle};
    return lib.shelfWorks
        .where((w) {
          if (w.id == _item.id || w.isMusic || lib.hidden(w) || seen.contains(w.displayTitle)) return false;
          if ((person == null && director.isNotEmpty && w.info['director']?.trim() == director) ||
              w.castNames.any(cast.contains)) {
            return seen.add(w.displayTitle);
          }
          return false;
        })
        .take(16)
        .toList();
  }

  void _selectRelated(int index) {
    final work = _related?.elementAtOrNull(index);
    if (work == null || widget.library.kids) return;
    final resolved = widget.library.resolve(work);
    if (resolved == null || widget.library.hidden(resolved)) return;
    setState(() {
      _relatedIndex = index;
      _lane = _DetailLane.related;
    });
    widget.onRelated?.call(resolved);
  }

  Future<void> _openRelated(String heading, List<Work> items) async {
    final current = _item;
    final selected = await _pick(heading, [
      for (final w in items) [w.displayTitle, if (w.year > 0) '${w.year}'].join(' · '),
    ], 0);
    if (!mounted || _item != current || selected == null) return;
    final item = widget.library.resolve(items[selected]);
    if (item != null && !widget.library.kids && !widget.library.hidden(item)) widget.onRelated?.call(item);
  }

  String _actorLabel(String actor) {
    final part = _item.characterFor(actor);
    return part.isEmpty ? actor : '$actor  ·  饰 $part';
  }

  Future<void> _actorDetails(String actor) async {
    final others = _similar(person: actor);
    if (others.isNotEmpty) {
      await _openRelated('${_actorLabel(actor)} · 其他作品', others);
    } else {
      await _read(
        actor,
        [
          _item.displayTitle,
          if (_item.characterFor(actor).isNotEmpty) '饰  ${_item.characterFor(actor)}',
          if (_item.year > 0) '${_item.year}',
          if (_item.info['director'] case final director?) '导演    $director',
        ].join('\n\n'),
      );
    }
  }

  String get _aboutText {
    final lines = [
      if (_item.summary.isNotEmpty) _item.summary,
      [
        if (_item.year > 0) '${_item.year}',
        if (_item.info['region'] case final region?) region,
        if (_item.genre.isNotEmpty && !const {'网盘', '本地', '在线', '其他'}.contains(_item.genre)) _item.genre,
        if (_item.edition.isNotEmpty) _item.edition,
        if (_item.info['language'] case final lang?) lang,
        if (_item.ratingLabel.isNotEmpty) _item.ratingLabel,
        if (_inventory != null) _inventory!.collectionLabel,
      ].join('  ·  '),
      if (_item.info['director'] case final director?) '导演    $director',
      if (_cast.isNotEmpty) '演员    ${_cast.join("、")}',
      if (_item.info['check'] case final checked?) checked,
    ].where((line) => line.trim().isNotEmpty);
    return lines.isEmpty ? '暂无更多资料' : lines.join('\n\n');
  }

  Future<void> _read(String heading, String body) =>
      showCinemaReading(context, heading, body, motion: widget.library.motion);

  List<_Action> get _informationActions {
    final related = _related ??= _similar();
    return [
      (
        label: _item.summary.isEmpty ? '详细信息' : '完整资料',
        icon: TvIcons.info_outline_rounded,
        tap: () => unawaited(_read(_item.displayTitle, _aboutText)),
      ),
      if (_previewIndex case final i? when i != _index)
        (label: '预告片', icon: TvIcons.movie_outlined, tap: () => unawaited(_run(() => widget.onPlay(i, null)))),
      if (related.isNotEmpty)
        (label: '相关作品', icon: TvIcons.video_library_outlined, tap: () => unawaited(_openRelated('同导演或演员的作品', related))),
      if (_item.online != null && widget.library.metadataChoices(_item).isNotEmpty)
        (label: '影片资料', icon: TvIcons.photo_library_outlined, tap: _metadataPicker),
    ];
  }

  Widget _person(int i) {
    final name = _cast[i];
    final photo = _item.actorPhoto(name);
    final active = _lane == _DetailLane.cast && i == _castIndex;
    final fallback = ColoredBox(
      color: const Color(0xff333b4c),
      child: Center(
        child:
            name.characters.length == 1
                ? const Icon(TvIcons.person_rounded, size: 38, color: muted)
                : Text(name.characters.take(1).toString(), style: type(31, bold: true)),
      ),
    );
    return Semantics(
      label: name,
      button: true,
      focused: active,
      child: GestureDetector(
        onTap: () => unawaited(_actorDetails(name)),
        child: Column(
          children: [
            SizedBox.square(
              dimension: 90,
              child: TvLift(
                radius: 45,
                scale: 1.08,
                focused: active,
                motion: widget.library.motion,
                pressed: active && _pressed,
                shadow: false,
                child: ClipOval(
                  child:
                      photo.isEmpty
                          ? fallback
                          : Image(
                            image: visualProvider(photo, width: 204),
                            fit: BoxFit.cover,
                            alignment: const Alignment(0, -.5),
                            frameBuilder: (_, image, frame, _) => frame == null ? fallback : image,
                            errorBuilder: (_, _, _) => fallback,
                          ),
                ),
              ),
            ),
            const SizedBox(height: 9),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: type(11.5, bold: active, color: active ? Colors.white : muted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _information() {
    final actions = _informationActions;
    _infoIndex = _infoIndex.clamp(0, actions.length - 1);
    final focused = _lane == _DetailLane.information;
    final matches = _related!;
    _relatedIndex = _relatedIndex.clamp(0, math.max(0, matches.length - 1));
    final label = _item.summary.isNotEmpty ? _item.summary : _aboutText;
    final hasRows = _cast.isNotEmpty || matches.isNotEmpty;
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          left: 0,
          top: hasRows ? 30 : 122,
          width: 620,
          child: IgnorePointer(
            ignoring: !focused,
            child: ExcludeSemantics(
              excluding: !focused,
              child: TvTween(
                value: focused ? 0 : -178,
                duration: _motion ? TvLift.enter : Duration.zero,
                builder: (_, dy, child) => Transform.translate(offset: Offset(0, dy), child: child),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_item.displayTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: type(24, bold: true)),
                    const SizedBox(height: 9),
                    if (label.isNotEmpty)
                      Text(
                        label,
                        maxLines: hasRows ? 2 : 6,
                        overflow: TextOverflow.ellipsis,
                        style: type(14, color: const Color(0xffe4e7ee)).copyWith(height: 1.32),
                      ),
                    const SizedBox(height: 17),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final (i, action) in actions.indexed) ...[
                          if (i != 0) const SizedBox(width: 14),
                          ActionPill(
                            icon: action.icon,
                            label: action.label,
                            focused: focused && i == _infoIndex,
                            pressed: _pressed && focused && i == _infoIndex,
                            onTap: action.tap,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (_cast.isNotEmpty)
          Positioned(
            left: 0,
            right: 0,
            top: 183,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text('演员阵容', style: type(16, bold: true)),
                    if (_lane == _DetailLane.cast &&
                        (_item.characterFor(_cast[_castIndex]).isNotEmpty ||
                            _cast[_castIndex].characters.length > 8)) ...[
                      const SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          _actorLabel(_cast[_castIndex]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: type(14, color: muted),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 130,
                  child: RowWindow(
                    axis: Axis.horizontal,
                    first: math.max(0, _castIndex - 6),
                    total: _cast.length,
                    visible: 7,
                    stride: 118,
                    spacing: 28,
                    bleed: 10,
                    motion: widget.library.motion,
                    rowBuilder: _person,
                  ),
                ),
              ],
            ),
          ),
        if (matches.isNotEmpty)
          Positioned(
            left: 0,
            right: 0,
            top: _cast.isEmpty ? 183 : 350,
            child: Shelf(
              label: '你可能也喜欢',
              items: matches,
              library: widget.library,
              selected: _lane == _DetailLane.related ? _relatedIndex : -1,
              cursor: _relatedIndex,
              home: true,
              motion: _motion,
              pressed: _pressed,
              onOpen: _selectRelated,
            ),
          ),
      ],
    );
  }

  Widget _summary() {
    final count = _inventory;
    final where = widget.library.resumeLabel(_item);
    final facts = [
      if (where.isNotEmpty && (_position > Duration.zero || _item.continuing)) where,
      if (_item.year > 0) '${_item.year}',
      ..._item.genre
          .split(' / ')
          .map((v) => v.trim())
          .where((v) => v.isNotEmpty && !const {'网盘', '在线', '本地', '其他'}.contains(v))
          .take(2),
      if (count != null) count.catalogueLabel.isEmpty ? count.collectionLabel : count.catalogueLabel,
      if (_item.ratingLabel.isNotEmpty) _item.ratingLabel,
      if (where.isEmpty && !_series && _position > Duration.zero) '已看 ${_stamp(_position)}',
    ].join('   ·   ');
    final text = _item.summary;
    final style = type(TvType.body, color: const Color(0xffe4e7ee)).copyWith(height: 1.35);
    // Match the preview's actual text metrics, including the TV's large type
    // mode. Cache this with the hero so a horizontal key does not re-layout it.
    final measure = TextPainter(
      text: TextSpan(text: text, style: style),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
      maxLines: _previewLines,
    );
    try {
      measure.layout(maxWidth: _previewWidth);
      _hasMoreText = measure.didExceedMaxLines;
    } finally {
      measure.dispose();
    }
    if (_onSynopsis && !_hasMoreText) _lane = _DetailLane.overview;
    return RepaintBoundary(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FilmMark(_item, width: 390),
          if (facts.isNotEmpty) ...[
            const SizedBox(height: 9),
            Text(
              facts,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type(13, bold: true, color: const Color(0xffe3e5eb)),
            ),
          ],
          if (text.isNotEmpty) ...[
            const SizedBox(height: 8),
            GestureDetector(
              onTap: _hasMoreText ? _readSummary : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: _previewWidth,
                    child: Text(text, maxLines: _previewLines, overflow: TextOverflow.fade, style: style),
                  ),
                  if (_hasMoreText) ...[
                    const SizedBox(height: 7),
                    Semantics(
                      button: true,
                      focused: _onSynopsis,
                      child: TvGlass(
                        key: const ValueKey('read-synopsis'),
                        radius: 17,
                        bright: _onSynopsis,
                        tint: _onSynopsis ? Colors.white : const Color(0x71363a43),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                        child: Text(
                          '展开简介',
                          style: type(TvType.caption, bold: true, color: _onSynopsis ? ink : Colors.white),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _moreHint() => GestureDetector(
    onTap: () => setState(() => _lane = _DetailLane.information),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(_cast.isEmpty ? '关于本片' : '演员与更多信息', style: type(15, bold: true, color: muted)),
        const SizedBox(width: 5),
        const Icon(TvIcons.keyboard_arrow_down_rounded, size: 24, color: muted),
      ],
    ),
  );

  Widget _body() {
    if (_credits) {
      return Stack(
        fit: StackFit.expand,
        children: [
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x87090b10), Color(0xf5090b10), ink],
                stops: [0, .45, .92],
              ),
            ),
          ),
          Positioned.fill(
            left: 40,
            right: 40,
            child: TvTween(
              key: const ValueKey('information'),
              duration: _motion ? TvLift.enter : Duration.zero,
              begin: 32,
              value: 0,
              builder: (_, dy, child) => Transform.translate(offset: Offset(0, dy), child: child),
              child: _information(),
            ),
          ),
        ],
      );
    }
    if (_grid) {
      return Stack(
        fit: StackFit.expand,
        children: [
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x96090b10), Color(0xd9090b10), Color(0xf1090b10)],
                stops: [0, .34, 1],
              ),
            ),
          ),
          Positioned(
            left: 48,
            right: 48,
            top: 115,
            child: Text(_item.displayTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: type(26, bold: true)),
          ),
          Positioned(left: 48, right: 48, top: 183, child: _episodes()),
        ],
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_rail)
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x00090b10), Color(0xc8090b10), ink],
                stops: [.12, .49, .92],
              ),
            ),
          ),
        Positioned(
          left: 40,
          width: _previewWidth,
          bottom: _series ? 271 : 222,
          child: TvTween(
            value: _rail ? 1 : 0,
            duration: _motion ? TvLift.leave : Duration.zero,
            child: _metadata ??= _summary(),
            builder:
                (_, t, child) => Transform.translate(
                  offset: Offset(0, -99 * t),
                  child: Transform.scale(alignment: Alignment.topLeft, scale: 1 - .15 * t, child: child),
                ),
          ),
        ),
        Positioned(
          left: 40,
          width: 565,
          top: _series ? 295 : 344,
          child: TvTween(
            value: _rail ? 1 : 0,
            duration: _motion ? TvLift.leave : Duration.zero,
            child: IgnorePointer(ignoring: _rail, child: _buttons()),
            builder:
                (_, t, child) =>
                    t >= 1
                        ? const SizedBox.shrink()
                        : Transform.translate(
                          offset: Offset(0, -110 * t),
                          child: Opacity(opacity: (1 - t * 1.8).clamp(0.0, 1.0), child: child),
                        ),
          ),
        ),
        if (_series)
          Positioned.fill(
            key: const ValueKey('episode-viewport'),
            left: 40,
            right: 40,
            child: TvTween(
              duration: _motion ? TvLift.leave : Duration.zero,
              value: _rail ? 206 : 382,
              builder: (_, dy, child) => Transform.translate(offset: Offset(0, dy), child: child),
              child: _episodeStrip(),
            ),
          ),
        if (_rail || !_series) Positioned(left: 40, bottom: 44, child: _moreHint()),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final route = _motion ? ModalRoute.of(context)?.animation : null;
    final controls = _body();
    Widget surface = Stack(
      fit: StackFit.expand,
      children: [
        CinemaHero(
          item: widget.item,
          enabled: _motion,
          detail: true,
          child: _rail || _credits ? _compactBackground : _background,
        ),
        if (route == null)
          controls
        else
          SlideTransition(
            position: route
                .drive(CurveTween(curve: const Interval(.1, 1, curve: Curves.easeOutCubic)))
                .drive(Tween<Offset>(begin: const Offset(0, .055), end: Offset.zero)),
            child: controls,
          ),
      ],
    );
    // A rectangular clip reveals the opaque surface without allocating a
    // second full-screen alpha layer on every animation frame.
    if (route != null) surface = ClipRect(clipper: _DetailReveal(route), child: surface);
    return VoiceSurface(
      capture: () {
        if (_lane == _DetailLane.related) {
          final items = _related ?? const <Work>[];
          return VoiceTarget(work: items.elementAtOrNull(_relatedIndex), items: List.unmodifiable(items));
        }
        return VoiceTarget(work: _item, episodeIndex: (_grid || _rail) && _series ? _index : null);
      },
      child: PopScope(
        canPop: _overview,
        onPopInvokedWithResult: (didPop, result) {
          _cancelSelection();
          if (!didPop && mounted && !_overview) setState(_up);
        },
        child: Material(
          type: MaterialType.transparency,
          child: Focus(
            autofocus: true,
            onKeyEvent: _key,
            onFocusChange: (value) {
              if (!value) {
                _hold.cancel();
                if (_pressed && mounted) setState(() => _pressed = false);
              }
            },
            child: surface,
          ),
        ),
      ),
    );
  }
}

class _DetailReveal extends CustomClipper<Rect> {
  _DetailReveal(this.clock) : super(reclip: clock);
  final Animation<double> clock;
  @override
  Rect getClip(Size size) {
    final t = Curves.easeOutCubic.transform(clock.value.clamp(0, 1));
    return Rect.fromLTWH(0, size.height * (1 - t), size.width, size.height * t);
  }

  @override
  bool shouldReclip(_DetailReveal oldClipper) => clock != oldClipper.clock;
}

Future<void> showCinemaReading(BuildContext context, String heading, String body, {bool motion = true}) =>
    showDialog<void>(
      context: context,
      barrierColor: const Color(0x99000000),
      builder: (_) => _Reading(heading, body, motion),
    );

class _Reading extends StatefulWidget {
  const _Reading(this.heading, this.text, this.motion);
  final String heading, text;
  final bool motion;
  @override
  State<_Reading> createState() => _ReadingState();
}

class _ReadingState extends State<_Reading> {
  final _scroll = ScrollController();
  double _target = 0;
  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    final k = event.logicalKey;
    if (_selectKeys.contains(k) || _backKeys.contains(k)) {
      if (event is KeyDownEvent) Navigator.pop(context);
    } else if (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.arrowUp) {
      if (event is! KeyUpEvent && _scroll.hasClients) {
        _target = (_target + (k == LogicalKeyboardKey.arrowDown ? 96 : -96)).clamp(
          0.0,
          _scroll.position.maxScrollExtent,
        );
        if (!widget.motion || MediaQuery.disableAnimationsOf(context)) {
          _scroll.jumpTo(_target);
        } else {
          unawaited(_scroll.animateTo(_target, duration: TvLift.enter, curve: TvLift.easing));
        }
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Dialog(
    backgroundColor: Colors.transparent,
    elevation: 0,
    child: Focus(
      autofocus: true,
      onKeyEvent: _key,
      child: SizedBox(
        width: 560,
        child: TvGlass(
          tint: const Color(0xf0171920),
          padding: const EdgeInsets.all(25),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.heading, style: type(23, bold: true), maxLines: 2, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 14),
              Flexible(
                child: Scrollbar(
                  controller: _scroll,
                  thumbVisibility: true,
                  child: SingleChildScrollView(
                    controller: _scroll,
                    padding: const EdgeInsets.only(right: 12),
                    child: Text(widget.text, style: type(16, color: const Color(0xffe3e5eb)).copyWith(height: 1.5)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Debounce only the speculative work. Opening details never waits for this
/// timer. It subscribes to the same in-flight load or paints a hot plate.
class CinemaDetailPreloader with WidgetsBindingObserver {
  Timer? _timer;
  bool _observing = false;
  _ScenePlate? _requested;
  void schedule(BuildContext context, LivingLibrary library, Work item) {
    cancel();
    if (const bool.fromEnvironment('FLUTTER_TEST')) return;
    if (!_observing) {
      _observing = true;
      WidgetsBinding.instance.addObserver(this);
    }
    final member = library.member;
    _timer = Timer(const Duration(milliseconds: 230), () {
      if (!context.mounted || library.member != member || ModalRoute.of(context)?.isCurrent == false) return;
      final config = createLocalImageConfiguration(context);
      _requested = _ScenePlate.acquire(item, member, config);
      void preload(String path, int width) {
        if (path.isEmpty) return;
        unawaited(precacheImage(visualProvider(path, width: width), context, onError: (_, _) {}));
      }

      preload(item.clearLogo, 864);
      final title = item.online;
      if (title == null || !title.series || title.episodes.isEmpty) return;
      final first = math.max(0, title.resumeIndex - 4);
      for (final ep in title.episodes.skip(first).take(5)) {
        final slot = EpisodeInventory.numberOf(ep.name);
        if (slot != null) preload(item.episodeStill(slot.season, slot.number), 320);
      }
    });
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
    _requested?.cancelUnused();
    _requested = null;
  }

  @override
  void didHaveMemoryPressure() {
    cancel();
    _ScenePlate.clear();
  }

  void dispose() {
    if (_observing) WidgetsBinding.instance.removeObserver(this);
    _observing = false;
    didHaveMemoryPressure();
  }
}

/// Keep two plates (under 16 MiB at 1080p), keyed by member, work and every
/// source slot. Views own cloned image handles. An eviction never invalidates
/// a live or reversing route, and never retains the underlying Work object.
typedef _PlateKey = (String, String, String, String, String, int);

class _ScenePlate {
  _ScenePlate(this.key);

  // The same two-entry bound owns both the full and shelf variants. The
  // second pass runs at idle. On memory pressure only visible clones survive.
  ui.Image? _shelf;
  bool _shelfRequested = false;
  void prepareShelf() {
    if (_closed || _shelf != null) return;
    _shelfRequested = true;
    final image = _image;
    if (image != null && !_framed) _shelf = shelfImage(image);
  }

  static ui.Image shelfImage(ui.Image source) {
    const area = Rect.fromLTWH(0, 0, 960, 540);
    const fade = Rect.fromLTWH(0, 96, 960, 239);
    const gradient = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Color(0x00040508), ink],
    );
    final recorder = ui.PictureRecorder();
    final scale = source.width / 960;
    final canvas = Canvas(recorder)..scale(scale);
    paintImage(canvas: canvas, rect: area, image: source, fit: BoxFit.fill, filterQuality: FilterQuality.low);
    canvas.drawRect(fade, Paint()..shader = gradient.createShader(fade));
    final picture = recorder.endRecording();
    try {
      return picture.toImageSync(source.width, (335 * scale).round());
    } finally {
      picture.dispose();
    }
  }

  static const frame = Rect.fromLTWH(510, 0, 414, 404);
  final int _started = TvMotion.beginImage();
  final _PlateKey key;
  static final _recent = <_PlateKey, _ScenePlate>{};
  final Set<VoidCallback> _watchers = {};
  ui.Image? _image;
  ImageStream? _stream;
  ImageStreamListener? _listener;
  bool _closed = false;
  bool _framed = false;

  static _ScenePlate acquire(Work item, String member, ImageConfiguration config) {
    // Bundled films have a separate full-size hero. Resolve the same
    // AssetImage as Home instead of upscaling the shelf thumbnail.
    final banner =
        item.online == null && !item.isMusic && item.image.startsWith('assets/living/')
            ? heroProvider(item.image).assetName
            : item.backdrop;
    final key = (member, item.id, banner, item.posterArt, item.landscape, item.displayTitle.hashCode);
    final cached = _recent.remove(key);
    final entry = _recent[key] = cached ?? _ScenePlate(key);
    if (_recent.length > 2) {
      _recent.remove(_recent.keys.first)!._evict();
    }
    if (cached == null) entry._resolve(config);
    return entry;
  }

  static void clear() {
    final entries = _recent.values.toList();
    _recent.clear();
    for (final e in entries) {
      e._evict();
    }
  }

  void cancelUnused() {
    if (_image != null || _watchers.isNotEmpty) return;
    if (identical(_recent[key], this)) _recent.remove(key);
    _evict();
  }

  void _evict() {
    if (_watchers.isNotEmpty && _image == null) return;
    _closed = true;
    _detach();
    _shelf?.dispose();
    _shelf = null;
    _image?.dispose();
    _image = null;
  }

  void _detach() {
    if (_listener case final listener?) _stream?.removeListener(listener);
    _stream = null;
    _listener = null;
  }

  void _resolve(ImageConfiguration config) {
    final options = [
      if (key.$3.isNotEmpty) (key.$3, 1920, true),
      if (key.$4.isNotEmpty) (key.$4, 512, false),
      if (key.$5.isNotEmpty && key.$5 != key.$3) (key.$5, 768, false),
    ];
    void attempt(int i) {
      if (_closed) return;
      if (i >= options.length) {
        if (identical(_recent[key], this)) _recent.remove(key);
        return;
      }
      final (url, width, wide) = options[i];
      final provider =
          wide && url.startsWith('assets/living/hero-') ? AssetImage(url) : visualProvider(url, width: width);
      final stream = _stream = provider.resolve(config);
      final listener =
          _listener = ImageStreamListener(
            (info, _) {
              try {
                if (_closed || !identical(stream, _stream)) return;
                _detach();
                if (wide && !_suitable(info.image) && i + 1 < options.length) {
                  attempt(i + 1);
                } else {
                  _compose(info.image, wide);
                }
              } finally {
                info.dispose();
              }
            },
            onError: (_, _) {
              if (_closed || !identical(stream, _stream)) return;
              _detach();
              attempt(i + 1);
            },
          );
      stream.addListener(listener);
    }

    attempt(0);
  }

  bool _suitable(ui.Image source) {
    final ratio = source.width / source.height;
    // Only the curated 1440 x 590 banner set uses this extra-wide crop.
    if (key.$3.startsWith('assets/living/hero-') && source.width == 1440 && source.height == 590) return true;
    return source.width >= 1280 && ratio >= 1.58 && ratio <= 2.02;
  }

  void _compose(ui.Image source, bool wide) {
    const rect = Rect.fromLTWH(0, 0, 960, 540);
    final recorder = ui.PictureRecorder();
    _framed = !wide || !_suitable(source);
    // Preserve the complete 1920-wide master. For 720p stills avoid
    // allocating a second, upscaled 1080p texture. An inset poster needs
    // only the right-hand artwork and the glow, not 2M pixels of ink.
    final bounds = _framed ? frame : rect;
    final scale = _framed ? 2.0 : math.min(2.0, source.width / rect.width);
    final canvas =
        Canvas(recorder)
          ..scale(scale)
          ..translate(-bounds.left, -bounds.top);
    canvas.drawColor(ink, BlendMode.src);
    final ratio = source.width / source.height;
    if (!_framed) {
      paintImage(canvas: canvas, rect: rect, image: source, fit: BoxFit.cover, filterQuality: FilterQuality.low);
      const edge = LinearGradient(
        colors: [Color(0xdd090b10), Color(0xa0090b10), Color(0x00090b10)],
        stops: [0, .31, .76],
      );
      const bottom = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0x00090b10), Color(0x44090b10), Color(0xf4090b10), ink],
        stops: [.26, .53, .91, 1],
      );
      canvas.drawRect(rect, Paint()..shader = edge.createShader(rect));
      canvas.drawRect(rect, Paint()..shader = bottom.createShader(rect));
    } else {
      // A portrait is an object on the stage, never a stretched backdrop.
      // The ambient colour resolves to ink on every edge. This lets the
      // same texture move between the full and compact stage without a
      // second decode, recapture or a visible rectangular seam.
      const glow = RadialGradient(center: Alignment(.49, -.26), radius: .366, colors: [Color(0xff62574c), ink]);
      canvas.drawRect(rect, Paint()..shader = glow.createShader(rect));
      final panel = ratio < 1 ? const Rect.fromLTWH(604, 43, 220, 310) : const Rect.fromLTWH(521, 78, 386, 247);
      final size =
          applyBoxFit(BoxFit.contain, Size(source.width.toDouble(), source.height.toDouble()), panel.size).destination;
      final artwork = Alignment.center.inscribe(size, panel);
      canvas.save();
      canvas.clipRRect(RRect.fromRectAndRadius(artwork, const Radius.circular(11)));
      paintImage(canvas: canvas, rect: artwork, image: source, fit: BoxFit.contain, filterQuality: FilterQuality.low);
      canvas.restore();
    }
    final picture = recorder.endRecording();
    try {
      // Keep the composited plate on the GPU. An asynchronous readback of
      // the 1080p image can stall focus movement on this TV for ~100 ms.
      final image = picture.toImageSync((bounds.width * scale).round(), (bounds.height * scale).round());
      if (_closed) {
        image.dispose();
        return;
      }
      _image = image;
      if (_shelfRequested) prepareShelf();
      TvMotion.readyImage(_started);
      for (final notify in _watchers.toList()) {
        notify();
      }
      if (!identical(_recent[key], this)) _evict();
    } on Object {
      if (identical(_recent[key], this)) _recent.remove(key);
    } finally {
      picture.dispose();
    }
  }
}

// Home uses the same bounded, precomposed stills as detail. A cached plate is
// a single opaque texture. Late completions never overwrite a newer selection.
class FeatureScene extends StatefulWidget {
  const FeatureScene({
    super.key,
    required this.item,
    required this.member,
    required this.motion,
    this.compact = false,
    this.shelf = false,
    this.onInk = false,
  });
  final bool onInk;
  final bool shelf;
  final Work item;
  final String member;
  final bool motion;
  final bool compact;
  @override
  State<FeatureScene> createState() => _FeatureSceneState();

  /// Called only after focus has settled. A displayed picture and an
  /// in-flight resolve are shared with details. Cancelling speculative work
  /// cannot tear down a picture a mounted view is still waiting for.
  static VoidCallback prewarm(BuildContext context, String member, Work item) {
    if (!context.mounted || const bool.fromEnvironment('FLUTTER_TEST')) return () {};
    final plate = _ScenePlate.acquire(item, member, createLocalImageConfiguration(context));
    plate.prepareShelf();
    return plate.cancelUnused;
  }
}

class _FeatureSceneState extends State<FeatureScene> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _fade;
  ui.Image? _current, _before;
  // Keep the original full-quality master for the hero. Only home browsing
  // needs a shorter plate and a vertical fade. Compose once per visible image,
  // not on every focus, press, row slide or cross-fade frame.
  ui.Image? _compactFront, _compactBack;
  void _releaseShelf() {
    _compactFront?.dispose();
    _compactBack?.dispose();
    _compactFront = _compactBack = null;
  }

  ui.Image _compact(ui.Image source) {
    // A late resolve can leave the previous image mounted during a fade.
    // A cached shelf variant must belong to the exact front texture.
    final scene = _load;
    if (scene != null && (scene._image?.isCloneOf(source) ?? false)) {
      scene.prepareShelf();
      final baked = scene._shelf;
      if (baked != null) return baked.clone();
    }
    return _ScenePlate.shelfImage(source);
  }

  bool _framed = false, _previousFramed = false;
  _ScenePlate? _load;
  Timer? _timeout;
  bool _animate = false;
  bool _initialized = false;
  @override
  void initState() {
    super.initState();
    _fade = AnimationController(
      vsync: this,
      value: 1,
      duration: const Duration(milliseconds: 210),
      animationBehavior: AnimationBehavior.preserve,
    )..addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted && _before != null) {
        setState(() {
          _before!.dispose();
          _before = null;
          _compactBack?.dispose();
          _compactBack = null;
        });
      }
    });
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _animate = widget.motion && !MediaQuery.disableAnimationsOf(context);
    if (!_animate && _fade.isAnimating) _fade.value = 1;
    if (!_initialized) {
      _initialized = true;
      _resolve();
    }
  }

  @override
  void didHaveMemoryPressure() {
    _ScenePlate.clear();
  }

  @override
  void didUpdateWidget(FeatureScene old) {
    super.didUpdateWidget(old);
    _animate = widget.motion && !MediaQuery.disableAnimationsOf(context);
    if (old.shelf != widget.shelf) _releaseShelf();
    final a = widget.item, b = old.item;
    if (!_animate || !TvMotion.dissolve) _fade.value = 1;
    if (widget.member != old.member) {
      _detach();
      _clear();
      _resolve();
    } else if (a.id != b.id || a.backdrop != b.backdrop || a.posterArt != b.posterArt || a.landscape != b.landscape) {
      _detach();
      if (!_animate || !TvMotion.dissolve || _current == null) {
        _clear();
        _resolve();
      } else {
        // The Home cursor already coalesces repeated keys. Let the image
        // and title settle together. A cache hit may cancel the timer inline.
        _timeout = Timer(const Duration(milliseconds: 180), () {
          if (mounted) setState(_clear);
        });
        _resolve();
      }
    }
  }

  void _resolve() {
    if (!mounted) return;
    final plate = _load = _ScenePlate.acquire(widget.item, widget.member, createLocalImageConfiguration(context));
    if (plate._image == null) {
      plate._watchers.add(_ready);
    } else {
      _ready();
    }
  }

  void _ready() {
    final scene = _load;
    if (!mounted || scene == null || scene._image == null) return;
    scene._watchers.remove(_ready);
    _timeout?.cancel();
    final animate = _current != null && _animate && TvMotion.dissolve;
    setState(() {
      _before?.dispose();
      _compactBack?.dispose();
      _compactBack = animate ? _compactFront : null;
      if (!animate) _compactFront?.dispose();
      _compactFront = null;
      _previousFramed = _framed;
      _framed = scene._framed;
      _before = animate ? _current : null;
      if (!animate) _current?.dispose();
      _current = scene._image!.clone();
    });
    if (animate) {
      _fade.forward(from: 0);
    } else {
      _fade.value = 1;
    }
  }

  void _clear() {
    _releaseShelf();
    _before?.dispose();
    _before = null;
    _current?.dispose();
    _current = null;
  }

  void _detach() {
    _timeout?.cancel();
    _load?._watchers.remove(_ready);
    _load?.cancelUnused();
    _load = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _detach();
    _clear();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_current == null) {
      return const DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(center: Alignment(.55, -.55), radius: 1.2, colors: [Color(0xff293a52), ink]),
        ),
      );
    }
    // A stable full-bleed master goes straight to the compositor. Never
    // animate the compact inset scale on wide artwork or paint ink behind
    // a texture that already covers every pixel of the viewport.
    if (!_framed && (_before == null || !_previousFramed)) {
      if (widget.shelf) {
        return Stack(
          children: [
            Positioned(
              left: 0,
              top: 0,
              right: 0,
              height: 335,
              child: RepaintBoundary(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (_before != null) _texture(_compactBack ??= _ScenePlate.shelfImage(_before!), null),
                    _texture(_compactFront ??= _compact(_current!), _before == null ? null : _fade),
                  ],
                ),
              ),
            ),
          ],
        );
      }
      final front = _texture(_current, _before == null ? null : _fade);
      return RepaintBoundary(
        child: _before == null ? front : Stack(fit: StackFit.expand, children: [_texture(_before, null), front]),
      );
    }
    final framed = TvTween(
      value: widget.compact ? 1 : 0,
      duration: _animate ? const Duration(milliseconds: 230) : Duration.zero,
      builder: (context, value, _) {
        Widget texture(ui.Image? image, bool framed, Animation<double>? fade) {
          final raw = _texture(image, fade);
          if (!framed) return raw;
          const frame = _ScenePlate.frame;
          // Full poster y=43..353, compact y=16..233. Both use the same
          // clipped texture at its original pixel density.
          final scale = 1 - value * .30;
          final x = 714 + (frame.left - 714) * scale;
          final y = -47 + (frame.top + 47) * scale;
          return Positioned(left: x, top: y, width: frame.width * scale, height: frame.height * scale, child: raw);
        }

        return Stack(
          fit: StackFit.expand,
          children: [
            if (_before != null)
              texture(_before, _previousFramed, _framed && !_previousFramed ? ReverseAnimation(_fade) : null),
            texture(_current, _framed, _before == null ? null : _fade),
          ],
        );
      },
    );
    // Home already has an opaque ink surface. Avoid a second full-screen
    // clear on every frame of an inset poster transition.
    return RepaintBoundary(child: widget.onInk ? framed : ColoredBox(color: ink, child: framed));
  }

  Widget _texture(ui.Image? image, Animation<double>? opacity) =>
      RawImage(image: image, fit: BoxFit.fill, opacity: opacity, filterQuality: FilterQuality.low);
}

class _Choice extends StatefulWidget {
  const _Choice(this.heading, this.labels, this.initial, this.motion);
  final String heading;
  final List<String> labels;
  final int initial;
  final bool motion;
  @override
  State<_Choice> createState() => _ChoiceState();
}

class _ChoiceState extends State<_Choice> {
  late int _selected = widget.initial.clamp(0, widget.labels.length - 1);
  KeyEventResult _key(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (_selectKeys.contains(key) || _backKeys.contains(key)) {
      if (event is KeyDownEvent) Navigator.pop(context, _selectKeys.contains(key) ? _selected : null);
    } else if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.arrowUp) {
      if (event is! KeyUpEvent) {
        setState(() {
          _selected = (_selected + (key == LogicalKeyboardKey.arrowDown ? 1 : -1)).clamp(0, widget.labels.length - 1);
        });
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Dialog(
    backgroundColor: Colors.transparent,
    surfaceTintColor: Colors.transparent,
    elevation: 0,
    child: Focus(
      autofocus: true,
      onKeyEvent: _key,
      child: SizedBox(
        width: 356,
        child: TvGlass(
          tint: const Color(0xef171920),
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.heading, style: type(21, bold: true)),
              const SizedBox(height: 16),
              RowWindow(
                first: math.max(0, _selected - 2),
                total: widget.labels.length,
                visible: math.min(6, widget.labels.length),
                stride: 48,
                spacing: 5,
                bleed: 3,
                motion: widget.motion,
                rowBuilder:
                    (i) => GestureDetector(
                      onTap: () => Navigator.pop(context, i),
                      child: TvLift(
                        focused: i == _selected,
                        radius: 12,
                        motion: widget.motion,
                        rim: false,
                        scale: 1.016,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          alignment: Alignment.centerLeft,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            color: i == _selected ? Colors.white : Colors.transparent,
                          ),
                          child: Text(
                            widget.labels[i],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type(16, bold: i == _selected, color: i == _selected ? ink : Colors.white),
                          ),
                        ),
                      ),
                    ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
