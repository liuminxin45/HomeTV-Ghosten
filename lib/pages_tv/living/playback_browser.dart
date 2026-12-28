import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'album.dart';
import 'art.dart';
import 'episode_inventory.dart';
import 'hold.dart';
import 'motion.dart';
import 'row_window.dart';
import 'tv_icons.dart';
import 'vod_library.dart';

/// A frozen, display-only snapshot in playback order. It never opens a URL or
/// writes progress while the user browses. Route indices stay in provider order.
class PlaybackList {
  const PlaybackList(this.current, this.names, {this.progress = const [], this.audio = false});
  factory PlaybackList.series(VodTitle title, int current) => PlaybackList(
    current,
    [for (final e in title.episodes) e.name],
    progress: [for (final e in title.episodes) e.watched ? 1.0 : e.progress],
  );
  final int current;
  final List<String> names;
  final List<double> progress;
  final bool audio;
}

typedef PlaybackChoice = ({int index, Duration? seek});

Future<PlaybackChoice?> showPlaybackBrowser(
  BuildContext context,
  PlaybackList list, {
  required bool Function() valid,
  String? info,
  Map<int, String> lines = const {},
  int currentLine = 0,
}) {
  if (list.current < 0 || list.current >= list.names.length || !valid()) return Future.value();
  final reduced = MediaQuery.disableAnimationsOf(context);
  return showGeneralDialog<PlaybackChoice>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '收起',
    barrierColor: const Color(0x16000000),
    transitionDuration: reduced ? Duration.zero : TvLift.enter,
    transitionBuilder:
        (_, progress, _, child) => SlideTransition(
          position: Tween(
            begin: const Offset(0, .47),
            end: Offset.zero,
          ).animate(progress.drive(CurveTween(curve: TvLift.easing))),
          child: child,
        ),
    pageBuilder: (_, _, _) => _Browser(list, valid, info, lines, currentLine),
  );
}

class _Browser extends StatefulWidget {
  const _Browser(this.list, this.valid, this.info, this.lines, this.currentLine);
  final PlaybackList list;
  final bool Function() valid;
  final String? info;
  final Map<int, String> lines;
  final int currentLine;
  @override
  State<_Browser> createState() => _BrowserState();
}

enum _Lane { items, groups, tabs, words, info }

class _BrowserState extends State<_Browser> with WidgetsBindingObserver {
  PlaybackList get list => widget.list;
  late final _slots = [for (final name in list.names) list.audio ? null : EpisodeInventory.numberOf(name)];
  late final List<int> _starts = _groups();
  late final _seasons = _slots.nonNulls.map((n) => n.season).toSet();
  late final _times = widget.lines.keys.toList()..sort();
  late final _tabs = ['队列', if (_times.isNotEmpty) '歌词', if (widget.info?.trim().isNotEmpty ?? false) '信息'];
  late int _line = widget.currentLine.clamp(0, math.max(0, _times.length - 1));
  late int _index = list.current;
  late _Lane _lane = list.audio && _tabs.length > 1 ? _Lane.tabs : _Lane.items;
  int _tab = 0;
  bool _closing = false;
  late final Timer _guard;
  bool get _motion => !MediaQuery.disableAnimationsOf(context);
  int get _group => _starts.lastIndexWhere((i) => i <= _index);

  List<int> _groups() {
    final starts = [0];
    if (!list.audio) {
      for (var i = 1; i < list.names.length; i++) {
        if (i - starts.last == 10 || _slots[i]?.season != _slots[starts.last]?.season) starts.add(i);
      }
    }
    return starts;
  }

