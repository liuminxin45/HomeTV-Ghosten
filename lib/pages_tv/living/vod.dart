import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'activity.dart';
import 'art.dart';
import 'cinema.dart' show showCinemaReading;
import 'clip_player.dart';
import 'live_data.dart';
import 'media_search.dart';
import 'motion.dart';
import 'open_feed.dart';
import 'phone_input.dart';
import 'playback_browser.dart';
import 'row_window.dart';
import 'tv_icons.dart';
import 'vod_discovery.dart';
import 'vod_library.dart';
import 'vod_quality.dart';
import 'vod_retry.dart';

export 'vod_library.dart' show VodEpisode, VodLibrary, VodTitle;

part 'vod_dialogs.dart';
part 'vod_management.dart';

class VodPage extends StatelessWidget {
  const VodPage({super.key, required this.member, this.initialId, this.playNow = false, this.onCinema, this.onSkip});
  final Future<void> Function(VodTitle, int)? onCinema;
  final Future<void> Function(VodTitle, int, int)? onSkip;
  final String member;
  final String? initialId;
  final bool playNow;
  @override
  Widget build(BuildContext context) => _LibraryPage(
    key: ValueKey(member),
    member: member,
    initialId: initialId,
    playNow: playNow,
    onCinema: onCinema,
    onSkip: onSkip,
  );
}

class _LibraryPage extends StatefulWidget {
  const _LibraryPage({
    super.key,
    required this.member,
    this.initialId,
    this.playNow = false,
    this.onCinema,
    this.onSkip,
  });
  final Future<void> Function(VodTitle, int)? onCinema;
  final Future<void> Function(VodTitle, int, int)? onSkip;
  final String member;
  final String? initialId;
  final bool playNow;
  @override
  State<_LibraryPage> createState() => _LibraryState();
}

enum _Part { nav, toolbar, titles, episodes }

class _LibraryState extends State<_LibraryPage> {
  late final _store = VodLibrary(widget.member);
  final _focus = FocusNode();
  final _posters = PosterQueue();
  void _warmPosters() {
    _posters.schedule(
      context,
      _titles.skip(_row + 1).take(12).where((item) => item.subscribed).map((item) => item.poster),
    );
  }

  List<VodTitle> _titles = [];
  Iterable<VodTitle> get _all => _store.titles.followedBy(VodBox.merge(_store.online));
  VodDiscovery? _discovery;
  void _change(VoidCallback f) => setState(f);
  String _filter = '';
  int _nav = 2;
  String _loading = '正在读取片单';
  bool get _hasSynopsis => _titles.isNotEmpty && _title.description.trim().isNotEmpty;
  int get _lastAction => _lastPlaybackAction + (_hasSynopsis ? 1 : 0);
  int get _lastPlaybackAction => (_title.series ? 3 : 2) + (_title.episodes[_episode].routes.length > 1 ? 1 : 0);

  void _showTitles({List<VodTitle>? filtered, String label = '', int row = 0}) {
    _discovery?.close();
    _discovery = null;
    _titles = filtered ?? _all.toList();
    _filter = label;
    _part = _Part.titles;
    _row = row.clamp(0, math.max(0, _titles.length - 1));
    _episode = _titles.isEmpty ? 0 : _title.resumeIndex;
    _warmPosters();
    _action = 0;
  }

