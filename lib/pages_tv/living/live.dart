import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'activity.dart';
import 'art.dart';
import 'clip_player.dart';
import 'hold.dart';
import 'live_data.dart';
import 'live_editor.dart';
import 'motion.dart';
import 'row_window.dart';
import 'trial.dart';
import 'tv_icons.dart';

class LivePage extends StatefulWidget {
  const LivePage({super.key, this.panelFocus, this.onHeader, this.active = false, this.visible = true});
  final bool visible;

  final FocusNode? panelFocus;
  final VoidCallback? onHeader;
  final bool active;

  @override
  State<LivePage> createState() => _LivePageState();
}

enum _Area { group, list, actions, guide }

enum _SourceAction { edit, refresh, remove }

class _LivePageState extends State<LivePage> {
  final _standalone = FocusNode(debugLabel: 'Live channels');
  final _hold = RemoteHold();
  bool _pressed = false;
  void _cancelHold() {
    _hold.cancel();
    _pressed = false;
  }

  FocusNode get _focus => widget.panelFocus ?? _standalone;
  bool get _embedded => widget.panelFocus != null;
  bool get _active => !_embedded || widget.active;
  final _guides = <LiveSource, LiveGuide>{};
  final _guideErrors = <LiveSource>{};
  final _fetching = <LiveSource>{};
  final _loaded = <LiveSource, DateTime>{};
  late final Timer _clock;
  Timer? _delay;
  List<LiveSource> _sources = [];
  Set<String> _saved = {};
  String? _last;

  _Area _area = _Area.list;
  int _group = 0;
  int _row = 0;
  int _action = 0;
  int _show = 0;
  List<LiveChannel> _all = [];
  List<LiveChannel> _rows = [];
  List<String> _groups = [];
  bool _busy = true;
  bool _readFailed = false;
  DateTime _now = DateTime.now();

  LiveChannel get _channel => _rows[_row];
  LiveSource get _source => _sources.firstWhere((s) => _channel.id.startsWith('${s.id}:'));
  List<LiveProgram> get _programs =>
      (_guides[_source]?[_channel.id] ?? const <LiveProgram>[]).where((p) => p.end.isAfter(_now)).toList();

