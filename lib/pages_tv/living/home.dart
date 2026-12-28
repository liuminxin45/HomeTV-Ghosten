import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'art.dart';
import 'cinema.dart';
import 'cinema_catalog.dart' show CinemaProjection;
import 'cinema_player.dart';
import 'clip_player.dart';
import 'explore_ui.dart';
import 'hold.dart';
import 'household.dart';
import 'hub.dart';
import 'library.dart';
import 'live.dart';
import 'living_background.dart';
import 'motion.dart';
import 'music_room.dart';
import 'naming_progress.dart';
import 'quark.dart';
import 'quark_index.dart';
import 'search.dart';
import 'sidebar.dart';
import 'trial.dart';
import 'trial_frames.dart';
import 'tv_icons.dart';
import 'video_intent.dart';
import 'video_room.dart';
import 'vod.dart';
import 'vod_library.dart' show VodSync, episodeNumber;
import 'voice_host.dart';
import 'voice_research.dart';
import 'voice_session.dart';
import 'voice_surface.dart';
import 'watch_hub.dart';
import 'weekly.dart';

/// Only guards the gap before pushing a route. Once playback starts, keys
/// belong to the player and cannot invalidate its session or its final save.
class LivingNavigation extends NavigatorObserver {
  int _revision = 0;
  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    _revision++;
  }

  static bool Function() snapshot(BuildContext context) {
    final nav = Navigator.of(context);
    final owner = nav.widget.observers.whereType<LivingNavigation>().firstOrNull;
    final revision = owner?._revision;
    return () => nav.mounted && (owner == null || owner.navigator == nav && owner._revision == revision);
  }
}

class LivingHome extends StatefulWidget {
  const LivingHome({required this.library, this.voiceFactory = VoiceSession.new, super.key});
  final VoiceFactory voiceFactory;
  final LivingLibrary library;
  @override
  State<LivingHome> createState() => _LivingHomeState();
}

class _LivingHomeState extends State<LivingHome> with WidgetsBindingObserver {
  int _launchRevision = 0;
  KeyEventResult _beforeKey(KeyEvent key) {
    if (key is KeyDownEvent && !key.synthesized && !RemoteHold.accepts(key.logicalKey)) {
      _launchRevision++;
    }
    return KeyEventResult.ignored;
  }

  bool Function() _startRequest() {
    final owner = lib.member;
    final serial = ++_launchRevision;
    final samePage = LivingNavigation.snapshot(context);
    return () =>
        mounted &&
        _launchRevision == serial &&
        owner == lib.member &&
        samePage() &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  }

  final _quiet = Stopwatch()..start();
  bool _input(KeyEvent event) {
    TvMotion.input(event);
    if (event is! KeyUpEvent) _rotation?.cancel();
    _quiet.reset();
    return false;
  }