  String _range(int group) {
    final first = _starts[group], last = (_starts.elementAtOrNull(group + 1) ?? list.names.length) - 1;
    final episode = _slots[first];
    final a = episode?.number ?? first + 1, b = _slots[last]?.number ?? last + 1;
    final prefix = episode != null && (_seasons.length > 1 || episode.season != 1) ? 'S${episode.season}  ' : '';
    return '$prefix$a${first == last ? '' : '–$b'}';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _guard = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!widget.valid()) _close();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _close();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _guard.cancel();
    super.dispose();
  }

  void _close([PlaybackChoice? result]) {
    if (!mounted || _closing || ModalRoute.isCurrentOf(context) != true) return;
    _closing = true;
    Navigator.pop(context, widget.valid() ? result : null);
  }

  void _choose(int index) {
    if (index < 0 || index >= list.names.length) return;
    _close((index: index, seek: null));
  }

  void _pickTab(int i) {
    setState(() {
      _tab = i;
      _lane = switch (_tabs[i]) {
        '歌词' => _Lane.words,
        '信息' => _Lane.info,
        _ => _Lane.items,
      };
    });
  }

  void _stepGroup(int dir) {
    final next = (_group + dir).clamp(0, _starts.length - 1);
    if (next != _group) _index = _starts[next];
  }

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (_closing || e.synthesized || e is KeyUpEvent) return KeyEventResult.handled;
    final key = e.logicalKey;
    final press = e is KeyDownEvent;
    if (const [
      LogicalKeyboardKey.escape,
      LogicalKeyboardKey.goBack,
      LogicalKeyboardKey.browserBack,
      LogicalKeyboardKey.gameButtonB,
      LogicalKeyboardKey.contextMenu,
    ].contains(key)) {
      if (press) _close();
    } else if (RemoteHold.accepts(key) || key == LogicalKeyboardKey.mediaPlayPause) {
      if (press) {
        switch (_lane) {
          case _Lane.items:
            _choose(_index);
          case _Lane.groups:
            setState(() => _lane = _Lane.items);
          case _Lane.tabs:
            _pickTab(_tab);
          case _Lane.words:
            _close((index: list.current, seek: Duration(milliseconds: _times[_line])));
          case _Lane.info:
            setState(() => _lane = _Lane.tabs);
        }
      }
    } else if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
      final dx = key == LogicalKeyboardKey.arrowRight ? 1 : -1;
      setState(() {
        switch (_lane) {
          case _Lane.items:
            _index = (_index + dx).clamp(0, list.names.length - 1);
          case _Lane.groups:
            _stepGroup(dx);
          case _Lane.tabs:
            _tab = (_tab + dx).clamp(0, _tabs.length - 1);
          case _Lane.info:
          case _Lane.words:
            _lane = _Lane.tabs;
        }
      });
    } else if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
      final up = key == LogicalKeyboardKey.arrowUp;
      if (_lane == _Lane.words) {
        setState(() => _line = (_line + (up ? -1 : 1)).clamp(0, _times.length - 1));
      } else if (press) {
        if (list.audio) {
          if (_lane == _Lane.tabs && up) {
            _pickTab(_tab);
          } else if (!up && _tabs.length > 1) {
            setState(() => _lane = _Lane.tabs);
          }
        } else if (up && _starts.length > 1) {
          setState(() => _lane = _Lane.groups);
        } else if (!up) {
          setState(() => _lane = _Lane.items);
        } else {
          _close();
        }
      }
    } else if (key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.pageUp ||
        key == LogicalKeyboardKey.channelUp ||
        key == LogicalKeyboardKey.channelDown) {
      final dir = key == LogicalKeyboardKey.pageDown || key == LogicalKeyboardKey.channelUp ? 1 : -1;
      setState(() {
        if (list.audio) {
          _index = (_index + 5 * dir).clamp(0, list.names.length - 1);
        } else {
          _stepGroup(dir);
        }
      });
    }
    return KeyEventResult.handled;
  }

  Widget _rail(int count, int index, double stride, double height, Widget Function(int) builder, {int limit = 5}) {
    final visible = math.min(limit, count);
    return SizedBox(
      width: stride * visible - 12,
      height: height,
      child: RowWindow(
        axis: Axis.horizontal,
        first: (index - visible ~/ 2).clamp(0, count - visible),
        total: count,
        visible: visible,
        stride: stride,
        spacing: 12,
        bleed: 8,
        motion: _motion,
        rowBuilder: builder,
      ),
    );
  }

  Widget _chip(String title, bool focused, bool active, VoidCallback tap) => GestureDetector(
    onTap: tap,
    child: TvLift(
      focused: focused,
      radius: 16,
      motion: _motion,
      scale: 1.055,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color:
              focused
                  ? Colors.white
                  : active
                  ? Colors.white24
                  : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Center(
          child: Text(
            title,
            style: type(
              15,
              color:
                  focused
                      ? ink
                      : active
                      ? Colors.white
                      : muted,
              bold: active || focused,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    ),
  );

  Widget _card(int i) {
    final focused = _lane == _Lane.items && _index == i;
    final playing = i == list.current;
    final progress = list.progress.elementAtOrNull(i) ?? 0;
    final name = list.names[i].trim();
    final label = name.isEmpty ? '条目 ${i + 1}' : name;
    final color = focused ? ink : Colors.white;
    final text = Text(
      label,
      style: type(list.audio ? 14 : 19, color: color, bold: true),
      textAlign: TextAlign.center,
      maxLines: list.audio ? 1 : 2,
      overflow: TextOverflow.ellipsis,
    );
    return Semantics(
      button: true,
      focused: focused,
      selected: playing,
      label: playing ? '正在播放 $label' : label,
      child: GestureDetector(
        key: ValueKey('queue-item-$i'),
        onTap: () => _choose(i),
        child: TvLift(
          focused: focused,
          scale: 1.052,
          radius: 16,
          motion: _motion,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: focused ? Colors.white : const Color(0xff383b42),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child:
                      list.audio
                          ? Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              SizedBox.square(
                                dimension: 61,
                                child: ClipRRect(borderRadius: BorderRadius.circular(7), child: AlbumArt(title: label)),
                              ),
                              const SizedBox(height: 6),
                              text,
                            ],
                          )
                          : text,
                ),
                if (playing || progress >= 1)
                  Positioned(
                    top: 6,
                    left: 9,
                    child: Icon(playing ? TvIcons.equalizer_rounded : TvIcons.check_rounded, size: 15, color: color),
                  ),
                if (!list.audio && progress > 0 && progress < 1)
                  Positioned(
                    left: 13,
                    right: 13,
                    bottom: 10,
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 2.5,
                      color: color,
                      backgroundColor: color.withValues(alpha: .22),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _body() {
    if (_lane == _Lane.words) {
      final time = Duration(milliseconds: _times[_line]);
      return SizedBox(
        height: 112,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (final i in [_line - 1, _line, _line + 1])
              Text(
                i < 0 || i >= _times.length ? ' ' : widget.lines[_times[i]]!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type(i == _line ? 22 : 14, color: i == _line ? Colors.white : Colors.white54, bold: i == _line),
              ),
            const SizedBox(height: 6),
            Text(
              '${time.inMinutes}:${(time.inSeconds % 60).toString().padLeft(2, '0')}',
              style: type(13, color: muted),
            ),
          ],
        ),
      );
    }
    if (_lane == _Lane.info) {
      return SizedBox(
        height: 112,
        child: Center(
          child: Text(
            widget.info!,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: type(19),
          ),
        ),
      );
    }
    if (list.audio) {
      // Two empty slots on each end allow even the first and last track
      // to rest in the centre without duplicating an album or wrapping.
      return _rail(
        list.names.length + 4,
        _index + 2,
        164,
        112,
        (slot) => slot < 2 || slot >= list.names.length + 2 ? const SizedBox.shrink() : _card(slot - 2),
      );
    }
    return _rail(list.names.length, _index, 164, 86, _card);
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: Focus(
        autofocus: true,
        onKeyEvent: _key,
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 27),
            child: TvGlass(
              key: const ValueKey('playback-browser'),
              radius: 26,
              tint: const Color(0xf01a1b21),
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              child: SizedBox(
                width: 808,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!list.audio) ...[
                      Row(
                        children: [
                          Text('剧集', style: type(21, bold: true)),
                          const Spacer(),
                          if (_starts.length > 1)
                            _rail(
                              _starts.length,
                              _group,
                              124,
                              32,
                              (g) => _chip(
                                _range(g),
                                _lane == _Lane.groups && g == _group,
                                g == _group,
                                () => setState(() {
                                  _index = _starts[g];
                                  _lane = _Lane.items;
                                }),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                    ],
                    _body(),
                    if (list.audio && _tabs.length > 1) ...[
                      const SizedBox(height: 14),
                      _rail(
                        _tabs.length,
                        _tab,
                        100,
                        32,
                        (i) => _chip(_tabs[i], _lane == _Lane.tabs && _tab == i, i == _tab, () => _pickTab(i)),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