  VodTitle get _title => _titles[_row];
  int _row = 0;
  int _episode = 0;
  int _action = 0;
  _Part _part = _Part.titles;
  bool _busy = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  @override
  void dispose() {
    _discovery?.close();
    _posters.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    setState(() => _busy = true);
    try {
      await Future.wait([_store.load(), _store.loadSources()]);
      if (!mounted) return;
      _failed = false;
      final initial = _all.toList();
      final index =
          widget.initialId == null
              ? -1
              : initial.indexWhere(
                (item) => item.id == widget.initialId || item.origins.containsValue(widget.initialId),
              );
      _showTitles(row: index, filtered: initial);
      if (index >= 0 && widget.playNow) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_busy) unawaited(_play(_episode));
        });
      } else if (widget.initialId != null && index < 0) {
        _notice('影片已不在当前片单中。');
      }
    } on Object {
      _failed = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _notice(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _commit(VoidCallback rollback, {bool online = false, bool refresh = false}) async {
    setState(() => _busy = true);
    try {
      await (online ? _store.saveSources() : _store.save());
    } on Object {
      rollback();
      _notice('未能保存更改，请检查电视存储。');
    } finally {
      if (mounted) {
        setState(() {
          if (refresh) _showTitles(row: _row);
          _part = _Part.titles;
          _busy = false;
        });
      }
    }
  }

  Future<void> _add() async {
    final item = await showDialog<VodTitle>(context: context, builder: (_) => const _Editor());
    if (!mounted || item == null) return;
    if (_store.titles.any((t) => t.episodes.first.url == item.episodes.first.url)) {
      _notice('此播放地址已添加。');
      return;
    }
    _store.titles.insert(0, item);
    _row = 0;
    await _commit(() => _store.titles.removeAt(0), refresh: true);
  }

  Future<void> _delete() async {
    final item = _title;
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: const Text('移除这部影片？'),
            content: Text('只移除当前成员的《${item.name}》和观看进度。', maxLines: 3, overflow: TextOverflow.ellipsis),
            actions: [
              FilledButton(autofocus: true, onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确认移除')),
            ],
          ),
    );
    if (!mounted || !(ok ?? false)) return;
    final index = _store.titles.indexOf(item);
    _store.titles.removeAt(index);
    await _commit(() => _store.titles.insert(index, item), refresh: true);
  }

  Future<void> _timing() async {
    final title = _title;
    final previous = (title.introSeconds, title.endingSeconds);
    final result = await showDialog<(int, int)>(
      context: context,
      builder: (_) => _Timing(title: title, autoplay: _store.autoplay),
    );
    if (!mounted || result == null || result == previous) return;
    if (title.subscribed && widget.onSkip != null) {
      setState(() => _busy = true);
      try {
        await _store.saveSources();
        if (!mounted) return;
        await widget.onSkip!(title, result.$1, result.$2);
      } on Object {
        _notice('未能保存片头片尾，请重试。');
        return;
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      if (!mounted) return;
    }
    title.introSeconds = result.$1;
    title.endingSeconds = result.$2;
    await _commit(() {
      title.introSeconds = previous.$1;
      title.endingSeconds = previous.$2;
    }, online: title.subscribed);
  }

  // A late site can change both the title owner and episode numbering.
  // Resolve the selected episode before opening a dialog or the player.
  bool _resolving = false;
  Future<int?> _selection(int index) async {
    if (_busy || _resolving || _titles.isEmpty) return null;
    final task = _discovery;
    if (task != null && task.busy && _title.subscribed) {
      final before = _title;
      final episode = before.episodes[index].name;
      setState(() => _resolving = true);
      final hit = await task.resolve(before, _resultsChanged);
      if (!mounted) return null;
      setState(() => _resolving = false);
      if (task != _discovery || hit == null || _titles.isEmpty || !VodBox.sameWork(before, _title)) return null;
      index = _title.episodes.indexWhere((e) => VodBox.sameEpisode(e.name, episode));
      if (index < 0) return null;
    }
    if (_title.subscribed) VodBox.retain(_store.sources, _title);
    return index;
  }

  Future<void> _option(int i) async {
    if (_busy || _resolving) return;
    if (_hasSynopsis && i == _lastAction) {
      await showCinemaReading(context, _title.name, _title.description.trim());
      return;
    }
    if (i >= 2 && (await _selection(_episode) == null || !mounted)) return;
    switch (i) {
      case 0:
        unawaited(_add());
      case 1:
        _store.autoplay = !_store.autoplay;
        unawaited(_commit(() => _store.autoplay = !_store.autoplay));
      case 2 when _title.series:
        unawaited(_timing());
      default:
        if (i > (_title.series ? 3 : 2)) {
          unawaited(_route());
        } else if (_title.subscribed) {
          final title = _title;
          final seen = title.seenEpisodes;
          title.toggleFavorite();
          unawaited(
            _commit(() {
              title.favorite = !title.favorite;
              title.seenEpisodes = seen;
            }, online: true),
          );
        } else {
          unawaited(_delete());
        }
    }
  }

  Future<void> _play(int index) async {
    final target = await _selection(index);
    if (!mounted || target == null) return;
    index = target;
    final title = _title;
    if (title.subscribed && widget.onCinema != null) {
      setState(() => _resolving = true);
      try {
        await _store.saveSources();
        if (!mounted) return;
        await widget.onCinema!(title, index);
        if (!mounted) return;
        await _store.loadSources();
        if (!mounted) return;
        final updated = VodBox.merge(_store.online);
        _titles = [
          for (final entry in _titles)
            if (entry.subscribed) updated.where((other) => other.id == entry.id).firstOrNull ?? entry else entry,
        ];
        _episode = _title.resumeIndex;
        _action = _action.clamp(0, _lastAction);
      } on Object {
        _notice('影片信息已变化，请刷新后重试。');
      } finally {
        if (mounted) {
          setState(() => _resolving = false);
          _focus.requestFocus();
        }
      }
      return;
    }
    void save(int i, [Duration? position, Duration? total]) {
      if (!mounted) return;
      title.last = i;
      if (position != null && total != null && total > Duration.zero) {
        title.episodes[i]
          ..position = position.inMilliseconds
          ..duration = total.inMilliseconds;
      }
      if (title.subscribed) {
        if (total == null) return;
        if (title.favorite && (position ?? Duration.zero) > Duration.zero) {
          title.seenEpisodes = math.max(title.seenEpisodes, i + 1);
        }
        title.updatedAt = DateTime.now().millisecondsSinceEpoch;
      }
      unawaited(
        (title.subscribed ? _store.saveSources() : _store.save()).catchError((Object _) => _notice('未能保存观看记录。')),
      );
    }

    save(index);
    await Navigator.push<void>(
      context,
      PageRouteBuilder(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => _Playback(pickRoute: _route, title: title, autoplay: _store.autoplay, save: save),
      ),
    );
    if (!mounted) return;
    _focus.requestFocus();
    setState(() => _episode = title.resumeIndex);
  }

  Future<bool> _route([int? index]) async {
    final target = await _selection(index ?? _episode);
    if (!mounted || target == null) return false;
    final episode = _title.episodes[target];
    if (episode.routes.length < 2) return false;
    final selected = await _pick('播放线路', [
      for (final (i, line) in episode.routes.indexed)
        [
          if (i == episode.route) '当前',
          line.label,
          if (VodQuality.shared.label(line) case final value?) value,
        ].join('  ·  '),
      '自动换线',
    ], start: episode.route);
    if (!mounted || selected == null) return false;
    final previous = episode.route;
    final locked = episode.pinned;
    episode.pinned = selected < episode.routes.length;
    if (episode.pinned) episode.route = selected;
    var saved = true;
    await _commit(() {
      episode.route = previous;
      episode.pinned = locked;
      saved = false;
    }, online: true);
    if (mounted) {
      setState(() {
        _episode = target;
        _part = _Part.episodes;
      });
    }
    return mounted && saved;
  }

  Future<int?> _pick(String heading, List<String> labels, {int start = 0}) =>
      showDialog<int>(context: context, builder: (_) => _Choices(heading, labels, start));

  Future<void> _navigate(int action, {VodSource? site}) async {
    if (action == 2) return _sources();
    List<VodTitle> results;
    String label;
    if (action == 1) {
      final input = await showDialog<String>(context: context, builder: (_) => const _Editor(mode: _Mode.search));
      if (!mounted || input == null) return;
      label = '${site?.name ?? "搜索"} “$input”';
      final task = const MediaSearch().onDemand(_store, input, site: site);
      results = task.items;
      if (task.enabled) {
        setState(() {
          _showTitles(filtered: results, label: label);
          _discovery = task;
        });
        unawaited(task.next(_resultsChanged));
        return;
      }
    } else {
      final genres = _all.map((item) => item.genre).toSet().toList();
      final labels = ['全部影片', '我的片单', '我的收藏', ...genres, '正在追剧', '有更新'];
      final index = await _pick('选择分类', labels);
      if (!mounted || index == null) return;
      results = switch (index) {
        0 => _all.toList(),
        1 => _store.titles.toList(),
        2 => _all.where((item) => item.favorite).toList(),
        _ when labels[index] == '正在追剧' => _all.where((t) => t.series && t.favorite).toList(),
        _ when labels[index] == '有更新' => _all.where((t) => t.hasUpdate).toList(),
        _ => _all.where((item) => item.genre == labels[index]).toList(),
      };
      label = index == 0 ? '' : labels[index];
    }
    if (results.isEmpty) {
      _notice('没有符合条件的影片。');
      return;
    }
    setState(() => _showTitles(filtered: results, label: label));
  }

  void _resultsChanged() {
    final job = _discovery;
    if (!mounted || job == null) return;
    setState(() {
      final active = _titles.isEmpty ? null : _title;
      final episode = active?.episodes[_episode].name;
      _titles = job.items;
      if (_titles.isEmpty) {
        _row = 0;
        _action = 0;
        _part = _Part.titles;
      } else {
        final slot = _titles.indexWhere(
          (t) => t == active || (active != null && active.subscribed && VodBox.sameWork(t, active)),
        );
        _row = math.max(0, slot);
        final i = _title.episodes.indexWhere((e) => episode != null && VodBox.sameEpisode(e.name, episode));
        _episode = i < 0 ? _title.resumeIndex : i;
        if (_part == _Part.toolbar) _action = _action.clamp(0, _lastAction);
      }
    });
  }

  Future<void> _segment() async {
    if (await _selection(_episode) == null || !mounted) return;
    final count = _title.episodes.length;
    final selected = await _pick('跳至集数', [
      for (var i = 0; i < count; i += 30) '第 ${i + 1} 至 ${math.min(i + 30, count)} 集',
    ], start: _episode ~/ 30);
    if (mounted && selected != null) setState(() => _episode = selected * 30);
  }

  void _move(int x, int y) {
    if (_failed) return;
    if (y > 0 && _part == _Part.titles && _row >= _titles.length - 1 && (_discovery?.more ?? false)) {
      unawaited(_discovery!.next(_resultsChanged));
      return;
    }
    if (_titles.isEmpty) {
      setState(() => _action = (_action + x).clamp(0, _failed ? 0 : 2));
      return;
    }
    setState(() {
      switch (_part) {
        case _Part.nav:
          _nav = (_nav + x).clamp(0, 2);
          if (y > 0) {
            _part = _Part.toolbar;
            _action = 0;
          }
        case _Part.toolbar:
          _action = (_action + x).clamp(0, _lastAction);
          if (y < 0) {
            _nav = 2;
            _part = _Part.nav;
          }
          if (y > 0) _part = _Part.titles;
        case _Part.titles:
          if (_row == 0 && y < 0) {
            _part = _Part.nav;
            _nav = 2;
          } else if (x < 0) {
            _part = _Part.toolbar;
            _action = 0;
          } else if (x > 0) {
            _part = _Part.episodes;
          } else {
            _row = (_row + y).clamp(0, _titles.length - 1);
            _warmPosters();
            _episode = _title.resumeIndex;
          }
        case _Part.episodes:
          if (x < 0) {
            _part = _Part.titles;
          } else {
            _episode = (_episode + y).clamp(0, _title.episodes.length - 1);
          }
      }
    });
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if ([LogicalKeyboardKey.escape, LogicalKeyboardKey.goBack, LogicalKeyboardKey.browserBack].contains(key)) {
      if (event is KeyDownEvent) unawaited(Navigator.maybePop(context));
      return KeyEventResult.handled;
    }
    if (_busy || _resolving) return KeyEventResult.handled;
    switch (key) {
      case LogicalKeyboardKey.contextMenu:
        if (!_failed && event is KeyDownEvent) {
          if (_part == _Part.episodes && _titles.isNotEmpty && _title.episodes.length > 30) {
            unawaited(_segment());
          } else {
            unawaited(_sources());
          }
        }
      case LogicalKeyboardKey.arrowLeft:
        _move(-1, 0);
      case LogicalKeyboardKey.arrowRight:
        if (_part == _Part.episodes && _title.episodes[_episode].routes.length > 1) {
          if (event is KeyDownEvent) unawaited(_route());
        } else {
          _move(1, 0);
        }
      case LogicalKeyboardKey.arrowUp:
        _move(0, -1);
      case LogicalKeyboardKey.arrowDown:
        _move(0, 1);
      case LogicalKeyboardKey.select:
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
      case LogicalKeyboardKey.gameButtonA:
        if (event is KeyDownEvent) {
          if (_failed) {
            unawaited(_read());
          } else if (_titles.isEmpty && _action == 1) {
            unawaited(_sources());
          } else if (_titles.isEmpty && _action == 2) {
            unawaited(_navigate(1));
          } else if (_part == _Part.nav) {
            unawaited(_navigate(_nav));
          } else if (_titles.isEmpty || _part == _Part.toolbar) {
            unawaited(_option(_titles.isEmpty ? 0 : _action));
          } else {
            unawaited(_play(_episode));
          }
        }
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _filter.isEmpty || _busy,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && _filter.isNotEmpty && !_busy) setState(_showTitles);
    },
    child: Scaffold(
      backgroundColor: ink,
      body: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _key,
        child: Container(
          decoration: const BoxDecoration(
            gradient: RadialGradient(center: Alignment(.68, -.83), radius: 1.32, colors: [Color(0xff273f50), ink]),
          ),
          padding: const EdgeInsets.fromLTRB(46, 29, 46, 23),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text('在线点播', style: type(29, bold: true)),
                  const SizedBox(width: 18),
                  Expanded(
                    child: Text(
                      [
                        if (_filter.isNotEmpty) _filter,
                        if (_resolving) '正在汇总线路' else if ((_discovery?.status ?? '').isNotEmpty) _discovery!.status,
                      ].join('   '),
                      style: type(15, color: muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (_titles.isNotEmpty && !_failed && !_busy) ...[
                    _navigation(0, TvIcons.grid_view_rounded, '分类'),
                    _navigation(1, TvIcons.search_rounded, '搜索'),
                    _navigation(2, TvIcons.subscriptions_outlined, '内容源'),
                  ],
                ],
              ),
              if (_titles.isNotEmpty && !_failed && !_busy)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Row(
                    children: [
                      _button(0, TvIcons.add, '添加影片'),
                      _button(
                        1,
                        _store.autoplay ? TvIcons.playlist_play : TvIcons.play_disabled,
                        _store.autoplay ? '连播已开' : '连播已关',
                      ),
                      if (_title.series) _button(2, TvIcons.timer_outlined, '片头片尾'),
                      if (_title.subscribed)
                        _button(
                          _title.series ? 3 : 2,
                          _title.favorite ? TvIcons.bookmark : TvIcons.bookmark_outline,
                          _title.series ? (_title.favorite ? '不再追剧' : '追剧') : (_title.favorite ? '取消收藏' : '收藏'),
                        )
                      else
                        _button(_title.series ? 3 : 2, TvIcons.delete_outline, '移除'),
                      if (_title.episodes[_episode].routes.length > 1)
                        _button(_lastPlaybackAction, TvIcons.swap_horiz, '换源'),
                      if (_hasSynopsis) _button(_lastAction, TvIcons.info_outline_rounded, '简介'),
                    ],
                  ),
                ),
              if (_busy)
                Expanded(
                  child: Center(
                    child: TickerMode(
                      // A TVBox picker can stay open while the underlying operation waits.
                      enabled: ModalRoute.isCurrentOf(context) ?? true,
                      child: TvActivity(label: _loading),
                    ),
                  ),
                )
              else if (_titles.isEmpty || _failed)
                Expanded(child: _empty())
              else ...[
                const SizedBox(height: 18),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 336, child: _cards()),
                      const SizedBox(width: 32),
                      Expanded(child: _detail()),
                    ],
                  ),
                ),
                SizedBox(
                  height: 20,
                  child: Text(switch (_part) {
                    _Part.nav || _Part.toolbar => '',
                    _Part.titles => _title.series ? '右键选集' : '',
                    _Part.episodes => [
                      if (_title.episodes.length > 30) '菜单键分段',
                      if (_title.episodes[_episode].routes.length > 1) '右键换源',
                    ].join('    '),
                  }, style: type(13, color: muted)),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );

  Widget _navigation(int index, IconData icon, String label) => Padding(
    padding: const EdgeInsets.only(left: 10),
    child: ActionPill(
      icon: icon,
      label: label,
      focused: _part == _Part.nav && _nav == index,
      onTap: () => _navigate(index),
    ),
  );

  Widget _button(int i, IconData icon, String label) => Padding(
    padding: EdgeInsets.only(left: i == 0 ? 0 : 10),
    child: ActionPill(
      icon: icon,
      label: label,
      focused: _part == _Part.toolbar && _action == i,
      onTap: () => _option(i),
    ),
  );

  Widget _empty() => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          _failed
              ? '暂时无法读取影片'
              : _discovery == null
              ? '你的电影和剧集'
              : _discovery!.busy
              ? '正在搜索'
              : '没有匹配的影片',
          style: type(33, bold: true),
        ),
        const SizedBox(height: 15),
        Text(
          _failed
              ? '请检查设备存储。'
              : _store.sources.any((s) => s.cms && s.searchable)
              ? '输入片名搜索已订阅的影片'
              : '在「内容源」中添加搜索订阅',
          style: type(15, color: muted).copyWith(height: 1.65),
        ),
        const SizedBox(height: 26),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ActionPill(
              icon: _failed ? TvIcons.refresh : TvIcons.add,
              label: _failed ? '重试' : '添加影片',
              focused: _action == 0,
              onTap: _failed ? _read : _add,
            ),
            if (!_failed) ...[
              const SizedBox(width: 14),
              ActionPill(icon: TvIcons.subscriptions_outlined, label: '内容源', focused: _action == 1, onTap: _sources),
              const SizedBox(width: 14),
              ActionPill(icon: TvIcons.search_rounded, label: '搜索', focused: _action == 2, onTap: () => _navigate(1)),
            ],
          ],
        ),
      ],
    ),
  );

  Widget _highlight(bool selected, Widget child) => TvTween(
    value: selected ? 1 : 0,
    duration: const Duration(milliseconds: 150),
    child: RepaintBoundary(child: child),
    builder: (_, t, content) => Transform.scale(scale: .975 + .025 * t, child: content),
  );

  Widget _cards() {
    return RowWindow(
      first: math.max(0, _row - 2),
      total: _titles.length,
      visible: 5,
      stride: 67,
      spacing: 8,
      rowBuilder: (i) => _highlight(_part == _Part.titles && _row == i, _card(i)),
    );
  }

  Widget _card(int i) {
    final title = _titles[i];
    final lit = _part == _Part.titles && i == _row;
    final color = lit ? ink : Colors.white;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap:
          () => setState(() {
            _row = i;
            _episode = title.resumeIndex;
            _part = _Part.titles;
          }),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 15),
        decoration:
            lit
                ? const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.all(Radius.circular(14)))
                : i == _row
                ? TvGlass.surface(radius: 14, tint: const Color(0x23ffffff))
                : null,
        child: Row(
          children: [
            Icon(title.series ? TvIcons.video_library_outlined : TvIcons.movie_outlined, color: color, size: 25),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title.name,
                    style: type(17, bold: true, color: color),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    title.hasUpdate
                        ? '新增 ${title.newCount} 集  ·  更新至 ${title.episodes.length} 集'
                        : title.series
                        ? '第 ${title.resumeIndex + 1} 集   /   全 ${title.episodes.length} 集'
                        : title.episodes.first.status,
                    style: type(13, color: lit ? ink : muted),
                  ),
                ],
              ),
            ),
            if (lit) Icon(TvIcons.play_arrow_rounded, color: color),
          ],
        ),
      ),
    );
  }

  Widget _detail() {
    final current = _title.episodes[_episode];
    final info = [
      _title.genre,
      if (_title.year.isNotEmpty) _title.year,
      if (_title.rating.isNotEmpty) '${_title.rating} 分',
      if (_title.series) '共 ${_title.episodes.length} 集',
      if (current.routes.length > 1)
        if (current.pinned) '锁定 ${current.routes[current.route].label}' else '自动择优  ·  ${current.routes.length} 条线路',
    ];
    return Column(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: SizedBox(
            height: 169,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const DecoratedBox(
                  decoration: BoxDecoration(gradient: LinearGradient(colors: [Color(0xff213854), Color(0xff4a746f)])),
                ),
                Positioned(
                  right: 26,
                  top: 23,
                  child: Icon(
                    _title.series ? TvIcons.video_library_outlined : TvIcons.movie_creation_outlined,
                    size: 120,
                    color: Colors.white24,
                  ),
                ),
                if (_title.poster case final image?)
                  image.startsWith('assets/living/')
                      ? Image(
                        image: heroProvider(image),
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      )
                      : Image(
                        image: publicPoster(image),
                        fit: BoxFit.cover,
                        filterQuality: FilterQuality.low,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      ),
                const DecoratedBox(
                  decoration: BoxDecoration(gradient: LinearGradient(colors: [Color(0xe20a101b), Color(0x570a101b)])),
                ),
                Positioned(
                  left: 23,
                  bottom: 22,
                  right: 38,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_title.name, style: type(25, bold: true), maxLines: 1, overflow: TextOverflow.ellipsis),
                      const SizedBox(height: 7),
                      Text(
                        info.join('  ·  '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type(14, color: muted),
                      ),
                      if (_hasSynopsis) ...[
                        const SizedBox(height: 8),
                        GestureDetector(
                          onTap: () => _option(_lastAction),
                          child: Text(_title.description, style: type(14), maxLines: 3, overflow: TextOverflow.fade),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        RowWindow(
          first: math.max(0, _episode - 1),
          total: _title.episodes.length,
          visible: 3,
          stride: 51,
          spacing: 6,
          rowBuilder: (i) => _highlight(_part == _Part.episodes && _episode == i, _episodeCard(i)),
        ),
      ],
    );
  }

  Widget _episodeCard(int index) {
    final item = _title.episodes[index];
    final lit = _part == _Part.episodes && index == _episode;
    final color = lit ? ink : Colors.white;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _play(index),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration:
            lit
                ? const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.all(Radius.circular(12)))
                : index == _episode
                ? TvGlass.surface(radius: 12, tint: const Color(0x23ffffff))
                : null,
        child: Row(
          children: [
            Icon(TvIcons.play_arrow_rounded, size: 20, color: color),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _title.series ? item.name : '播放影片',
                style: type(15, color: color),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (item.progress > 0)
              SizedBox(width: 64, child: LinearProgressIndicator(value: item.progress, minHeight: 3, color: color)),
            const SizedBox(width: 15),
            Text(item.status, style: type(13, color: lit ? ink : muted)),
          ],
        ),
      ),
    );
  }
}