  // Passive surfaces only. Never interrupt a player, search or account dialog.
  bool get _backgroundPage => _page == TvPage.home || _page == TvPage.library || _page == TvPage.mine;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _quiet.reset();
      if (mounted && _backgroundPage) _scheduleRefresh();
    } else {
      _launchRevision++;
      _resetPreparation();
      _rotation?.cancel();
      _maintenance?.cancel();
      _hold.cancel();
      _settle?.cancel();
      if (_pressed || _heldCard) {
        setState(() {
          _pressed = false;
          _heldCard = false;
        });
      }
      _batch++;
    }
  }

  final _nav = FocusNode(debugLabel: 'Navigation');
  final _content = FocusNode(debugLabel: 'Content');
  final _hold = RemoteHold();
  final _panelNodes = {for (final i in TvPage.panels) i: FocusNode(debugLabel: i.label)};
  final _visited = <TvPage>{};
  final _parked = <TvPage, Widget>{};
  final _resume = <TvPage, ({int row, int action, String shelf})>{};
  bool _heldCard = false;
  bool _blockRightRepeat = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_input);
    FocusManager.instance.addEarlyKeyEventHandler(_beforeKey);
    WatchHub.of(lib).mount();
    _desk.addListener(_exploreChanged);
    _desk.browse = _browse;
    TvMotion.exploreReview = _reviewExplore;
    TvMotion.playbackBenchmark = (mode) {
      if (mounted && _page == TvPage.home && !lib.kids && (ModalRoute.of(context)?.isCurrent ?? false)) {
        unawaited(WatchHub.of(lib).benchmark(context, mode));
      }
    };
    lib.addListener(_invalidateShelves);
    QuarkIndex.changes.addListener(_indexChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_reloadOnline(initial: true));
    });
    _entry.setMethodCallHandler(_onEntry);
  }

  static const _entry = MethodChannel('living/launch');
  Future<void> _onEntry(MethodCall call) async {
    if ((call.method != 'showMusicQr' && call.method != 'showMusicPhone') ||
        !mounted ||
        lib.kids ||
        !lib.networkSearch ||
        _page != TvPage.home ||
        _row > 0 ||
        !(ModalRoute.of(context)?.isCurrent ?? false) ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    _enterMusic((room) => room.requestLogin(phone: call.method == 'showMusicPhone'));
  }

  // Directional input updates just the active row. Reuse the large backdrop
  // while a key is held instead of decoding every intermediate selection.
  final _cursorTick = ValueNotifier<int>(0);
  final _heroTick = ValueNotifier<int>(0);
  final _idleCursor = ValueNotifier<int>(0);
  Timer? _settle;
  Timer? _indexTimer;
  void _indexChanged() {
    _indexTimer?.cancel();
    _indexTimer = Timer(const Duration(milliseconds: 350), () {
      if (mounted && !lib.kids) unawaited(_reloadOnline(initial: true));
    });
  }

  Timer? _maintenance;
  int _batch = 0;
  bool _refreshing = false;
  String? _checkedMember;
  DateTime? _lastVodCheck;
  void _scheduleRefresh({Duration delay = const Duration(seconds: 8)}) {
    if (const bool.fromEnvironment('FLUTTER_TEST') || lib.kids) return;
    _maintenance?.cancel();
    final profile = lib.member;
    final token = ++_batch;
    _maintenance = Timer(delay, () async {
      bool current() =>
          mounted &&
          token == _batch &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
          profile == lib.member &&
          _backgroundPage &&
          _quiet.elapsed >= const Duration(seconds: 8) &&
          (ModalRoute.of(context)?.isCurrent ?? false);
      if (!mounted || token != _batch || profile != lib.member) return;
      if (!current() || _refreshing) {
        _scheduleRefresh(delay: LivingBackground.nextDelay);
        return;
      }
      _refreshing = true;
      try {
        try {
          await LivingBackground.sync(lib, active: current);
        } on Object {
          // A disconnected PC or unavailable private account cannot block other feeds.
        }
        if (!current()) return;
        final now = DateTime.now();
        final due =
            _checkedMember != profile ||
            _lastVodCheck == null ||
            now.difference(_lastVodCheck!).abs() >= const Duration(minutes: 30);
        if (due && lib.providers.any((s) => !s.bundled)) {
          final changed = await VodLibrary(profile).refreshIfDue(current);
          if (current()) {
            _lastVodCheck = now;
            _checkedMember = profile;
            if (changed) await _reloadOnline();
          }
        }
      } on Object {
        // A partial network failure must not invalidate cached data or interrupt viewing.
      } finally {
        _refreshing = false;
        if (mounted && token == _batch && profile == lib.member) {
          _scheduleRefresh(delay: LivingBackground.nextDelay);
        }
      }
    });
  }

  // Preserve the mounted feature, title and row images during rapid
  // sidebar previews. Commit to a destination or change library to evict.
  Widget? _homePreview;
  final _quietRails = <String, Widget>{};
  Map<String, List<Work>>? _cachedShelves;
  Object get _pressTarget {
    final cards = _row == 1 ? _shelves[_shelf] : null;
    final id = cards == null ? _featured?.id : cards.elementAtOrNull(_cursor(_shelf, cards))?.id;
    return (lib.member, _page, _row, _row == 1 ? _shelf : '', _action, id);
  }

  void _invalidateShelves() {
    final held = (_pressed || _heldCard) ? _pressTarget : null;
    _refreshShelves();
    if (held != null && held != _pressTarget) {
      _hold.cancel();
      _pressed = false;
      _heldCard = false;
    }
  }

  void _refreshShelves() {
    _rotation?.cancel();
    final previous = _cachedShelves;
    _homePreview = null;
    _cachedShelves = null;
    _quietRails.clear();
    _highlights = null;
    if (_page == TvPage.home && _row == 1 && previous != null && previous.containsKey(_shelf)) {
      // Keep the current order while a user browses. Refresh objects and
      // remove missing cards immediately, but never let new art steal focus.
      final fresh = _homeShelves();
      final steady = <String, List<Work>>{};
      final selected = _cursors[_shelf]?.id;
      final keep = previous.keys.takeWhile((key) => key != _shelf).toList()..add(_shelf);
      for (final key in keep) {
        var next = fresh.remove(key);
        const picks = {'精选短片', '今日推荐', '为你推荐'};
        if (next == null && picks.contains(key)) {
          final renamed = fresh.keys.where(picks.contains).firstOrNull;
          if (renamed != null) next = fresh.remove(renamed);
        }
        if (next == null) continue;
        final byId = {for (final w in next) w.id: w};
        final items = <Work>[
          for (final before in previous[key]!)
            if (byId.remove(before.id) case final now?) now,
          ...byId.values,
        ];
        if (items.isNotEmpty) {
          final before = _cursor(key, previous[key]!);
          _cursors[key] =
              items.where((item) => item.id == _cursors[key]?.id).firstOrNull ??
              items[before.clamp(0, items.length - 1)];
          steady[key] = items;
        }
      }
      _cachedShelves = {...steady, ...fresh};
      // Reading a notification or resuming playback can move this same
      // work to a different row. Follow its ID through the deduplication.
      if (selected != null && _cursors[_shelf]?.id != selected || !_cachedShelves!.containsKey(_shelf)) {
        for (final entry in _cachedShelves!.entries) {
          final moved = entry.value.indexWhere((w) => w.id == selected);
          if (moved >= 0) {
            _focusCard(entry.key, moved);
            return;
          }
        }
      }
      if (!_cachedShelves!.containsKey(_shelf)) {
        _row = 0;
        _featured = _firstChoice;
        _action = 0;
      } else {
        _featured = _cursors[_shelf];
      }
    }
    if (_page == TvPage.home && _row == -1) _featured = _firstChoice;
    if (_page == TvPage.home && _row == 0) {
      _featured = _refreshedFeature;
      _action = _action.clamp(0, _lastHomeAction);
      if (_featured case final first? when _shelves.isNotEmpty && _shelves.values.first.firstOrNull?.id == first.id) {
        _neighbors(_shelves.values.first, 0);
      }
    }
  }

  Work? get _firstChoice {
    final shelves = _cachedShelves ??= _homeShelves();
    // No artwork requirement for a resume point or an actual follow update.
    final sample = lib.films.firstOrNull;
    return shelves['继续观看']?.firstOrNull ??
        shelves['追剧更新']?.firstOrNull ??
        shelves['为你推荐']?.firstOrNull ??
        shelves['最近添加']?.firstOrNull ??
        (lib.hasPrivateLibrary ? _featureMasters.firstOrNull : null) ??
        shelves['今日推荐']?.firstOrNull ??
        (sample != null && !lib.hidden(sample) && !lib.watched(sample, 0) ? sample : null) ??
        shelves.values.expand((items) => items).firstOrNull;
  }

  // A demo may disappear on the first private-library refresh. Bundled
  // objects resolve independently of the user's new shelf visibility.
  Work? get _refreshedFeature {
    final previous = _featured;
    if (!_manualFeature || previous == null) return _firstChoice;
    if (previous.isDiscovery && _desk.visible) {
      final row = _shelves['探索'];
      return row?.where((item) => item.id == previous.id).firstOrNull ?? _firstChoice;
    }
    final current = lib.resolve(previous);
    if (current == null) return _firstChoice;
    final shelves = _cachedShelves ??= _homeShelves();
    return shelves.values.any((row) => row.any((w) => w.id == current.id)) ? current : _firstChoice;
  }

  // Only an explicitly entered feature strip can rotate. A user focused
  // on playback, including the initial resume action, owns that selection.
  Iterable<Work> get _featureMasters => (_cachedShelves ??= _homeShelves()).values
      .expand((shelf) => shelf)
      .where((w) => !w.isMusic && w.backdrop.isNotEmpty && w.online != null);
  List<Work>? _highlights;
  List<Work> get _picks => _highlights ??= _buildPicks();
  List<Work> _buildPicks() {
    final rows = _cachedShelves ??= _homeShelves();
    final ids = <String>{};
    return [
      if (_firstChoice case final first?) first,
      ...?rows['继续观看']?.take(2),
      ...?rows['追剧更新']?.take(2),
      ...?rows['为你推荐']?.take(2),
      if (lib.hasPrivateLibrary) ..._featureMasters,
      ...rows.values.expand((items) => items).where((w) => !w.isMusic && !w.isDiscovery).take(6),
    ].where((w) => !w.isDiscovery && ids.add(w.id)).take(6).toList();
  }

  int get _lastHomeAction =>
      (_featured?.isDiscovery ?? false)
          ? 1
          : _picks.isEmpty
          ? 0
          : _picks.length > 1
          ? 3
          : 2;

  @override
  void didUpdateWidget(LivingHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.library != lib) {
      oldWidget.library.removeListener(_invalidateShelves);
      lib.addListener(_invalidateShelves);
      _invalidateShelves();
    }
  }

  Future<void> _reloadOnline({bool initial = false}) async {
    final profile = lib.member;
    final record = Trial.start('catalog', 'refresh');
    try {
      await lib.refreshPublic();
      record.end(status: mounted && profile == lib.member ? 'ok' : 'cancel', metrics: {'cold': initial ? 1 : 0});
    } on Exception catch (error) {
      record.end(status: Trial.failure(error), metrics: {'cold': initial ? 1 : 0});
      // A locked vault must not block the public home or erase the last snapshot.
      if (mounted && !initial) _notice('暂时无法读取订阅', '请打开在线点播重试。');
    }
    if (!mounted || profile != lib.member) return;
    _syncOnline();
    unawaited(WatchHub.of(lib).refresh(plan: initial));
    if (!_refreshing) {
      _scheduleRefresh(
        delay: _quiet.elapsed >= const Duration(seconds: 8) ? LivingBackground.nextDelay : const Duration(seconds: 8),
      );
    }
    if (!const bool.fromEnvironment('FLUTTER_TEST')) _warm();
  }

  void _syncOnline() {
    final first = _firstChoice;
    setState(() {
      _featured = _row == -1 ? first : _refreshedFeature;
      _cursors.removeWhere((_, work) => lib.resolve(work) == null);
      _cursors.updateAll((_, work) => lib.resolve(work)!);
    });
    _reconcile();
  }

  final _posters = PosterQueue();
  final _nextPosters = PosterQueue();
  void _nearby(List<Work> row, int index) {
    if (!mounted || row.isEmpty || index < 0 || index >= row.length || _page != TvPage.home || lib.kids) return;
    final posters = row[index].isDiscovery;
    final visible = posters ? 6 : 5;
    final first = (index - 4).clamp(0, (row.length - visible).clamp(0, row.length));
    final order = <int>[for (int n = 0; n < 6; n++) first + visible + n, first - 1, first - 2];
    if (TvMotion.direction.dx < 0) {
      order.setAll(0, [for (int n = 1; n <= 6; n++) first - n, first + visible, first + visible + 1]);
    }
    _nextPosters.schedule(
      context,
      [
        for (final i in order)
          if (i >= 0 && i < row.length)
            posters
                ? _desk.find(row[i])?.poster
                : row[i].landscape.isNotEmpty
                ? row[i].landscape
                : row[i].posterArt,
      ],
      width: posters ? 344 : 384,
      near: true,
    );
  }

  Timer? _preparation;
  VoidCallback? _cancelPlate;
  void _resetPreparation() {
    _preparation?.cancel();
    _cancelPlate?.call();
    _cancelPlate = null;
  }

  void _neighbors(List<Work> row, int i) {
    _resetPreparation();
    _nearby(row, i);
    if (!_motion || lib.kids || row.length < 2 || !mounted || _page != TvPage.home) return;
    if (i < 0 || i >= row.length) return;
    final owner = lib.member;
    // The edge belongs to the visible row. elementAtOrNull(-1) throws in
    // Dart, so turn inward at either end before computing the next index.
    final reverse = i == row.length - 1 || (i > 0 && TvMotion.direction.dx < 0);
    final item = row[reverse ? i - 1 : i + 1];
    if (item.online == null || const bool.fromEnvironment('FLUTTER_TEST')) return;
    // Wait for both the lift and the crossfade to clear. Cancel speculative
    // work on any further movement. Warm the same plate used by Details.
    _preparation = Timer(const Duration(milliseconds: 340), () {
      if (!mounted ||
          lib.member != owner ||
          _page != TvPage.home ||
          _row < 0 ||
          !lib.motion ||
          ModalRoute.isCurrentOf(context) != true ||
          !_content.hasPrimaryFocus) {
        return;
      }
      // Prepare the current hero's shorter variant as well as its neighbour.
      // Both leases share the detail LRU and are released on the next key.
      final here = row[i];
      final release = here.online == null || here.backdrop.isEmpty ? null : FeatureScene.prewarm(context, owner, here);
      final next = FeatureScene.prewarm(context, owner, item);
      _cancelPlate = () {
        release?.call();
        next();
      };
    });
  }

  Timer? _warmSearch;
  void _warm() {
    final urls = <String>{
      for (final group in _shelves.values.take(2))
        for (final item in group.take(5))
          if (!item.isDiscovery) item.landscape.isNotEmpty ? item.landscape : item.posterArt,
      for (final item in _picks) item.landscape,
    }..remove('');
    _posters.schedule(context, urls);
    if (_shelves.isNotEmpty) _neighbors(_shelves.values.first, 0);
    if (!lib.kids && _page == TvPage.home && !_visited.contains(TvPage.library)) {
      setState(() => _visited.add(TvPage.library));
    }
    // Lay out the local keyboard and first nine results offstage in a
    // separate idle frame. No cloud access or focus until explicitly entered.
    _warmSearch?.cancel();
    final owner = lib.member;
    _warmSearch = Timer(const Duration(milliseconds: 750), () {
      if (!mounted ||
          owner != lib.member ||
          _page != TvPage.home ||
          _visited.contains(TvPage.search) ||
          _quiet.elapsedMilliseconds < 600 ||
          !(ModalRoute.of(context)?.isCurrent ?? false)) {
        return;
      }
      setState(() => _visited.add(TvPage.search));
    });
  }

  final _cursors = <String, Work>{};
  TvPage _page = TvPage.home;
  List<TvPage> get _pages =>
      lib.kids
          ? TvPage.children
          : lib.showLive
          ? TvPage.adult
          : const [TvPage.search, TvPage.home, TvPage.library, TvPage.video, TvPage.music, TvPage.mine];
  int get _currentTab => _pages.indexOf(_page == TvPage.settings ? TvPage.mine : _page).clamp(0, _pages.length - 1);
  int get _settingsAction =>
      lib.kids
          ? 3
          : _desk.visible
          ? 6
          : 5;
  bool _pressed = false;
  int _row = 0; // -1 sidebar, 0 actions and embedded panels, 1 shelves.
  int _action = 0;
  int _setting = 0;
  bool _savedOnly = false;
  String _shelf = '';
  late Work? _featured = _firstChoice;
  bool _manualFeature = false;
  Timer? _rotation;
  void _scheduleRotation() {
    _rotation?.cancel();
    final profile = lib.member;
    if (!_motion ||
        MediaQuery.disableAnimationsOf(context) ||
        _row != 0 ||
        _page != TvPage.home ||
        _action != 3 ||
        _picks.length < 2) {
      return;
    }
    _rotation = Timer(const Duration(seconds: 9), () {
      if (!mounted ||
          lib.member != profile ||
          !_content.hasPrimaryFocus ||
          !_motion ||
          MediaQuery.disableAnimationsOf(context) ||
          ModalRoute.isCurrentOf(context) != true ||
          _page != TvPage.home ||
          _row != 0 ||
          _action != 3 ||
          _pressed ||
          _picks.length < 2) {
        return;
      }
      final index = _picks.indexWhere((w) => w.id == _featured?.id);
      setState(() => _featured = _picks[(index + 1) % _picks.length]);
      _scheduleRotation();
    });
  }

  LivingLibrary get lib => widget.library;
  bool get _motion => lib.motion;
  bool get _locked => lib.kids && !TvPage.children.contains(_page) && _page != TvPage.settings;
  bool get _embedded => !_locked && _panelNodes.containsKey(_page);

  // Stable row keys avoid moving the user when playback inserts a new row.
  Map<String, List<Work>> get _shelves {
    if (_page == TvPage.mine) return _savedOnly ? {'我的收藏': lib.favorites} : {'最近播放': lib.recent};
    return _cachedShelves ??= _homeShelves();
  }

  Discovery get _desk => WatchHub.of(lib).discovery;
  final _review = GlobalKey();
  Future<Object?> _reviewExplore(String op) async {
    if (!mounted || !_desk.visible || lib.kids || _page != TvPage.home || _locked) return false;
    if (ModalRoute.isCurrentOf(context) != true) return ExploreDetail.inspect(op);
    if (op == 'saved') {
      final moon = DiscoverTitle.moon;
      if (_desk.status(moon) != 'ready' || _desk.playable(moon) == null) return false;
      _openExplore(moon);
      return true;
    }
    if (op != 'locate' || !_desk.catalog.any((r) => r.open)) return false;
    // The audited sample is found in its real category, never pinned to Home.
    _settle?.cancel();
    unawaited(_show(ExploreShelfPage(_desk, _openExplore, initial: '短片', review: true)));
    return true;
  }

  void _exploreChanged() {
    if (!mounted) return;
    setState(_invalidateShelves);
    if (_desk.visible && _page == TvPage.home && !const bool.fromEnvironment('FLUTTER_TEST')) {
      unawaited(precacheImage(WeeklyArt.atlas, context, onError: (_, _) {}));
      final row = _shelves['探索'];
      if (row != null && row.isNotEmpty) _nearby(row, _cursor('探索', row));
    }
  }

  Map<String, List<Work>> _homeShelves() {
    final original = lib.homeRows();
    if (!_desk.visible) return original;
    final keys = <String>{'继续观看', '追剧更新', '最近添加'};
    final existing = {
      for (final entry in original.entries)
        if (keys.contains(entry.key))
          for (final w in entry.value) w.displayTitle,
    };
    final line = _desk.picks(exclude: existing, weekly: true).map((r) => r.tile).toList();
    if (line.isEmpty) return original;
    final names = line.map((item) => item.title).toSet();
    final copy = <String, List<Work>>{if (original['继续观看'] case final row?) '继续观看': row, '探索': line};
    for (final e in original.entries) {
      if (copy.containsKey(e.key)) continue;
      final items = e.value.where((w) => !names.contains(w.displayTitle)).toList();
      if (items.isNotEmpty) copy[e.key] = items;
    }
    return copy;
  }

  void _browse({bool mine = false, String initial = ''}) {
    if (!_desk.visible) return;
    unawaited(_show(ExploreShelfPage(_desk, _openExplore, mine: mine, initial: initial)));
  }

  void _openExplore(DiscoverTitle item) {
    if (!mounted || !_desk.visible) return;
    unawaited(
      _show(ExploreDetail(_desk, item, play: (w, i) => unawaited(_playCinema(w, i, null)), open: _openExplore)),
    );
  }

  final _cursorSlots = <String, int>{};
  int _cursor(String label, List<Work> items) {
    final id = _cursors[label]?.id;
    if (id == null || items.isEmpty) return 0;
    final hint = _cursorSlots[label];
    if (hint != null && items.elementAtOrNull(hint)?.id == id) return hint;
    return _cursorSlots[label] = items.indexWhere((w) => w.id == id).clamp(0, items.length - 1);
  }

  void _focusCard(String label, int index) {
    final item = _shelves[label]![index];
    _shelf = label;
    _cursors[label] = item;
    _cursorSlots[label] = index;
    _row = 1;
    if (_page == TvPage.home && !item.isMusic) {
      _manualFeature = true;
      _featured = item;
      _neighbors(_shelves[label]!, index);
    }
  }

  void _reconcile() {
    if (!mounted || _row != 1) return;
    setState(() {
      final row = _shelves[_shelf];
      if (row == null || row.isEmpty) {
        _row = 0;
      } else {
        _focusCard(_shelf, _cursor(_shelf, row));
      }
    });
  }

  @override
  void dispose() {
    _entry.setMethodCallHandler(null);
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_input);
    FocusManager.instance.removeEarlyKeyEventHandler(_beforeKey);
    lib.removeListener(_invalidateShelves);
    TvMotion.playbackBenchmark = null;
    _desk.removeListener(_exploreChanged);
    _desk.browse = null;
    TvMotion.exploreReview = null;
    WatchHub.of(lib).unmount();
    QuarkIndex.changes.removeListener(_indexChanged);
    _indexTimer?.cancel();
    _rotation?.cancel();
    _settle?.cancel();
    _cursorTick.dispose();
    _heroTick.dispose();
    _idleCursor.dispose();
    _posters.dispose();
    _nextPosters.dispose();
    _resetPreparation();
    _warmSearch?.cancel();
    _maintenance?.cancel();
    _hold.cancel();
    _content.dispose();
    _nav.dispose();
    for (final node in _panelNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  bool _videoSearch = false;
  void _navigate(TvPage page, {bool fromVideo = false}) {
    _videoSearch = page == TvPage.search && fromVideo;
    _launchRevision++;
    final scene = switch (page) {
      TvPage.home => TrialScene.home,
      TvPage.library => TrialScene.library,
      TvPage.video => TrialScene.video,
      TvPage.live => TrialScene.live,
      TvPage.music => TrialScene.music,
      TvPage.mine => TrialScene.mine,
      TvPage.settings => TrialScene.settings,
      TvPage.search => TrialScene.search,
    };
    TrialFrames.enter(scene);
    final nav = Trial.start('ui', 'navigate');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      nav.end(status: mounted && _page == page ? 'ok' : 'cancel', metrics: {'scene': scene.index});
    });
    _resetPreparation();
    _rotation?.cancel();
    _settle?.cancel();
    _hold.cancel();
    setState(() {
      if (_row >= 0 && (_page == TvPage.home || _page == TvPage.mine)) {
        _resume[_page] = (row: _row, action: _action, shelf: _shelf);
      }
      _heldCard = false;
      _pressed = false;
      _page = page;
      _row = -1;
      if (page == TvPage.home && _homePreview == null) _featured = _firstChoice;
      _action = page == TvPage.mine && _savedOnly ? 1 : 0;
      if (_embedded) _visited.add(page);
    });
    _nav.requestFocus();
    if (_backgroundPage) _scheduleRefresh();
  }

  void _toHeader() {
    if (_page == TvPage.settings) {
      setState(() {
        _page = TvPage.mine;

        _row = 0;
        _action = _settingsAction;
      });
      _content.requestFocus();
      _scheduleRefresh();
    } else {
      _navigate(_page);
    }
  }

  Widget _routeMotion(BuildContext context, Animation<double> opening, Animation<double> closing, Widget child) {
    if (!_motion) return child;
    final offset = Tween(begin: const Offset(0, .026), end: Offset.zero).chain(CurveTween(curve: Curves.easeOutCubic));
    return SlideTransition(position: opening.drive(offset), child: RepaintBoundary(child: child));
  }

  Future<void> _show(Widget page) async {
    _batch++;
    final previousScene = TrialFrames.enter(TrialScene.panel);
    final changed = await Navigator.of(context).push<bool>(
      TvPageRoute<bool>(
        transitionDuration: _motion ? TvLift.leave : Duration.zero,
        reverseTransitionDuration: _motion ? TvLift.enter : Duration.zero,
        transitionsBuilder: _routeMotion,
        pageBuilder: (_, _, _) => page,
      ),
    );
    TrialFrames.enter(previousScene);
    // Detail and actor routes can be opened from a shelf owned by Home.
    // Let Navigator restore that shelf's focus until Home itself is topmost.
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    if (changed ?? false) {
      _homePreview = null;
      _cachedShelves = null;
      _highlights = null;
      _quietRails.clear();
      _manualFeature = false;
      _cursors.clear();
      _visited.clear();
      _parked.clear();
      _videoRoom = GlobalKey<VideoRoomState>();
      _setting = 0;
      _savedOnly = false;
      _navigate(TvPage.home);
      _resume.clear();
      _enter();
      await _reloadOnline(initial: true);
    } else {
      if (page is QuarkHub) await _reloadOnline();
      if (page is VodPage) {
        _parked.remove(TvPage.live);
        _visited.remove(TvPage.live);
        await _reloadOnline();
      }
      if (page is HouseholdPage) _syncOnline();
      if (mounted && _backgroundPage) _scheduleRefresh();
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      if (_row == -1) {
        _nav.requestFocus();
      } else {
        // An unattached FocusNode defers its request until the next attach.
        // When returning to search that would steal the next Home header key.
        (_panelNodes[_page] ?? _content).requestFocus();
      }
    }
  }

  void _enter() {
    if (_locked) {
      _notice('儿童模式', '请从「我的」切换到家庭成员后再打开。');
      return;
    }
    setState(() {
      _row = 0;
      _homePreview = null;
      if (_resume[_page] case final saved?) {
        _action = _page == TvPage.home ? saved.action.clamp(0, _lastHomeAction) : saved.action;
        if (saved.row == 1) {
          final items = _shelves[saved.shelf];
          if (items != null && items.isNotEmpty) _focusCard(saved.shelf, _cursor(saved.shelf, items));
        }
      }
    });
    (_panelNodes[_page] ?? _content).requestFocus();
  }

  void _back() {
    _launchRevision++;
    _hold.cancel();
    _pressed = _heldCard = false;
    if (_page == TvPage.settings) return _toHeader();
    if (_row == 1) {
      _settle?.cancel();
      setState(() {
        _row = 0;
        if (_page == TvPage.home) _action = 0;
      });
    } else {
      if (_row >= 0) {
        _navigate(_page);
      } else {
        _navigate(TvPage.home);
        _resume.remove(TvPage.home);
        _enter();
      }
    }
  }

  void _move(int dx) {
    if (dx < 0 &&
        (_row == 0 && (_action == 0 || _page == TvPage.settings) ||
            _row == 1 && _cursor(_shelf, _shelves[_shelf] ?? const []) == 0)) {
      _toHeader();
      return;
    }
    if (_row == 1) {
      final items = _shelves[_shelf];
      if (items == null || items.isEmpty) return;
      final next = _cursor(_shelf, items) + dx;
      if (_shelf == '探索' && next == items.length) {
        _browse();
        return;
      }
      if (next < 0 || next >= items.length) return;
      if (_page == TvPage.home && _motion) {
        _focusCard(_shelf, next);
        _cursorTick.value++;
        _settle?.cancel();
        if (MediaQuery.disableAnimationsOf(context)) {
          _heroTick.value++;
          return;
        }
        _settle = Timer(Duration(milliseconds: TvMotion.fast ? 190 : 105), () {
          if (mounted && _row == 1 && _page == TvPage.home && !TvMotion.holdFeature) _heroTick.value++;
        });
        return;
      }
    }
    setState(() {
      if (_row == 1) {
        final items = _shelves[_shelf];
        if (items == null || items.isEmpty) return;
        _focusCard(_shelf, (_cursor(_shelf, items) + dx).clamp(0, items.length - 1));
      } else if (_page == TvPage.home || _page == TvPage.mine) {
        _action = (_action + dx).clamp(0, _page == TvPage.mine ? _settingsAction : _lastHomeAction);
        if (_page == TvPage.mine && _action < 2) _savedOnly = _action == 1;
      }
    });
  }

  void _vertical(int dy) {
    _settle?.cancel();
    if (_page == TvPage.settings) {
      if (_setting == 0 && dy < 0) {
        _toHeader();
        return;
      }
      setState(() => _setting = (_setting + dy).clamp(0, lib.kids ? 3 : settingItems.length - 1));
      return;
    }
    if (_page == TvPage.mine && _row == 0 && _action >= 2 && dy > 0) return;
    final shelves = _visibleShelves;
    final next = (_row == 1 ? shelves.keys.toList().indexOf(_shelf) : -1) + dy;
    if (next < 0) {
      _back();
      return;
    }
    if (next >= shelves.length) return;
    final label = shelves.keys.elementAt(next);
    final items = shelves[label]!;
    if (items.isNotEmpty) setState(() => _focusCard(label, _cursor(label, items)));
  }

  void _pressCard(bool down) {
    if (_heldCard == down) return;
    _heldCard = down;
    _cursorTick.value++;
  }

  KeyEventResult _keys(FocusNode node, KeyEvent event) {
    if (_row < 0 || ModalRoute.isCurrentOf(context) != true) return KeyEventResult.ignored;
    // The outer Focus and PopScope own Back for every home panel.
    if (event.logicalKey == LogicalKeyboardKey.arrowRight && _blockRightRepeat) {
      if (event is KeyRepeatEvent) return KeyEventResult.handled;
      _blockRightRepeat = false;
    }
    if (_heldCard && event is KeyDownEvent) _pressCard(false);
    if (_row == 0 && _page == TvPage.mine) {
      if (const [
        LogicalKeyboardKey.select,
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.numpadEnter,
        LogicalKeyboardKey.gameButtonA,
      ].contains(event.logicalKey)) {
        if (event is KeyDownEvent && !event.synthesized) setState(() => _pressed = true);
        if (event is KeyUpEvent && _pressed) {
          setState(() => _pressed = false);
          if (!event.synthesized) _perform(_action);
        }
        return KeyEventResult.handled;
      }
      if (_pressed && event is KeyDownEvent) setState(() => _pressed = false);
    }
    if (_row == 0 && _page == TvPage.home) {
      final item = _featured;
      if (item == null && _hold.handle(event, target: _pressTarget, onTap: _search, onHold: _search)) {
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.contextMenu) {
        _hold.cancel();
        if (event is KeyDownEvent && item != null) _quickMenu(item);
        return KeyEventResult.handled;
      }
      if (_hold.handle(
        event,
        target: _pressTarget,
        onTap: () => _perform(_action),
        onHold: () {
          if (mounted) setState(() => _pressed = false);
          if (item != null) _quickMenu(item);
        },
      )) {
        if (event is! KeyRepeatEvent) setState(() => _pressed = event is KeyDownEvent);
        return KeyEventResult.handled;
      }
      if (_pressed && event is KeyDownEvent) setState(() => _pressed = false);
    }
    final items = _row == 1 ? _shelves[_shelf] : null;
    if (items != null && items.isNotEmpty) {
      final item = items[_cursor(_shelf, items)];
      if (_hold.handle(
        event,
        target: _pressTarget,
        onTap: () {
          _pressCard(false);
          _openCard(item);
        },
        onHold: () {
          if (!mounted) return;
          _pressCard(false);
          _quickMenu(item);
        },
      )) {
        if (event is KeyDownEvent) _pressCard(true);
        if (event is KeyUpEvent) _pressCard(false);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.contextMenu) {
        if (event is KeyDownEvent) _quickMenu(item);
        return KeyEventResult.handled;
      }
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowRight:
        _move(1);
      case LogicalKeyboardKey.arrowLeft:
        _move(-1);
      case LogicalKeyboardKey.arrowUp:
        if (event is KeyDownEvent || _row == 1 || (_page == TvPage.settings && _setting > 0)) _vertical(-1);
      case LogicalKeyboardKey.arrowDown:
        if (event is KeyDownEvent || _row == 1 || _page == TvPage.settings) _vertical(1);
      case LogicalKeyboardKey.select:
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
      case LogicalKeyboardKey.gameButtonA:
        if (event is KeyDownEvent) {
          if (_page == TvPage.settings) {
            _openSetting(_setting);
          } else {
            _perform(_action);
          }
        }
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _perform(int action) {
    _content.requestFocus();
    setState(() {
      _row = 0;
      _action = action;
    });
    if (_page == TvPage.mine) {
      if (action == _settingsAction) {
        setState(() {
          _page = TvPage.settings;
          _setting = 0;
        });
        return;
      }
      if (!lib.kids && _desk.visible && action == 5) return _browse(mine: true);
      if (!lib.kids && action == 4) return _openCloud();
      if (!lib.kids && action == 3) {
        unawaited(_show(VodPage(member: lib.member, onCinema: _fromSubscription, onSkip: _subscriptionSkip)));
        return;
      }
      if (action == 2) {
        unawaited(_show(HouseholdPage(library: lib)));
        return;
      }
      setState(() => _savedOnly = action == 1);
      _vertical(1);
      return;
    }
    final item = _featured;
    if (item == null) {
      _search();
    } else if (item.isDiscovery) {
      if (action == 0) {
        _browse();
      } else {
        _details(item);
      }
    } else if (action == 0) {
      _play(item);
    } else if (action == 1) {
      unawaited(_toggle(item));
    } else if (action == 2) {
      _details(item);
    } else if (action == 3 && _picks.length > 1) {
      _manualFeature = true;
      final current = _picks.indexWhere((w) => w.id == item.id);
      setState(() => _featured = _picks[(current + 1) % _picks.length]);
      _scheduleRotation();
    }
  }

  Future<void> _toggle(Work item) async {
    try {
      await lib.toggle(item);
      if (mounted) _syncOnline();
    } on Exception {
      if (mounted) _notice('收藏未保存', '请稍后再试。');
    }
  }

  void _search() {
    _navigate(TvPage.search);
    _enter();
  }

  Future<Work> _subscription(VodTitle item) async {
    final owner = lib.member;
    await lib.refreshPublic();
    if (!mounted || owner != lib.member || lib.kids) throw StateError('成员已改变');
    return lib.resolve(Work.result(item)) ?? (throw StateError('影片已移除'));
  }

  Future<void> _subscriptionSkip(VodTitle item, int intro, int ending) async {
    final selected = await _subscription(item);
    await lib.setSkip(selected, intro, ending);
  }

  Future<void> _fromSubscription(VodTitle item, int index) async {
    final current = _startRequest();
    final episode = item.episodes[index];
    final selected = await _subscription(item);
    if (!current()) return;
    final selection = CinemaProjection.remap(item, selected.online!, index, episode.pinned ? episode.route : null);
    if (selection == null) throw StateError('选集或版本已更新');
    await _playCinema(selected, selection.episode, selection.route);
  }

  Future<void> _playCinema(Work item, int episode, int? route, {bool restart = false}) async {
    final current = lib.resolve(item);
    if (current == null) return;
    final title = current.online;
    if (title == null) return _startPlayback(current, false, restart: restart);
    final profile = lib.member;
    bool valid() => mounted && lib.member == profile && !lib.kids && lib.resolve(current) != null;
    if (!valid()) return;
    final previous = item.online ?? title;
    if (episode < 0 || episode >= previous.episodes.length) return;
    final old = previous.episodes[episode];
    final selection = CinemaProjection.remap(previous, title, episode, restart && old.pinned ? old.route : route);
    if (selection == null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('选集或版本已更新，请重新选择')));
      return;
    }
    episode = selection.episode;
    route = selection.route;
    var canStart = _startRequest();
    final choices = lib.choices(title, episode);
    final options = VodLibrary(profile);
    try {
      await options.load();
    } on Exception {
      /* autoplay uses its default */
    }
    if (!mounted || !valid() || !canStart()) return;
    Duration? start;
    if (!restart && choices.length > 1) {
      start = await showDialog<Duration>(
        context: context,
        builder:
            (ctx) => _HomeDialog(
              title: '从哪个位置继续？',
              width: 292,
              children: [
                for (final (i, p) in choices.indexed)
                  _DetailButton(
                    autofocus: i == 0,
                    icon: TvIcons.history_rounded,
                    label: '${p.inMinutes} 分 ${p.inSeconds % 60} 秒',
                    onPressed: () => Navigator.pop(ctx, p),
                  ),
              ],
            ),
      );
      if (start == null || !mounted || !valid()) return;
      canStart = _startRequest();
    }
    _batch++;
    final support = WatchHub.of(lib).begin(current);
    final scene = TrialFrames.enter(TrialScene.player);
    try {
      await playCinema(
        context,
        support: support,
        title: title,
        episode: episode,
        route: route,
        active: valid,
        canStart: canStart,
        autoplay: options.autoplay,
        member: profile,
        restart: restart,
        resumeAt: start,
        resolve: lib.openRoute,
        cancellableResolve: (route, ticket) => lib.openRoute(route, ticket: ticket),
        record: (i, r, pos, total) => lib.recordCinema(title, i, r, pos, total),
      );
    } finally {
      TrialFrames.enter(scene);
      support.dispose();
      if (valid()) await _reloadOnline();
    }
  }

  void _openCard(Work item) {
    if (_desk.find(item) case final rec?) return _openExplore(rec);
    if (_page == TvPage.home && _shelf == '追剧更新') {
      final update = lib.playableUpdate(item);
      if (update == null) {
        _details(item);
        return;
      }
      final ep = item.online!.episodes[update.index];
      unawaited(_playCinema(item, update.index, ep.pinned ? ep.route : null));
    } else if (_page == TvPage.home && _shelf == '继续观看') {
      _play(item);
    } else {
      _details(item);
    }
  }

  // Hero, background and controls animate independently. Avoid applying
  // opacity a second time to an entire composed 1080p route.
  Widget _detailMotion(BuildContext context, Animation<double> opening, Animation<double> closing, Widget child) =>
      child;

  void _details(Work item) {
    if (_desk.find(item) case final rec?) return _openExplore(rec);
    if (item.isDiscovery) return;
    if (item.isMusic) return _musicDetails(item);
    final clip = lib.bundledClip(item);
    if (lib.resolve(item) == null) return;
    var snapshot = item;
    final previousScene = TrialFrames.enter(TrialScene.detail);
    final detail = Trial.start('ui', 'detail');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      detail.end(status: mounted ? 'ok' : 'cancel');
    });
    _batch++;
    unawaited(
      Navigator.of(context)
          .push<void>(
            TvPageRoute<void>(
              transitionDuration: _motion ? const Duration(milliseconds: 260) : Duration.zero,
              reverseTransitionDuration: _motion ? const Duration(milliseconds: 220) : Duration.zero,
              transitionsBuilder: _detailMotion,
              pageBuilder:
                  (ctx, _, _) => CinemaDetail(
                    library: lib,
                    item: item,
                    onRelated: _details,
                    onSnapshot: (work) => snapshot = work,
                    onPlay: (i, r) => _playCinema(snapshot, i, r),
                    onRestart: (i) => _playCinema(snapshot, i, null, restart: true),
                    onSkip: (intro, ending) => lib.setSkip(item, intro, ending),
                    onFavorite: () => _toggle(lib.resolve(item) ?? item),
                    onSample:
                        clip != null && (item.movie != null || item.online != null)
                            ? () => _play(clip, sample: true)
                            : null,
                    onSearch: () {
                      Navigator.pop(ctx);
                      _search();
                    },
                  ),
            ),
          )
          .whenComplete(() {
            TrialFrames.enter(previousScene);
            if (!mounted) return;
            _reconcile();
            (_row < 0 ? _nav : (_panelNodes[_page] ?? _content)).requestFocus();
            if (_backgroundPage) _scheduleRefresh();
          }),
    );
  }

  void _openCloud() {
    if (lib.kids) {
      _notice('儿童模式', '请从「我的」切换到家庭成员后再打开。');
      return;
    }
    unawaited(_show(QuarkHub(member: lib.member, motion: lib.motion, members: lib.members)));
  }

  void _openSetting(int index) {
    _content.requestFocus();
    setState(() {
      _row = 0;
      _setting = index;
    });
    switch (index) {
      case 0:
        unawaited(lib.toggleMotion());
      case 1:
        if (lib.kids) {
          _notice('儿童模式', '退出儿童模式后可打开更新助手。');
        } else {
          unawaited(_launch());
        }
      case 2:
        unawaited(_show(HouseholdPage(library: lib)));
      case 4:
        _openCloud();
      case 5:
        unawaited(lib.toggleNetwork());
      case 6:
        unawaited(lib.togglePersonalized());
      case 7:
        if (!lib.kids) unawaited(lib.toggleSamples());
      case 8:
        unawaited(lib.toggleLargeText());
      case 9:
        unawaited(lib.toggleLive());
      case 10:
        _notice('语音与隐私', '长按菜单键开始，按返回结束。麦克风只在你发起后使用。语音会经已配对的家庭电脑发送至所选的云端语音服务。关闭联网搜索会一并关闭语音。');
      case 3:
        _notice(
          'Ghosten 客厅版  $livingVersion',
          '基于 Ghosten Player 2.4.7，AGPL v3。开放电影来自 Blender Foundation 等创作者，许可含 CC BY 与 CC BY-SA。字体与图标来自 Noto CJK、Roboto 和 Material Symbols，拼音索引来自 Unicode Unihan。部分剧集资料来自 TVmaze.com（CC BY-SA 4.0），部分电影海报来自 IMDb。署名及许可见 assets/living 目录。',
        );
    }
  }

  Future<void> _quickMenu(Work item) async {
    if (item.isDiscovery) {
      _browse();
      return;
    }
    final owner = lib.member;
    final index = item.online?.last ?? 0;
    final wasWatched = lib.watched(item, index);
    final choices = <(IconData, String, FutureOr<void> Function())>[
      (TvIcons.play_arrow_rounded, _playLabel(item), () => _play(item)),
      (TvIcons.info_outline_rounded, '查看详情', () => _details(item)),
      (TvIcons.bookmark_outline_rounded, lib.saved(item) ? '取消收藏' : '加入收藏', () => _toggle(item)),
      if (item.online?.series ?? false)
        (
          TvIcons.notifications_none_rounded,
          lib.following(item) ? '取消追剧' : '追剧',
          () => lib.setFollowing(item, !lib.following(item)),
        ),
      if (!item.isMusic)
        (
          TvIcons.check_circle_outline_rounded,
          wasWatched ? '撤销已看' : '标记已看',
          () => lib.setWatched(item, index, !wasWatched),
        ),
      if (_page == TvPage.home && _shelf == '继续观看' && !lib.hidden(item))
        (TvIcons.remove_circle_outline_rounded, '移出继续观看', () => lib.setHidden(item, true)),
      if (item.movie != null && item.hasClip) (TvIcons.movie_outlined, '离线片段', () => _play(item, sample: true)),
      for (final (label, action) in WatchHub.of(lib).actions(item, item.online?.resumeIndex ?? index))
        (
          label.contains('片源') ? TvIcons.manage_search_rounded : TvIcons.download_outlined,
          label,
          () => WatchHub.of(lib).act(item, item.online?.resumeIndex ?? index, action),
        ),
    ];
    Future<int?> select(List<(IconData, String, FutureOr<void> Function())> actions, int offset) => showDialog<int>(
      context: context,
      barrierColor: const Color(0x60000000),
      builder:
          (ctx) => Dialog(
            backgroundColor: Colors.transparent,
            shadowColor: Colors.transparent,
            elevation: 0,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 274, maxHeight: 465),
              child: TvGlass(
                frost: true,
                tint: const Color(0xaa17171c),
                radius: 25,
                padding: const EdgeInsets.all(12),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 5, 12, 12),
                        child: Text(
                          item.displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: type(17, bold: true),
                        ),
                      ),
                      for (final (i, entry) in actions.indexed)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: _DetailButton(
                            autofocus: i == 0,
                            icon: entry.$1,
                            label: entry.$2,
                            onPressed: () => Navigator.pop(ctx, i + offset),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
    );
    final nested = choices.length > 5;
    final first = nested ? [...choices.take(4), (TvIcons.more_horiz_rounded, '更多选项', () {})] : choices;
    var choice = await select(first, 0);
    if (mounted && owner == lib.member && nested && choice == 4 && (ModalRoute.isCurrentOf(context) ?? false)) {
      choice = await select(choices.sublist(4), 4);
    }
    if (!mounted || choice == null || owner != lib.member) return;
    if (choice != 1 && lib.pendingSearch(item) != null) {
      await lib.pendingSearch(item);
      if (!mounted || owner != lib.member || ModalRoute.of(context)?.isCurrent == false) return;
    }
    if (item.online != null && lib.resolve(item) == null) {
      _notice('影片暂不可用', '请返回重新搜索。');
      return;
    }
    try {
      await choices[choice].$3();
      if (mounted) _reconcile();
    } on Object {
      if (mounted) _notice('未能保存', '请稍后重试。');
    }
  }

  void _notice(String title, String body) {
    unawaited(
      showDialog<void>(
        context: context,
        builder:
            (ctx) => _HomeDialog(
              title: title,
              width: 440,
              children: [
                Text(body, style: type(16, color: const Color(0xffe0e3e9)).copyWith(height: 1.5)),
                const SizedBox(height: 19),
                _DetailButton(
                  autofocus: true,
                  icon: TvIcons.arrow_back_rounded,
                  label: '返回',
                  onPressed: () => Navigator.pop(ctx),
                ),
              ],
            ),
      ),
    );
  }

  Future<void> _launch() async {
    try {
      final ok = await const MethodChannel('living/launch').invokeMethod<bool>('open', 'local.hometv');
      if (ok ?? false) return;
    } on PlatformException {
      // An application may be unavailable on this TV.
    } on MissingPluginException {
      // Desktop previews do not register the Android channel.
    }
    if (mounted) _notice('无法打开', '请检查电视上是否已安装这个应用。');
  }

  String _playLabel(Work item) {
    final title = item.online;
    if (title != null && title.series) {
      if (title.missingNext case final missing?) return '第 $missing 集暂缺';
      if (title.nextSeason) return '选择下一季';
      final selected = title.episodes[title.resumeIndex];
      final n = episodeNumber(selected.name);
      final verb =
          selected.watched
              ? '重看'
              : selected.resume > Duration.zero
              ? '继续播放'
              : '播放';
      return n == null ? '$verb剧集' : '$verb · 第 ${n.number} 集';
    }
    if (lib.position(item) > Duration.zero) return '继续播放';
    if (item.isMusic) return '播放音乐';
    return title != null || item.movie != null ? '播放正片' : '播放片段';
  }

  void _play(Work item, {bool sample = false}) {
    if (item.isDiscovery) {
      _details(item);
      return;
    }
    if (item.online case final title?) {
      if (title.missingNext != null || title.nextSeason) {
        _details(item);
        return;
      }
      final episode = title.episodes[title.resumeIndex];
      unawaited(_playCinema(item, title.resumeIndex, episode.pinned ? episode.route : null));
      return;
    }
    unawaited(_startPlayback(item, sample));
  }

  Future<void> _startPlayback(Work item, bool sample, {bool restart = false}) async {
    final canStart = _startRequest();
    final owner = lib.member;
    final url = sample ? null : item.movie;
    if (item.isMusic) {
      if (!mounted || !canStart() || lib.kids) return;
      _enterMusic((room) => room.playLocal(item, restart: restart));
      return;
    }
    if (!mounted || !canStart()) return;
    await Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder:
            (_, _, _) => ClipPlayer(
              asset: url ?? item.asset,
              title: item.displayTitle,
              start: sample || restart ? Duration.zero : lib.position(item),
              sessionActive: () => mounted && owner == lib.member,
              headers:
                  url != null && Uri.parse(url).host == 'upload.wikimedia.org'
                      ? const {
                        'User-Agent':
                            'GhostenLiving/1.0 (https://github.com/GhostenEditor/Ghosten-Player; personal home cinema)',
                      }
                      : const {},
              onProgress: (position, total) {
                if (!sample && owner == lib.member) unawaited(lib.record(item, position, total));
              },
            ),
      ),
    );
    _reconcile();
    if (mounted && _backgroundPage) _scheduleRefresh();
  }

  void _musicDetails(Work item) {
    unawaited(
      Navigator.of(context)
          .push<void>(
            TvPageRoute<void>(
              transitionDuration: _motion ? TvLift.leave : Duration.zero,
              reverseTransitionDuration: _motion ? TvLift.enter : Duration.zero,
              transitionsBuilder: _routeMotion,
              pageBuilder:
                  (_, _, _) => Material(
                    color: ink,
                    child: Stack(
                      children: [
                        Backdrop(
                          image: item.image,
                          full: true,
                          album: item.isMusic ? item.title : null,
                          motion: _motion,
                        ),
                        Positioned(left: 52, top: 146, child: TitleBlock(item, details: true)),
                        Positioned(
                          left: 52,
                          top: 346,
                          child: ListenableBuilder(
                            listenable: lib,
                            builder:
                                (context, child) => Row(
                                  children: [
                                    _DetailButton(
                                      autofocus: true,
                                      onPressed: () => _play(item),
                                      icon: TvIcons.play_arrow_rounded,
                                      label: _playLabel(item),
                                    ),
                                    if (item.movie != null && item.hasClip) ...[
                                      const SizedBox(width: 22),
                                      _DetailButton(
                                        onPressed: () => _play(item, sample: true),
                                        icon: TvIcons.movie_outlined,
                                        label: '离线片段',
                                      ),
                                    ],
                                    const SizedBox(width: 22),
                                    _DetailButton(
                                      onPressed: () => unawaited(lib.toggle(item)),
                                      icon: lib.saved(item) ? TvIcons.check_rounded : TvIcons.add_rounded,
                                      label: lib.saved(item) ? '已收藏' : '收藏',
                                    ),
                                  ],
                                ),
                          ),
                        ),
                      ],
                    ),
                  ),
            ),
          )
          .then((_) => _reconcile()),
    );
  }

  Widget _pill(int i, IconData icon, String label, {bool iconOnly = false, bool primary = false}) => ActionPill(
    icon: icon,
    label: label,
    iconOnly: iconOnly,
    primary: primary,
    pressed: _pressed && _action == i,
    focused: _row == 0 && _action == i,
    onTap: () => _perform(i),
  );

  Widget _rail(String key, List<Work> items) {
    final lit = _row == 1 && _shelf == key;
    void open(int i, {bool menu = false}) {
      _content.requestFocus();
      setState(() => _focusCard(key, i));
      if (menu) {
        _quickMenu(items[i]);
      } else {
        _openCard(items[i]);
      }
    }

    if (lit) {
      _quietRails.remove(key);
    } else if (_page == TvPage.home && _quietRails[key] != null) {
      return _quietRails[key]!;
    }
    final faces = lit && _page == TvPage.home ? ShelfFaces() : null;
    Widget buildRail() {
      final cursor = _cursor(key, items);
      if (key == '探索' && _desk.visible) {
        final cards = items.map(_desk.find).whereType<DiscoverTitle>().toList();
        return ExploreStrip(
          title: '探索',
          items: cards,
          index: cursor,
          active: lit,
          motion: _motion,
          pressed: lit && _heldCard,
          onOpen: (i) => open(i),
          onHold: (_) => _browse(),
        );
      }
      return Shelf(
        key: ValueKey(key),
        faces: faces,
        label: _page == TvPage.mine ? '' : key,
        home: _page == TvPage.home,
        items: items,
        library: lib,
        selected: lit ? cursor : -1,
        cursor: cursor,
        pressed: lit && _heldCard,
        onOpen: open,
        onHold: (i) => open(i, menu: true),
        motion: _motion,
      );
    }

    final rail = ValueListenableBuilder<int>(
      valueListenable: lit ? _cursorTick : _idleCursor,
      child: lit ? null : buildRail(),
      builder: (_, _, child) => child ?? buildRail(),
    );
    if (!lit && _page == TvPage.home) _quietRails[key] = rail;
    return rail;
  }

  Widget _feature(Work item, {required bool browsing, required Duration duration}) {
    final discovery = _desk.find(item);
    if (discovery != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          ExploreScene(discovery),
          if (!browsing)
            Positioned(
              left: 40,
              top: 323,
              child: Row(
                children: [
                  _pill(0, TvIcons.grid_view_rounded, '全部探索', primary: true),
                  const SizedBox(width: 12),
                  _pill(1, TvIcons.info_outline_rounded, '影片详情'),
                ],
              ),
            ),
        ],
      );
    }
    final remaining = lib.position(item) > Duration.zero || item.continuing ? lib.resumeLabel(item) : '';
    final mark = _picks.indexWhere((w) => w.id == item.id);
    final scene = browsing && TvMotion.holdScene ? (_shelves[_shelf]?.firstOrNull ?? item) : item;
    final bright = browsing && scene.backdrop.isNotEmpty;
    final localScene =
        scene.online == null ||
        (scene.image.startsWith('assets/living/') &&
            !scene.image.startsWith('assets/living/role-') &&
            scene.backdrop.isEmpty);
    return Stack(
      children: [
        if (localScene)
          FeaturedBackdrop(key: ValueKey(lib.member), item: scene, motion: _motion)
        else
          Positioned.fill(
            child: ClipRect(
              clipper: bright ? const _BrowseSceneClip() : null,
              child: FeatureScene(
                key: ValueKey(lib.member),
                item: scene,
                member: lib.member,
                motion: _motion,
                compact: browsing,
                shelf: bright,
                onInk: true,
              ),
            ),
          ),
        if (bright) ...[
          const Positioned(top: 335, left: 0, right: 0, bottom: 0, child: ColoredBox(color: ink)),
          if (localScene)
            const Positioned(
              top: 96,
              left: 0,
              right: 0,
              height: 239,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x00040508), ink],
                    ),
                  ),
                ),
              ),
            ),
        ],
        Positioned(
          key: const ValueKey('feature-title'),
          top: 0,
          left: 40,
          child: TvTween(
            duration: duration,
            value: browsing ? 1 : 0,
            child: SizedBox(
              width: 400,
              height: 150,
              child: Align(
                alignment: Alignment.bottomLeft,
                child: RepaintBoundary(
                  child: TitleBlock(item, update: remaining.isEmpty ? lib.homeUpdate(item) : remaining),
                ),
              ),
            ),
            builder:
                (_, t, child) => Transform.translate(
                  offset: Offset(0, 168 - 122 * t),
                  child: Transform.scale(alignment: Alignment.topLeft, scale: 1 - .14 * t, child: child),
                ),
          ),
        ),
        if (!browsing)
          Positioned(
            key: const ValueKey('feature-controls'),
            top: 348,
            left: 40,
            child: RepaintBoundary(
              child: Row(
                children: [
                  _pill(0, TvIcons.play_arrow_rounded, _playLabel(item), primary: true),
                  const SizedBox(width: 14),
                  _pill(
                    1,
                    lib.saved(item) ? TvIcons.check_rounded : TvIcons.add_rounded,
                    lib.saved(item) ? '已收藏' : '收藏',
                    iconOnly: true,
                  ),
                  const SizedBox(width: 14),
                  _pill(2, TvIcons.info_outline_rounded, '影片详情', iconOnly: true),
                  if (_picks.length > 1) ...[
                    const SizedBox(width: 14),
                    _pill(3, TvIcons.chevron_right_rounded, '下一部精选', iconOnly: true),
                  ],
                ],
              ),
            ),
          ),
        if (!browsing && mark >= 0 && _picks.length > 1)
          Positioned(
            top: 422,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Center(
                child: Semantics(
                  label: '精选第 ${mark + 1} 部，共 ${_picks.length} 部',
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (int i = 0; i < _picks.length; i++)
                        Container(
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          width: mark == i ? 12 : 4,
                          height: 4,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(3),
                            color: mark == i ? Colors.white : Colors.white38,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  // A lone resume card promoted into the hero has no second job on
  // the first rail. Keep the rail when traversing from a different row.
  bool _promoted = false;
  Map<String, List<Work>> get _visibleShelves {
    final source = _shelves;
    if (_page != TvPage.home) return source;
    final first = source['继续观看']?.singleOrNull;
    if (_row != 1) _promoted = first != null && first.id == _featured?.id && source.length > 1;
    if (_promoted && first != null && source.length > 1 && (_row != 1 || _shelf != '继续观看')) {
      return Map.of(source)..remove('继续观看');
    }
    return source;
  }

  Widget _home() {
    final rows = _visibleShelves.entries.toList();
    if (rows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(left: 48),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text('暂无可展示的影片', style: type(30, bold: true)),
            const SizedBox(height: 16),
            ActionPill(icon: TvIcons.search_rounded, label: '搜索影片', focused: _row == 0, onTap: _search),
          ],
        ),
      );
    }
    final browsing = _row == 1;
    final index = (browsing ? rows.indexWhere((e) => e.key == _shelf) : 0).clamp(0, rows.length - 1);
    final row = rows[index];
    final duration = _motion ? Duration(milliseconds: TvMotion.fast ? 130 : 218) : Duration.zero;
    double stride(int i) => rows[i].key == '探索' ? 265.0 : 167.0;
    return Stack(
      children: [
        Positioned.fill(
          child: ValueListenableBuilder<int>(
            valueListenable: _heroTick,
            builder: (_, _, _) {
              final item = _featured ?? row.value.first;
              return _feature(item, browsing: browsing, duration: duration);
            },
          ),
        ),
        Positioned(
          key: const ValueKey('feature-rows'),
          left: 28,
          top: 235,
          width: 904,
          bottom: 0,
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.topLeft,
              minHeight: 0,
              maxHeight: double.infinity,
              child: TvTween(
                duration: duration,
                value: (browsing ? 249.0 : 433.0) - List.generate(index, stride).fold<double>(0, (a, b) => a + b) - 235,
                builder: (_, offset, child) => Transform.translate(offset: Offset(0, offset), child: child),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final (i, entry) in rows.indexed)
                      SizedBox(
                        key: ValueKey(entry.key),
                        height: stride(i),
                        child:
                            i < index - 1 || i > index + 1
                                ? null
                                : Align(
                                  alignment: Alignment.topCenter,
                                  child: RepaintBoundary(child: _rail(entry.key, entry.value)),
                                ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _organizing() {
    final art = lib.metadataStats;
    return ValueListenableBuilder<NamingProgress?>(
      valueListenable: lib.namingProgress,
      builder: (_, p, _) {
        final messages = [
          if (p != null && p.total > 0) ...[
            '已命名 ${p.identified} / ${p.total}',
            if (p.applied > 0) 'AI 命名 ${p.applied}',
            if (p.waiting > 0) '待整理 ${p.waiting}',
            if (p.review > 0) '待核对 ${p.review}',
            if (p.failed > 0) '失败 ${p.failed}',
          ],
          if (art['privateWorks']! > 0) '封面 ${art['posters']} / ${art['privateWorks']}',
        ];
        final info =
            p == null || p.waiting == 0
                ? null
                : switch (p.connection) {
                  AiConnection.disabled => 'AI 整理未开启',
                  AiConnection.offline => '等待连接电脑',
                  AiConnection.ready when p.queued > 0 => 'AI 队列中有 ${p.queued} 个文件',
                  _ => '等待空闲时继续整理',
                };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(messages.isEmpty ? '添加账号，收录影片' : '片库整理', style: type(20, bold: true)),
            if (messages.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text(messages.join('    ·    '), style: type(15), maxLines: 2, overflow: TextOverflow.ellipsis),
            ],
            if (info != null) ...[const SizedBox(height: 12), Text(info, style: type(14, color: muted))],
          ],
        );
      },
    );
  }

  Widget _mine() {
    final entry = _shelves.entries.single;
    final items = entry.value;
    final manage = _row == 0 && _action == 4 && !lib.kids;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: RadialGradient(center: Alignment(-.75, -1.1), radius: 1.55, colors: [Color(0xff262c37), ink]),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(48, 68, 48, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                TvGlass(
                  radius: 26,
                  tint: const Color(0x6839465b),
                  child: SizedBox.square(
                    dimension: 52,
                    child: Icon(
                      lib.kids ? TvIcons.face_rounded : TvIcons.person_rounded,
                      color: Colors.white,
                      size: 30,
                    ),
                  ),
                ),
                const SizedBox(width: 15),
                Text(lib.member, style: type(26, bold: true)),
              ],
            ),
            const SizedBox(height: 32),
            Row(
              children: [
                _pill(0, TvIcons.history_rounded, '观看记录', primary: !_savedOnly),
                const SizedBox(width: 12),
                _pill(1, TvIcons.bookmark_outline_rounded, '我的收藏', primary: _savedOnly),
                const SizedBox(width: 12),
                _pill(2, TvIcons.people_alt_outlined, '家庭成员'),
                if (!lib.kids) ...[
                  const SizedBox(width: 12),
                  _pill(3, TvIcons.play_circle_outline_rounded, '在线点播'),
                  const SizedBox(width: 12),
                  _pill(4, TvIcons.folder_open_rounded, '管理片库'),
                  if (_desk.visible) ...[const SizedBox(width: 12), _pill(5, TvIcons.add, '想看')],
                ],
                const SizedBox(width: 12),
                _pill(_settingsAction, TvIcons.settings_outlined, '设置'),
              ],
            ),
            const SizedBox(height: 54),
            if (manage)
              _organizing()
            else if (items.isNotEmpty)
              _rail(entry.key, items)
            else ...[
              Text(_savedOnly ? '还没有收藏' : '还没有播放记录', style: type(20, bold: true)),
              if (_savedOnly) ...[const SizedBox(height: 11), Text('长按影片或歌曲，选择「加入收藏」', style: type(15, color: muted))],
            ],
          ],
        ),
      ),
    );
  }

  Widget _panel(TvPage i) {
    if (i != _page) return _parked.putIfAbsent(i, () => _buildPanel(i));
    _parked.remove(i);
    return _buildPanel(i);
  }

  var _videoRoom = GlobalKey<VideoRoomState>();
  void _enterVideo(VideoIntent intent) {
    if (!mounted || lib.kids || !lib.networkSearch || _locked) return;
    final member = lib.member;
    _navigate(TvPage.video);
    _enter();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _page != TvPage.video || _row != 0 || lib.kids || member != lib.member || !lib.networkSearch) {
        return;
      }
      _panelNodes[TvPage.video]?.requestFocus();
      _videoRoom.currentState?.command(intent);
    });
  }

  final _musicRoom = GlobalKey<MusicRoomState>();

  void _enterMusic(ValueChanged<MusicRoomState> action) {
    _navigate(TvPage.music);
    _enter();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _page != TvPage.music || _row != 0 || lib.kids) return;
      _panelNodes[TvPage.music]?.requestFocus();
      if (_musicRoom.currentState case final room?) action(room);
    });
  }

  VoiceTarget _voiceTarget() {
    if (_page == TvPage.settings || _locked) return const VoiceTarget(allowed: false);
    VideoIntent? video;
    bool acceptVideo(String raw) {
      video ??= videoIntent(raw);
      return video != null;
    }

    String? intent;
    bool acceptMusic(String text) {
      intent ??= musicIntent(text);
      return intent != null;
    }

    void finishMusic(bool restore) {
      if (restore && video != null) {
        _enterVideo(video!);
        return;
      }
      if (!restore || intent == null || !mounted || lib.kids || _locked) return;
      _enterMusic((room) => room.command(intent!));
    }

    if (_row == 1) {
      final items = _shelves[_shelf] ?? const <Work>[];
      final i = _cursor(_shelf, items);
      return VoiceTarget(
        work: items.elementAtOrNull(i),
        items: List.unmodifiable(items),
        video: acceptVideo,
        music: acceptMusic,
        onVoiceEnd: finishMusic,
      );
    }
    return VoiceTarget(
      work: _page == TvPage.home ? _featured : null,
      video: acceptVideo,
      music: acceptMusic,
      onVoiceEnd: finishMusic,
    );
  }

  void _voicePlay(Work item, int? index) {
    if (lib.kids || !lib.networkSearch || item.privatePath != null) return;
    if (index == null) return _play(item);
    final ep = item.online?.episodes.elementAtOrNull(index);
    if (ep == null) return;
    unawaited(_playCinema(item, index, ep.pinned ? ep.route : null));
  }

  Widget _buildPanel(TvPage i) {
    final active = _page == i && _row == 0;
    final node = _panelNodes[i]!;
    return Positioned.fill(
      key: ValueKey('panel-$i'),
      child: Offstage(
        offstage: _page != i,
        child: HeroMode(
          enabled: active,
          child: TickerMode(
            enabled: _page == i,
            child: ExcludeFocus(
              excluding: _page != i,
              child: Listener(
                onPointerDown: (_) {
                  if (!active) _enter();
                },
                child: switch (i) {
                  TvPage.library => CinemaWall(
                    library: lib,
                    focusNode: node,
                    active: active,
                    onHeader: _toHeader,
                    onManage: _openCloud,
                    onOpen: _details,
                    onSearch: _search,
                    onHold: _quickMenu,
                  ),
                  TvPage.video => VideoRoom(
                    key: _videoRoom,
                    library: lib,
                    onPlayDrama: (work, index) => _playCinema(work, index, null),
                    onFindDrama: _search,
                    active: active,
                    panelFocus: node,
                    onHeader: _toHeader,
                    onSearch: () {
                      _navigate(TvPage.search, fromVideo: true);
                      _enter();
                    },
                  ),
                  TvPage.live => LivePage(panelFocus: node, onHeader: _toHeader, active: active, visible: _page == i),
                  TvPage.music => MusicRoom(
                    key: _musicRoom,
                    library: lib,
                    panelFocus: node,
                    onHeader: _toHeader,
                    active: active,
                  ),
                  _ => SearchPage(
                    library: lib,
                    panelFocus: node,
                    onHeader: _toHeader,
                    active: active,
                    onOpen: _details,
                    voiceFactory: widget.voiceFactory,
                    videoOnly: _videoSearch,
                    youtube: _videoRoom.currentState?.youtube ?? false,
                    onVideo: _enterVideo,
                    onVoicePlay: (work, index) {
                      if (active) _voicePlay(work, index);
                    },
                    onHold: _quickMenu,
                  ),
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body() {
    final home = _page == TvPage.home;
    if (home) _homePreview = RepaintBoundary(key: _review, child: _home());
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_homePreview != null)
          Offstage(
            offstage: !home,
            child: HeroMode(
              enabled: home,
              child: TickerMode(enabled: home, child: ExcludeFocus(excluding: !home, child: _homePreview!)),
            ),
          ),
        if (!home && !_embedded) _secondaryBody(),
      ],
    );
  }

  Widget _secondaryBody() {
    if (_locked) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(TvIcons.lock_outline_rounded, size: 46, color: muted),
            const SizedBox(height: 20),
            Text('儿童模式', style: type(29, bold: true)),
            const SizedBox(height: 14),
            Text('在「我的」中切换家庭成员后可使用此功能', style: type(16, color: muted)),
          ],
        ),
      );
    }
    return switch (_page) {
      TvPage.mine => _mine(),
      _ => LivingSettings(
        network: lib.networkSearch,
        personalized: lib.personalized,
        showSamples: lib.showSamples,
        largeText: lib.largeText,
        showLive: lib.showLive,
        index: _setting,
        active: _row == 0,
        motion: _motion,
        onOpen: _openSetting,
        kids: lib.kids,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    // Embedded panels share this route. Exactly one back handler owns a key.
    final panelOwnsBack = _embedded && _row == 0;
    return VoiceHost(
      library: lib,
      factory: widget.voiceFactory,
      open: _details,
      play: _voicePlay,
      child: VoiceSurface(
        capture: _voiceTarget,
        child: PopScope(
          canPop: _row == -1 && _page == TvPage.home,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && !panelOwnsBack) _back();
          },
          child: Material(
            color: ink,
            child: Listener(
              onPointerDown: (_) {
                _launchRevision++;
                _quiet.reset();
                _rotation?.cancel();
              },
              child: Focus(
                canRequestFocus: false,
                onKeyEvent: (_, e) {
                  if (const [
                    LogicalKeyboardKey.escape,
                    LogicalKeyboardKey.goBack,
                    LogicalKeyboardKey.browserBack,
                    LogicalKeyboardKey.gameButtonB,
                  ].contains(e.logicalKey)) {
                    if (e is KeyDownEvent) unawaited(Navigator.maybePop(context));
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: ListenableBuilder(
                  listenable: lib,
                  builder:
                      (context, child) => Stack(
                        children: [
                          Positioned.fill(
                            child: _TabSlide(
                              index: _page == TvPage.settings ? _pages.length : _currentTab,
                              child: Stack(
                                children: [
                                  if (!_embedded || (_row < 0 && _homePreview != null))
                                    Positioned.fill(
                                      child: Focus(
                                        focusNode: _content,
                                        autofocus: !_embedded,
                                        onKeyEvent: _keys,
                                        onFocusChange: (focused) {
                                          if (!focused) {
                                            _hold.cancel();
                                            _pressed = false;
                                            if (mounted) _pressCard(false);
                                          }
                                        },
                                        child: _body(),
                                      ),
                                    ),
                                  for (final i in _visited) _panel(i),
                                ],
                              ),
                            ),
                          ),
                          Positioned.fill(
                            child: LivingSidebar(
                              key: const ValueKey('navigation'),
                              pages: _pages,
                              active: _currentTab,
                              focused: _row < 0,
                              member: lib.member,
                              node: _nav,
                              select: _navigate,
                              enter: () {
                                _blockRightRepeat = true;
                                _enter();
                              },
                            ),
                          ),
                          Positioned.fill(child: ResearchNotice(library: lib)),
                        ],
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// Keep Ghosten's activation and traversal semantics. Only the focused control
// should appear white against the cinematic backdrop.
class _HomeDialog extends StatelessWidget {
  const _HomeDialog({required this.title, required this.width, required this.children});
  final String title;
  final double width;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Dialog(
    elevation: 0,
    backgroundColor: Colors.transparent,
    child: SizedBox(
      width: width,
      child: TvGlass(
        tint: const Color(0xe0181b22),
        padding: const EdgeInsets.all(22),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(namesRoute: true, header: true, child: Text(title, style: type(20, bold: true))),
              const SizedBox(height: 14),
              ...children,
            ],
          ),
        ),
      ),
    ),
  );
}

class _DetailButton extends StatelessWidget {
  const _DetailButton({required this.icon, required this.label, required this.onPressed, this.autofocus = false});
  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => TextButton(
    autofocus: autofocus,
    onPressed: onPressed,
    style: ButtonStyle(
      alignment: Alignment.centerLeft,
      shape: const WidgetStatePropertyAll(StadiumBorder()),
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 16, vertical: 9)),
      foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.focused) ? ink : Colors.white),
      backgroundColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.focused) ? Colors.white : Colors.transparent,
      ),
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      animationDuration: Duration.zero,
      splashFactory: NoSplash.splashFactory,
      textStyle: WidgetStatePropertyAll(type(14, bold: true)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 19),
        const SizedBox(width: 8),
        Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
      ],
    ),
  );
}

class _TabSlide extends StatelessWidget {
  const _TabSlide({required this.index, required this.child});
  final int index;
  final Widget child;
  @override
  Widget build(BuildContext context) => TvTween(
    value: index.toDouble(),
    duration: const Duration(milliseconds: 212),
    child: RepaintBoundary(child: child),
    builder:
        (_, position, content) => Transform.translate(
          offset: Offset(0, ((index - position).clamp(-1.0, 1.0) * 12).roundToDouble()),
          child: content,
        ),
  );
}

/// Keep the same crop and render object across vertical transitions. A
/// scissor discards hidden pixels before both full-size layers are sampled.
class _BrowseSceneClip extends CustomClipper<Rect> {
  const _BrowseSceneClip();
  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width, 335);
  @override
  bool shouldReclip(_BrowseSceneClip oldClipper) => false;
}