  @override
  void initState() {
    super.initState();
    unawaited(_restore());
    _clock = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!widget.visible) return;
      setState(() => _now = DateTime.now());
      _requestGuide();
    });
  }

  @override
  void didUpdateWidget(LivePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) _cancelHold();
    if (widget.visible != oldWidget.visible) {
      _now = DateTime.now();
      _requestGuide();
    }
  }

  @override
  void dispose() {
    _delay?.cancel();
    _clock.cancel();
    _standalone.dispose();
    _cancelHold();
    super.dispose();
  }

  Future<void> _restore() async {
    setState(() => _busy = true);
    final span = Trial.start('live', 'load');
    try {
      final data = await LiveVault.read();
      if (!mounted) {
        span.end(status: 'cancel');
        return;
      }
      setState(() {
        _readFailed = false;
        _saved = data.saved;
        _last = data.last;
        _index(data.sources, data.last);
      });
      span.end(metrics: {'count': _all.length});
    } on Object {
      span.end(status: 'error');
      if (mounted) setState(() => _readFailed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _index(List<LiveSource> sources, String? selected) {
    _sources = sources;
    _all = [for (final source in sources) ...source.channels];
    final ids = _all.map((c) => c.id).toSet();
    _saved.retainAll(ids);
    if (!ids.contains(_last)) _last = null;
    _area = _Area.list;
    _selectGroup(0, selected: selected);
  }

  void _selectGroup(int index, {String? selected}) {
    _groups = ['全部频道', '我的收藏', ..._all.map((c) => c.group).toSet()];
    _group = index;
    _rows = switch (_group) {
      0 => _all,
      1 => _all.where((c) => _saved.contains(c.id)).toList(),
      _ => _all.where((c) => c.group == _groups[_group]).toList(),
    };
    _row = selected == null ? 0 : math.max(0, _rows.indexWhere((c) => c.id == selected));
    _requestGuide();
  }

  void _requestGuide() {
    _delay?.cancel();
    if (!widget.visible || _rows.isEmpty || _source.guide.isEmpty) return;
    final source = _source;
    if (_fetching.contains(source)) return;
    final last = _loaded[source];
    if (last != null && _now.difference(last) < Duration(minutes: _guideErrors.contains(source) ? 5 : 120)) return;
    _delay = Timer(const Duration(milliseconds: 250), () async {
      _fetching.add(source);
      try {
        final guide = await compute(loadLiveGuide, source);
        if (!mounted || !_sources.contains(source)) return;
        _guides[source] = guide;
        _guideErrors.remove(source);
      } on Object {
        if (mounted && _sources.contains(source)) _guideErrors.add(source);
      } finally {
        _fetching.remove(source);
        if (mounted && _sources.contains(source)) setState(() => _loaded[source] = DateTime.now());
      }
    });
  }

  void _notice(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 3)));
  }

  Future<void> _edit([LiveSource? original]) async {
    final result = await showDialog<LiveSource>(
      context: context,
      builder:
          (_) =>
              LiveEditor(initial: original, offerDemo: original == null && !_sources.any((s) => s.url == liveDemoUrl)),
    );
    if (!mounted || result == null) return;
    if (_sources.any((s) => s != original && s.url == result.url)) {
      _notice('这个直播源已经添加。');
      return;
    }
    await _replace(original, result);
  }

  Future<void> _replace(LiveSource? original, LiveSource? replacement) async {
    final next = [..._sources];
    final target = original == null ? replacement!.channels.first.id : _channel.id;
    if (replacement == null) {
      next.remove(original);
    } else if (original == null) {
      next.add(replacement);
    } else {
      next[next.indexOf(original)] = replacement;
    }
    final demo = next.indexWhere((s) => s.url == liveDemoUrl);
    if (demo >= 0) next.add(next.removeAt(demo));
    setState(() => _busy = true);
    try {
      await LiveVault.saveSources(next);
      if (!mounted) return;
      setState(() {
        _loaded.remove(original);
        _guides.remove(original);
        _guideErrors.remove(original);
        _index(next, target);
      });
      await Future.wait([LiveVault.saveFavorites(_saved), LiveVault.saveLast(_last)]);
      if (replacement != null && replacement.guide.isEmpty && replacement.suggestedGuide.isNotEmpty) {
        _notice('已发现节目单，可在「来源」的编辑页选用。');
      }
    } on Object catch (e) {
      _notice(e is LiveError ? e.message : '无法保存频道数据，请检查设备存储。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _manage() async {
    final source = _source;
    final chosen = await showDialog<_SourceAction>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(source.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            content: Text('${source.playlist ? "M3U 频道列表" : "单个频道"}   ·   ${source.channels.length} 个频道'),
            actions: [
              FilledButton(
                autofocus: true,
                onPressed: () => Navigator.pop(ctx, _SourceAction.edit),
                child: const Text('编辑'),
              ),
              FilledButton(onPressed: () => Navigator.pop(ctx, _SourceAction.refresh), child: const Text('刷新')),
              FilledButton(onPressed: () => Navigator.pop(ctx, _SourceAction.remove), child: const Text('移除来源')),
            ],
          ),
    );
    if (!mounted) return;
    switch (chosen) {
      case null:
        return;
      case _SourceAction.edit:
        await _edit(source);
      case _SourceAction.refresh:
        setState(() => _busy = true);
        try {
          final next = await compute(loadLiveSource, source);
          if (mounted) await _replace(source, next);
        } on Object {
          _notice('刷新失败，已保留原有频道。');
        } finally {
          if (mounted) setState(() => _busy = false);
        }
      case _SourceAction.remove:
        final remove = await showDialog<bool>(
          context: context,
          builder:
              (ctx) => AlertDialog(
                title: const Text('移除这个直播源？'),
                content: Text('将从这台电视删除该来源的 ${source.channels.length} 个频道和相应的收藏记录。'),
                actions: [
                  FilledButton(autofocus: true, onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
                  FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确认移除')),
                ],
              ),
        );
        if (mounted && (remove ?? false)) await _replace(source, null);
    }
  }

  Future<void> _favorite() async {
    final id = _channel.id;
    final saved = {..._saved};
    if (!saved.remove(id)) saved.add(id);
    setState(() => _busy = true);
    try {
      await LiveVault.saveFavorites(saved);
      if (!mounted) return;
      setState(() {
        _saved = saved;
        if (_group == 1) {
          _selectGroup(1);
          _area = _rows.isEmpty ? _Area.group : _Area.list;
        }
      });
    } on Object {
      _notice('未能保存收藏。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _tune(int row) {
    setState(() {
      _row = row;
      _last = _channel.id;
      _area = _Area.list;
    });
    unawaited(LiveVault.saveLast(_last).catchError((Object _) => _notice('未能记住频道。')));
  }

  Future<void> _play(int row) async {
    if (_busy) return;
    _tune(row);
    await Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => _LivePlayer(channels: _rows, initial: row, onChanged: _tune),
      ),
    );
    if (mounted) {
      if (_active) _focus.requestFocus();
      setState(() => _now = DateTime.now());
      _requestGuide();
    }
  }

  void _perform(int action) {
    if (_busy) return;
    setState(() {
      _area = _Area.actions;
      _action = action;
    });
    switch (action) {
      case 0:
        unawaited(_favorite());
      case 1:
        if (_programs.isEmpty) {
          unawaited(_edit(_source));
        } else {
          setState(() {
            _area = _Area.guide;
            _show = 0;
          });
        }
      case 2:
        unawaited(_manage());
      case 3:
        unawaited(_edit());
    }
  }

  void _move(int x, int y) {
    if (_all.isEmpty) return;
    setState(() {
      switch (_area) {
        case _Area.list:
          if (x < 0 || (y < 0 && _row == 0)) {
            _area = _Area.group;
          } else if (x > 0) {
            _area = _Area.actions;
            _action = 0;
          } else {
            _row = (_row + y).clamp(0, _rows.length - 1);
            _requestGuide();
          }
        case _Area.group:
          if (x != 0) _selectGroup((_group + x) % _groups.length);
          if (y > 0 && _rows.isNotEmpty) _area = _Area.list;
        case _Area.actions:
          if (y != 0 || (x < 0 && _action == 0)) {
            _area = _Area.list;
          } else {
            _action = (_action + x).clamp(0, 3);
          }
        case _Area.guide:
          if (x < 0) {
            _area = _Area.actions;
          } else {
            _show = (_show + y).clamp(0, math.max(0, _programs.length - 1));
          }
      }
    });
  }

  void _quickActions(int index) {
    if (_busy || _rows.isEmpty) return;
    setState(() {
      _row = index;
      _area = _Area.actions;
      _action = 0;
    });
    _requestGuide();
  }

  void _select() {
    if (_readFailed) {
      unawaited(_restore());
    } else if (_all.isEmpty) {
      unawaited(_edit());
    } else {
      switch (_area) {
        case _Area.group:
          if (_rows.isNotEmpty) setState(() => _area = _Area.list);
        case _Area.list:
          unawaited(_play(_row));
        case _Area.actions:
          _perform(_action);
        case _Area.guide:
          setState(() => _area = _Area.actions);
      }
    }
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (!_active) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if ([LogicalKeyboardKey.goBack, LogicalKeyboardKey.escape, LogicalKeyboardKey.browserBack].contains(key)) {
      if (event is KeyDownEvent) {
        _cancelHold();
        unawaited(Navigator.maybePop(context));
      }
      return KeyEventResult.handled;
    }
    if (_embedded &&
        ((key == LogicalKeyboardKey.arrowUp && (_area == _Area.group || _all.isEmpty)) ||
            (key == LogicalKeyboardKey.arrowLeft && (_all.isEmpty || _area == _Area.group && _group == 0)))) {
      if (event is KeyDownEvent) {
        _cancelHold();
        widget.onHeader?.call();
      }
      return KeyEventResult.handled;
    }
    if (_busy) {
      _cancelHold();
      return KeyEventResult.handled;
    }
    if (_hold.handle(
      event,
      onTap: _select,
      onHold: () {
        if (!mounted || !_active || !node.hasFocus) return;
        setState(() => _pressed = false);
        if (_area == _Area.list && _rows.isNotEmpty) _quickActions(_row);
      },
    )) {
      if (event is KeyDownEvent || event is KeyUpEvent) setState(() => _pressed = event is KeyDownEvent);
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    _cancelHold();
    switch (key) {
      case LogicalKeyboardKey.arrowLeft:
        _move(-1, 0);
      case LogicalKeyboardKey.arrowRight:
        _move(1, 0);
      case LogicalKeyboardKey.arrowUp:
        _move(0, -1);
      case LogicalKeyboardKey.arrowDown:
        _move(0, 1);
      case LogicalKeyboardKey.contextMenu:
        if (event is KeyDownEvent && _rows.isNotEmpty) _perform(2);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  String _time(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: _embedded || _area != _Area.guide,
    onPopInvokedWithResult: (didPop, _) {
      if (didPop || !_active) return;
      _cancelHold();
      if (_area == _Area.guide) {
        setState(() => _area = _Area.actions);
      } else if (_area == _Area.actions) {
        setState(() => _area = _Area.list);
      } else {
        widget.onHeader?.call();
      }
    },
    child: Scaffold(
      backgroundColor: ink,
      body: Focus(
        autofocus: !_embedded,
        focusNode: _focus,
        onFocusChange: (focused) {
          if (!focused) _cancelHold();
        },
        onKeyEvent: _key,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const RepaintBoundary(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment(.52, -.55),
                    radius: 1.25,
                    colors: [Color(0xff242a38), ink],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(48, 44, 48, 35),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!_embedded || _all.isNotEmpty)
                    Row(
                      children: [
                        Text(_embedded ? '频道列表' : '直播', style: type(23, bold: true)),
                        const Spacer(),
                        if (_busy && _all.isNotEmpty) ...[
                          const SizedBox.square(dimension: 16, child: TvActivity(size: 16)),
                          const SizedBox(width: 14),
                        ],
                      ],
                    ),
                  if (_busy && _all.isEmpty)
                    const Expanded(child: Center(child: TvActivity()))
                  else if (_all.isEmpty)
                    Expanded(child: _empty())
                  else ...[
                    const SizedBox(height: 20),
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(width: 340, child: _list()),
                          const SizedBox(width: 54),
                          if (_rows.isNotEmpty)
                            Expanded(child: _area == _Area.guide ? _schedule() : _details())
                          else
                            Expanded(child: Center(child: Text('在频道上长按确定，可添加收藏', style: type(16, color: muted)))),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _empty() => Align(
    alignment: const Alignment(0, -.18),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TvGlass(
          radius: 36,
          padding: const EdgeInsets.all(17),
          tint: const Color(0x24ffffff),
          child: Icon(
            _readFailed ? TvIcons.error_outline_rounded : TvIcons.sensors_rounded,
            size: 38,
            color: Colors.white,
          ),
        ),
        const SizedBox(height: 15),
        Text(_readFailed ? '暂时无法读取直播源' : '还没有频道', style: type(25, bold: true)),
        const SizedBox(height: 10),
        Text(_readFailed ? '请检查电视的存储空间后重试' : '可用手机扫码导入频道和节目单', style: type(15, color: muted)),
        const SizedBox(height: 23),
        ActionPill(
          icon: _readFailed ? TvIcons.refresh : TvIcons.add_rounded,
          label: _readFailed ? '重新读取' : '添加频道',
          focused: _active,
          pressed: _pressed,
          onTap: _select,
        ),
      ],
    ),
  );

  Widget _list() {
    final count = _embedded ? 5 : 6;
    final first = (_row - count ~/ 2).clamp(0, math.max(0, _rows.length - count)).toInt();
    final lit = _active && _area == _Area.group;
    final color = lit ? ink : Colors.white;
    return Column(
      children: [
        TvLift(
          focused: lit,
          pressed: _pressed && lit,
          rim: false,
          motion: widget.visible,
          scale: 1.02,
          radius: 20,
          child: Container(
            height: 40,
            decoration:
                lit
                    ? const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.all(Radius.circular(20)))
                    : TvGlass.surface(radius: 20, tint: const Color(0x19ffffff)),
            child: Row(
              children: [
                IconButton(icon: Icon(TvIcons.chevron_left, color: color), onPressed: () => _changeGroup(-1)),
                Expanded(
                  child: Text(
                    _groups[_group],
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type(16, color: color, bold: true),
                  ),
                ),
                IconButton(icon: Icon(TvIcons.chevron_right, color: color), onPressed: () => _changeGroup(1)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        if (_rows.isEmpty)
          Padding(padding: const EdgeInsets.all(24), child: Text('还没有收藏频道', style: type(15, color: muted))),
        if (_rows.isNotEmpty)
          RowWindow(
            key: ValueKey(_group),
            first: first,
            total: _rows.length,
            visible: count,
            stride: 57,
            bleed: 4,
            motion: widget.visible,
            rowBuilder: _channelRow,
          ),
      ],
    );
  }

  void _changeGroup(int delta) => setState(() {
    _area = _Area.group;
    _selectGroup((_group + delta) % _groups.length);
  });

  Widget _channelRow(int i) {
    final c = _rows[i];
    final lit = _active && i == _row && _area == _Area.list;
    final color = lit ? ink : Colors.white;
    return Semantics(
      focused: lit,
      button: true,
      child: GestureDetector(
        onTap: () => _play(i),
        onLongPress: () => _quickActions(i),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: TvLift(
            focused: lit,
            pressed: _pressed && lit,
            motion: widget.visible,
            scale: 1.019,
            radius: 12,
            rim: false,
            child: Container(
              height: 51,
              padding: const EdgeInsets.symmetric(horizontal: 15),
              decoration:
                  lit
                      ? const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.all(Radius.circular(12)))
                      : i == _row
                      ? TvGlass.surface(radius: 12, tint: const Color(0x19ffffff))
                      : null,
              child: Row(
                children: [
                  SizedBox(
                    width: 45,
                    child: Text((i + 1).toString().padLeft(2, '0'), style: type(13, color: lit ? ink : muted)),
                  ),
                  Expanded(
                    child: Text(
                      c.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type(16, bold: lit, color: color),
                    ),
                  ),
                  if (c.id == _last) Text('上次', style: type(12, color: lit ? ink : muted)),
                  if (_saved.contains(c.id))
                    Padding(
                      padding: const EdgeInsets.only(left: 9),
                      child: Icon(TvIcons.favorite, color: lit ? ink : const Color(0xffed99a7), size: 16),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _details() {
    final source = _source;
    final saved = _saved.contains(_channel.id);
    final actions = _active && _area == _Area.actions;
    final group = _channel.group;
    final shows = _programs;
    final current = shows.firstOrNull;
    final playing = current != null && current.playing(_now);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (group.isNotEmpty && group != _groups[_group] && group != _channel.name) ...[
            Text(group, style: type(14, color: muted), maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 11),
          ],
          Text(_channel.name, style: type(31, bold: true), maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 18),
          if (source.url == liveDemoUrl)
            Text(
              '开放电影《大雄兔》 · Blender Foundation\n由 Mux 提供 HLS 点播测试，播放需要网络。',
              style: type(15, color: muted).copyWith(height: 1.65),
            )
          else if (current == null) ...[
            if (source.guide.isNotEmpty)
              Text(
                _guideErrors.contains(source)
                    ? '节目单读取失败，请在来源中刷新。'
                    : _guides.containsKey(source)
                    ? '未来 24 小时暂无匹配的节目。'
                    : '正在读取节目单…',
                style: type(15, color: muted),
              ),
          ] else ...[
            Text(
              '${playing ? '正在播出' : '即将播出'}    ${_time(current.start)} – ${_time(current.end)}',
              style: type(14, color: muted),
            ),
            const SizedBox(height: 7),
            Text(current.title, style: type(22, bold: true), maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 16),
            if (playing)
              LinearProgressIndicator(
                value:
                    _now.difference(current.start).inMilliseconds /
                    current.end.difference(current.start).inMilliseconds,
                color: Colors.white,
                backgroundColor: Colors.white24,
                minHeight: 3,
              ),
            const SizedBox(height: 12),
            for (final show in shows.skip(1).take(2)) _program(show),
          ],
          const Spacer(),
          if (actions)
            Row(
              children: [
                _button(0, saved ? TvIcons.favorite : TvIcons.favorite_border, saved ? '已收藏' : '收藏'),
                _button(1, TvIcons.calendar_month_outlined, '节目单'),
                _button(2, TvIcons.tune, '来源'),
                _button(3, TvIcons.add, '添加'),
              ],
            ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  Widget _button(int i, IconData icon, String title) => Padding(
    padding: const EdgeInsets.only(right: 10),
    child: ActionPill(
      label: title,
      icon: icon,
      focused: _active && _area == _Area.actions && _action == i,
      pressed: _pressed && _action == i,
      onTap: () => _perform(i),
    ),
  );

  Widget _schedule() {
    final shows = _programs;
    final row = math.min(_show, shows.length - 1);
    final count = _embedded ? 7 : 8;
    final first = (row - 3).clamp(0, math.max(0, shows.length - count)).toInt();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${_channel.name}   ·   未来 24 小时',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: type(19, bold: true),
        ),
        const SizedBox(height: 17),
        RowWindow(
          first: first,
          total: shows.length,
          visible: count,
          stride: 41,
          bleed: 5,
          motion: widget.visible,
          rowBuilder: (i) => _program(shows[i], focused: _active && i == row),
        ),
      ],
    );
  }

  Widget _program(LiveProgram show, {bool focused = false}) => TvLift(
    focused: focused,
    pressed: _pressed && focused,
    scale: 1.013,
    motion: widget.visible,
    rim: false,
    radius: 8,
    child: Container(
      height: 41,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(color: focused ? Colors.white : null, borderRadius: BorderRadius.circular(8)),
      child: Row(
        children: [
          SizedBox(
            width: 115,
            child: Text(
              '${show.start.day == _now.day
                  ? ''
                  : show.start.isAfter(_now)
                  ? '明天 '
                  : '昨天 '}${_time(show.start)}',
              style: type(14, color: focused ? ink : muted),
            ),
          ),
          Expanded(
            child: Text(
              show.title,
              style: type(15, color: focused ? ink : Colors.white),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    ),
  );
}

class _LivePlayer extends StatefulWidget {
  const _LivePlayer({required this.channels, required this.initial, required this.onChanged});
  final List<LiveChannel> channels;
  final int initial;
  final ValueChanged<int> onChanged;

  @override
  State<_LivePlayer> createState() => _LivePlayerState();
}

class _LivePlayerState extends State<_LivePlayer> {
  late int _row = widget.initial;
  final _trialTrace = Trial.trace();
  bool _changing = false;

  void _switch(int delta) {
    if (_changing || widget.channels.length < 2) return;
    Trial.event('live', 'switch_route', trace: _trialTrace);
    setState(() {
      _changing = true;
      _row = (_row + delta) % widget.channels.length;
    });
    widget.onChanged(_row);
    // The plugin has a single global channel. Dispose the old controller
    // before installing the new controller's callback on the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _changing = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_changing) return const ColoredBox(color: Colors.black);
    final channel = widget.channels[_row];
    return ClipPlayer(
      key: ValueKey(channel.id),
      trial: (trace: _trialTrace, local: false, fresh: false),
      onPlaying:
          (elapsed) => Trial.event(
            'live',
            'first_frame',
            trace: _trialTrace,
            ms: elapsed.inMilliseconds,
            metrics: {'reason': 12},
          ),
      asset: channel.url,
      title: channel.name,
      start: Duration.zero,
      onProgress: (_, _) {},
      isLive: channel.url != liveDemoUrl,
      onChannel: _switch,
    );
  }
}