class _Timing extends StatefulWidget {
  const _Timing({required this.title, required this.autoplay});
  final VodTitle title;
  final bool autoplay;

  @override
  State<_Timing> createState() => _TimingState();
}

class _TimingState extends State<_Timing> {
  late final _times = [widget.title.introSeconds, widget.title.endingSeconds];
  int _active = 0;

  void _adjust(int row, int delta) => setState(() {
    _active = row;
    _times[row] = (_times[row] + delta).clamp(0, 300);
  });

  void _save() => Navigator.pop(context, (_times[0], _times[1]));

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowUp:
        setState(() => _active = 0);
      case LogicalKeyboardKey.arrowDown:
        setState(() => _active = 1);
      case LogicalKeyboardKey.arrowLeft:
        _adjust(_active, -5);
      case LogicalKeyboardKey.arrowRight:
        _adjust(_active, 5);
      case LogicalKeyboardKey.select:
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
      case LogicalKeyboardKey.gameButtonA:
        if (event is KeyDownEvent) _save();
      case LogicalKeyboardKey.goBack:
      case LogicalKeyboardKey.escape:
      case LogicalKeyboardKey.browserBack:
        if (event is KeyDownEvent) Navigator.pop(context);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Widget _row(int i, String label) {
    final active = i == _active;
    final color = active ? ink : Colors.white;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.only(left: 18),
      decoration:
          active
              ? const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.all(Radius.circular(15)))
              : TvGlass.surface(radius: 15, tint: const Color(0x13ffffff)),
      child: Row(
        children: [
          Expanded(child: Text(label, style: type(16, color: color, bold: active))),
          IconButton(icon: Icon(TvIcons.chevron_left, color: color), onPressed: () => _adjust(i, -5)),
          SizedBox(
            width: 80,
            child: Text(
              _times[i] == 0 ? '关闭' : '${_times[i]} 秒',
              textAlign: TextAlign.center,
              style: type(16, color: color, bold: active),
            ),
          ),
          IconButton(icon: Icon(TvIcons.chevron_right, color: color), onPressed: () => _adjust(i, 5)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Focus(
    autofocus: true,
    onKeyEvent: _key,
    child: AlertDialog(
      title: Text(widget.title.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: type(21, bold: true)),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _row(0, '跳过片头'),
            _row(1, '片尾提前连播'),
            const SizedBox(height: 8),
            Text(widget.autoplay ? '仅对这部剧生效。已有进度的集数从上次位置继续。' : '当前连播已关。开启连播后，片尾设置才会生效。', style: type(14, color: muted)),
            const SizedBox(height: 12),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _save,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text('左右调整 5 秒    确定保存', style: type(13, color: muted)),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _Playback extends StatefulWidget {
  const _Playback({required this.title, required this.autoplay, required this.save, required this.pickRoute});
  final VodTitle title;
  final bool autoplay;
  final void Function(int, [Duration?, Duration?]) save;
  final Future<bool> Function(int episode) pickRoute;

  @override
  State<_Playback> createState() => _PlaybackState();
}

class _PlaybackState extends State<_Playback> {
  late int _index = widget.title.last;
  late VodRetry _plan = VodRetry(widget.title.episodes[_index]);
  bool _switching = false;
  bool _paused = false;
  String? _hint;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void dispose() {
    _plan.cancel();
    super.dispose();
  }

  void _prepare() {
    final plan = _plan;
    if (!widget.title.subscribed || !plan.needsProbe) return;
    _switching = true;
    _hint = '正在选择播放线路';
    unawaited(
      plan.prepare().whenComplete(() {
        if (mounted && plan == _plan) {
          setState(() {
            _hint = null;
            _switching = false;
          });
        }
      }),
    );
  }

  void _change(int delta) {
    final next = _index + delta;
    if (_switching || next < 0 || next >= widget.title.episodes.length) return;
    widget.save(next);
    _index = next;
    _restart(VodRetry(widget.title.episodes[next]));
  }

  void _restart(VodRetry plan, {String? hint, bool paused = false}) {
    final newPlan = plan != _plan;
    if (newPlan) _plan.cancel();
    setState(() {
      _hint = hint;
      _plan = plan;
      _paused = paused;
      _switching = true;
    });
    // Release the previous global player handler before creating the next.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || plan != _plan) return;
      setState(() {
        _switching = false;
        if (newPlan) _prepare();
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_switching) {
      return ColoredBox(color: Colors.black, child: _hint == null ? null : Center(child: TvActivity(label: _hint!)));
    }
    final i = _index;
    final title = widget.title;
    final item = title.episodes[i];
    final plan = _plan;
    final url = plan.current.url;
    final multiple = item.routes.length > 1;
    final advance = widget.autoplay && i + 1 < title.episodes.length;
    bool current() => mounted && !_switching && plan == _plan;
    return ClipPlayer(
      key: ValueKey(i),
      asset: url,
      subtitleUrl: item.subtitle,
      headers:
          Uri.parse(url).host == 'upload.wikimedia.org'
              ? const {
                'User-Agent':
                    'GhostenLiving/1.3 (https://github.com/GhostenEditor/Ghosten-Player; personal home cinema)',
              }
              : const {},
      title: title.series ? '${title.name}  ·  ${item.name}' : title.name,
      start: title.startFor(i),
      skipEnding: advance ? Duration(seconds: title.endingSeconds) : Duration.zero,
      nextTitle: advance ? title.episodes[i + 1].name : null,
      synopsis: title.description,
      initiallyPaused: _paused,
      routeLabel: multiple ? '${plan.current.label}  ${item.pinned ? '已锁定' : '自动'}' : null,
      loadingHint: _hint,
      onPlaying: plan.started,
      stallTimeout: Duration(seconds: plan.canSwitch ? 10 : 16),
      onProgress: (position, total) {
        if (!current()) return;
        plan.confirm();
        widget.save(i, position, total);
      },
      onFailure: (problem) {
        if (!current() || !plan.advance(transient: problem.transient)) return false;
        final action = plan.retried ? '正在重试' : '正在切换到 ${plan.current.label}';
        _restart(plan, hint: '${problem.message}，$action');
        return true;
      },
      onRetry: () {
        if (current()) _restart(VodRetry(item), hint: '正在重试');
      },
      onRoute:
          multiple
              ? (paused) async {
                if (!current() || !await widget.pickRoute(i) || !current()) return false;
                _restart(VodRetry(item), paused: paused);
                return true;
              }
              : null,
      playbackList: title.episodes.length > 1 ? () => PlaybackList.series(title, i) : null,
      onChannel: title.episodes.length > 1 ? _change : null,
      onEnded: advance ? () => _change(1) : null,
    );
  }
}
