import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'art.dart';
import 'clip_player.dart';
import 'hold.dart';
import 'library.dart';
import 'media_text.dart' show mediaOrdinal;
import 'motion.dart';
import 'playback_browser.dart';
import 'short_drama.dart';
import 'trial.dart';
import 'trial_frames.dart';
import 'tv_icons.dart';
import 'video_intent.dart';
import 'video_source.dart';
import 'voice_surface.dart';

part 'video_account.dart';
part 'video_design.dart';
part 'video_play.dart';
part 'video_drama.dart';
part 'video_stage.dart';

enum _Zone { source, tabs, account, search, grid, authors }

const _mainTabs = [VideoLane.featured, VideoLane.popular, VideoLane.following, VideoLane.later, VideoLane.history];
const _shortTabs = [
  VideoLane.featured,
  VideoLane.popular,
  VideoLane.comics,
  VideoLane.liveDrama,
  VideoLane.later,
  VideoLane.history,
];
const _names = {
  VideoLane.comics: '漫剧',
  VideoLane.liveDrama: '剧情',
  VideoLane.featured: '精选',
  VideoLane.popular: '热门',
  VideoLane.following: '关注',
  VideoLane.later: '稍后看',
  VideoLane.saved: '我的收藏',
  VideoLane.history: '观看历史',
  VideoLane.related: '相关推荐',
  VideoLane.creator: '创作者',
  VideoLane.search: '搜索',
};
final _ok = {
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.gameButtonA,
};
final _cancelKeys = {
  LogicalKeyboardKey.goBack,
  LogicalKeyboardKey.browserBack,
  LogicalKeyboardKey.escape,
  LogicalKeyboardKey.gameButtonB,
};

class VideoRoom extends StatefulWidget {
  const VideoRoom({
    super.key,
    required this.library,
    required this.active,
    required this.panelFocus,
    required this.onHeader,
    required this.onSearch,
    this.onPlayDrama,
    this.onFindDrama,
    this.source,
    this.shortClock,
    this.shortSource,
  });
  final LivingLibrary library;
  final bool active;
  final FocusNode panelFocus;
  final VoidCallback onHeader, onSearch;
  final VideoSource? source;
  @visibleForTesting
  final int? shortClock;
  @visibleForTesting
  final HongGuoVideo Function()? shortSource;
  final Future<void> Function(Work, int)? onPlayDrama;
  final VoidCallback? onFindDrama;
  @override
  State<VideoRoom> createState() => VideoRoomState();
}

class VideoRoomState extends State<VideoRoom> with WidgetsBindingObserver {
  late final String _member = widget.library.member;
  late VideoSource _api = widget.source ?? BiliVideo();
  late VideoVault _vault = VideoVault(_member, service: _api.service);
  final _hold = RemoteHold();
  List<DramaCard> _dramas = const [];
  int _selectedDrama = 0, _chapter = 0, _chapterRow = -2;
  bool _chapters = false;
  DramaLookup? _lookup;
  bool _legacy = false;
  bool get _short => _vault.service == 'short';
  List<VideoLane> get _tabs => _short ? _shortTabs : _mainTabs;
  bool get _drama => _stack.isEmpty && _legacy;
  DramaCard get _featuredDrama => _dramas[_selectedDrama];
  void _paintStage(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  void _paintDrama(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  void _cancelDrama() {
    _lookup?.cancel();
    _lookup = null;
  }

  final _shelves = {for (final l in VideoLane.values) l: VideoShelf(l)};
  final _stack = <({VideoShelf shelf, _Zone zone, int author})>[];
  final _authors = <VideoAuthor>[];
  int _tab = 0, _author = 0, _generation = 0, _command = 0;
  bool _background = false, _started = false, _modal = false;
  Object? _writing;
  VideoError? _fault;
  VideoIntent? _pending;
  _Zone _zone = _Zone.grid;
  late VideoShelf _shelf = _shelves[VideoLane.featured]!;
  VideoLane get _lane => _shelf.lane;
  VideoPost? get _post => _drama ? null : _shelf.current;
  bool get _policy => mounted && !widget.library.kids && _member == widget.library.member;
  bool get _active => _policy && widget.active && !_background;
  bool get _valid => _active && (ModalRoute.of(context)?.isCurrent ?? false);
  bool get _top => [_Zone.tabs, _Zone.source, _Zone.search, _Zone.account].contains(_zone);
  bool get _network => widget.library.networkSearch;
  String? _note;
  Timer? _timer, _dwell;
  _TubeStart? _tubeStart;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.library.addListener(_policyChanged);
    if (widget.active) unawaited(_initialize());
  }

  @override
  void didUpdateWidget(VideoRoom oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active && oldWidget.active) {
      _invalidate();
      if (youtube && widget.source == null) {
        _api.close();
        _api = _create('youtube');
      }
    }
    if (widget.active && !oldWidget.active) {
      if (!_started) {
        unawaited(_initialize());
      } else if (!_shelf.loaded && !_shelf.busy) {
        unawaited(_load(_shelf));
      }
    }
  }

  bool get youtube => _api.service == 'youtube';
  String get _platform =>
      _short
          ? '短剧'
          : youtube
          ? 'YouTube'
          : '哔哩哔哩';
  String _laneName(VideoLane lane) =>
      _short && lane == VideoLane.featured
          ? 'AI 漫剧'
          : _short && lane == VideoLane.popular
          ? '新上线'
          : lane == VideoLane.history
          ? '历史'
          : youtube && lane == VideoLane.following
          ? '订阅'
          : youtube && lane == VideoLane.saved
          ? '播放列表'
          : _names[lane]!;
  VideoSource _create(String service) => switch (service) {
    'youtube' => YouTubeVideo(_member),
    'short' =>
      widget.shortSource?.call() ??
          HongGuoVideo(
            enabled:
                () =>
                    _policy && _network
                        ? widget.library.providers.where((v) => v.cms && v.searchable).map((v) => v.address)
                        : const <String>[],
          ),
    _ => widget.source?.service == 'bili' ? widget.source! : BiliVideo(),
  };
  void _switchTo(String service, {VideoIntent? pending}) {
    if (!_active || !const {'short', 'bili', 'youtube'}.contains(service) || service == _vault.service) return;
    _invalidate();
    final keep = widget.source != null && _api.service == service;
    if (!keep && !identical(widget.source, _api)) _api.close();
    setState(() {
      if (!keep) _api = _create(service);
      _vault = VideoVault(_member, service: service);
      _pending = pending;
      _fault = null;
      _started = false;
      _writing = null;
      _message = null;
      _reset();
    });
    unawaited(_initialize());
  }

  Future<void> _choosePlatform() async {
    final next = await _menu(
      '视频平台',
      ['哔哩哔哩', 'YouTube', '短剧'],
      anchor: const Offset(88, 72),
      selected:
          _short
              ? 2
              : youtube
              ? 1
              : 0,
    );
    if (next != null && _valid) _switchTo(const ['bili', 'youtube', 'short'][next]);
  }

  bool _networkPaused = false;
  void _policyChanged() {
    if (!_policy) {
      _invalidate();
      if (youtube || _short) _api.close();
      if (mounted) setState(() {});
      return;
    }
    if (!_network && _started) {
      _networkPaused = true;
      if (youtube || _short) {
        _api.close();
        _api = _create(_vault.service);
      }
      _invalidate();
      _reset();
      if (mounted) setState(() {});
    } else if (_network && _networkPaused) {
      _networkPaused = false;
      if (_active && _started && _vault.writable && !_shelf.loaded && !_shelf.busy && _shelf.error == null) {
        unawaited(_load(_shelf));
      }
    }
  }

  void _invalidate() {
    _cancelPreview(repaint: false);
    _cancelDrama();
    _generation++;
    _command++;
    _pageLoads.clear();
    _hold.cancel();
    _pending = null;
    _timer?.cancel();
    _note = null;
    for (final s in {..._shelves.values, _shelf, ..._stack.map((e) => e.shelf)}) {
      s.cancel();
    }
    if (!_vault.writable) _started = false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _background = state != AppLifecycleState.resumed;
    if (_background) {
      _invalidate();
    } else if (_active) {
      if (_resumeMessage case final message?) {
        _resumeMessage = null;
        _tell(message);
      }
      if (!_started) {
        unawaited(_initialize());
      } else if (!_shelf.loaded) {
        unawaited(_load(_shelf));
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.library.removeListener(_policyChanged);
    _invalidate();
    _api.close();
    super.dispose();
  }

  void _reset() {
    for (final l in VideoLane.values) {
      _shelves[l] = VideoShelf(l);
    }
    _stack.clear();
    _authors.clear();
    _legacy = false;
    _tab = _author = 0;
    _zone = _Zone.grid;
    _shelf = _shelves[VideoLane.featured]!;
  }

  String? _message;
  Future<String> _playerMark(VideoPost item, bool later) async {
    _message = null;
    await _mark(item, later, addOnly: true);
    return _message ?? '操作未完成';
  }

  void _tell(String text) {
    _message = text;
    if (!_valid) return;
    _timer?.cancel();
    setState(() => _note = text);
    _timer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _note = null);
    });
  }

  Future<void> _initialize() async {
    if (_started || !_active) return;
    _started = true;
    _fault = null;
    final token = _generation;
    try {
      await _vault.restore();
    } catch (e) {
      if (_active && token == _generation) {
        setState(() {
          _fault = VideoError.of(e);
          _started = false;
        });
      }
      return;
    }
    if (!_active || token != _generation) return;
    setState(() {});
    final request = _pending;
    _pending = null;
    if (request != null) {
      command(request);
    } else {
      unawaited(_load(_shelf));
    }
    if (_vault.current != null && _network) {
      unawaited(_load(_shelves[VideoLane.history]!));
    }
  }

  void _local(VideoShelf s, List<VideoPost> items) {
    final selected = s.current?.key;
    s.items = List.of(items);
    final idx = items.indexWhere((e) => e.key == selected);
    s.index = idx >= 0 ? idx : s.index.clamp(0, items.isEmpty ? 0 : items.length - 1);
    s.loaded = true;
    s.error = null;
    s.cursor = '';
  }

  // A player and the rail may hit the same page boundary at once.
  final _pageLoads = <VideoShelf, Future<void>>{};
  Future<void> _load(VideoShelf s, {bool refresh = false}) {
    final pending = _pageLoads[s];
    if (pending != null) return pending;
    final task = _fetchPage(s, refresh: refresh);
    _pageLoads[s] = task;
    return task.whenComplete(() {
      if (identical(_pageLoads[s], task)) _pageLoads.remove(s);
    });
  }

  Future<void> _fetchPage(VideoShelf s, {bool refresh = false}) async {
    if (!_active || !_vault.writable || s.busy || !refresh && s.loaded && s.cursor.isEmpty) return;
    final user = _vault.current;
    if ((youtube && (s.lane == VideoLane.later || s.lane == VideoLane.history)) ||
        (!youtube && user == null && [VideoLane.later, VideoLane.saved, VideoLane.history].contains(s.lane))) {
      setState(
        () => _local(
          s,
          s.lane == VideoLane.later
              ? _vault.later
              : s.lane == VideoLane.saved
              ? _vault.saved
              : _vault.history,
        ),
      );
      return;
    }
    if (s.lane == VideoLane.following && user == null || !_network) return;
    final g = _generation;
    bool valid() => _active && _network && g == _generation && identical(user, _vault.current);

    final fetch = s.more(
      _api,
      !youtube && s.lane == VideoLane.featured && !widget.library.personalized ? null : user,
      refresh: refresh,
      valid: valid,
      merge: _vault.merge,
    );
    if (_shelf == s) setState(() {});
    await fetch;
    if (!valid()) return;
    if (!_short && !youtube && s.lane == VideoLane.featured && s.items.isEmpty && s.error != VideoError.signedOut) {
      final popular = _shelves[VideoLane.popular]!;
      if (!popular.loaded) await _load(popular);
      if (!valid()) return;
      if (popular.items.isNotEmpty) {
        _local(s, popular.items);
      }
    }
    if (youtube && s.lane == VideoLane.featured && s.error == null) _arrangePins();
    if (!youtube && s.lane == VideoLane.following) {
      if (refresh && s.error == null) {
        _authors.clear();
        _author = 0;
      }
      final seen = _authors.map((v) => v.id).toSet();
      for (final v in s.items) {
        if (v.author.id > 0 && seen.add(v.author.id)) _authors.add(v.author);
      }
    }
    if (s.lane == VideoLane.history && _vault.marks.isNotEmpty) {
      final selected = s.current?.key;
      s.items = _vault.history;
      final i = s.items.indexWhere((e) => e.key == selected);
      s.index = i >= 0 ? i : 0;
    }
    if (_drama) return;
    if (_shelf == s && s.error != null && s.items.isNotEmpty) _tell(s.error!.message);
    setState(() {});
  }

  Future<void> _guard(Future<void> Function() work, {bool openingTube = false}) async {
    if (!_valid || _modal) return;
    _modal = true;
    if (!openingTube) _cancelPreview();
    _hold.cancel();
    try {
      await work();
    } catch (e) {
      if (_active) _tell(VideoError.of(e).message);
    } finally {
      _modal = false;
      if (_valid) widget.panelFocus.requestFocus();
    }
  }

  void _go(int i) {
    _cancelPreview(repaint: false);
    _stack.clear();
    _tab = i;
    _legacy = false;
    _cancelDrama();
    _chapters = false;
    _timer?.cancel();
    _note = null;
    _shelf = _shelves[_tabs[i]]!;
    if (!_shelf.loaded) unawaited(_load(_shelf));
  }

  void _push(VideoShelf s) {
    _cancelPreview(repaint: false);
    if (_stack.length == 8) _stack.removeAt(0);
    _stack.add((shelf: _shelf, zone: _zone, author: _author));
    setState(() {
      _shelf = s;
      _zone = _Zone.grid;
    });
    if (!s.loaded) unawaited(_load(s));
  }

  void _back() {
    if (!_valid || _modal) return;
    _hold.cancel();
    final preparing = _tubeStart != null;
    _cancelPreview();
    if (preparing) return;
    _command++;
    if (_drama) {
      if (_lookup != null) {
        setState(_cancelDrama);
      } else if (_chapters) {
        setState(() {
          _chapters = false;
        });
      } else if (_zone != _Zone.tabs) {
        setState(() {
          _zone = _Zone.tabs;
        });
      } else {
        widget.onHeader();
      }
      return;
    }
    if (_stack.isNotEmpty) {
      final prev = _stack.removeLast();
      setState(() {
        _shelf = prev.shelf;
        _zone = prev.zone;
        _author = prev.author;
      });
    } else if (_zone == _Zone.grid && _shelf.index > 0 || _zone == _Zone.authors) {
      setState(() {
        _zone = _Zone.tabs;
      });
    } else {
      widget.onHeader();
    }
  }

  void _changeTab(int i) => setState(() {
    _zone = _Zone.tabs;
    _go(i);
  });
  void _activateCard(int i) {
    setState(() {
      _shelf.index = i;
      _zone = _Zone.grid;
    });
    _tap();
  }

  void _move(int dx, int dy) {
    if (_drama) {
      _dramaMove(dx, dy);
      return;
    }
    if (_zone == _Zone.grid && dx > 0) {
      _tap(full: false);
      return;
    }
    _cancelPreview();
    if (dx < 0 && (_zone == _Zone.search || _zone == _Zone.grid || _zone == _Zone.authors && _author == 0)) {
      if (_stack.isNotEmpty) {
        _back();
      } else {
        widget.onHeader();
      }
      return;
    }
    if (_zone == _Zone.grid && dy < 0 && _shelf.index == 0 && _stack.isNotEmpty) {
      _back();
      return;
    }
    final channels = _lane == VideoLane.following && _authors.isNotEmpty;
    setState(() {
      if (_top) {
        if (dy < 0 && _zone == _Zone.tabs) {
          _zone = _Zone.account;
        } else if (dy > 0) {
          _zone = channels ? _Zone.authors : _Zone.grid;
        } else if (dx != 0) {
          if (_zone == _Zone.account) {
            if (dx < 0) _zone = _Zone.tabs;
          } else if (_zone == _Zone.search) {
            if (dx > 0) _zone = _Zone.source;
          } else if (_zone == _Zone.source) {
            _zone = dx > 0 ? _Zone.tabs : _Zone.search;
          } else if (_tab + dx < 0) {
            _zone = _Zone.source;
          } else if (_tab + dx >= _tabs.length) {
            _zone = _Zone.account;
          } else {
            _go(_tab + dx);
          }
        }
      } else if (_zone == _Zone.authors) {
        if (dy != 0) {
          _zone = dy > 0 ? _Zone.grid : _Zone.tabs;
        } else {
          _author = (_author + dx).clamp(0, _authors.length - 1);
        }
      } else if (dy < 0 && _shelf.index == 0) {
        _zone = channels ? _Zone.authors : _Zone.tabs;
      } else if (_shelf.items.isNotEmpty) {
        _shelf.index = (_shelf.index + dy).clamp(0, _shelf.items.length - 1);
        if (dy > 0 && _shelf.index + 5 >= _shelf.items.length && _shelf.cursor.isNotEmpty) unawaited(_load(_shelf));
      }
    });
  }

  bool _marked(VideoPost p, bool later) {
    final shelf = _shelves[later ? VideoLane.later : VideoLane.saved]!;
    final items =
        !youtube && _vault.current != null
            ? shelf.items
            : later
            ? _vault.later
            : _vault.saved;
    return items.any((e) => e.key == p.key);
  }

  Future<void> _mark(VideoPost p, bool later, {bool addOnly = false}) async {
    if (_writing != null || !_active || p.service != _api.service || p.collection.isNotEmpty || youtube && !later) {
      return;
    }
    final request = _writing = Object();
    final token = _generation;
    // Preserve the operation the user saw even if a cloud list arrives later.
    final intendedAdd = addOnly || !_marked(p, later);
    final user = _vault.current;
    bool valid() => _active && _network && token == _generation && identical(user, _vault.current);
    final list = _shelves[later ? VideoLane.later : VideoLane.saved]!;
    try {
      if (!youtube && user != null && !list.loaded) {
        await _load(list);
      }
      if (!valid()) return;
      if (list.error != null) throw list.error!;
      if (list.busy) throw VideoError.uncertain;
      final add = !_marked(p, later);
      if (!add && intendedAdd) {
        _tell(later ? '已在稍后看中' : '已收藏');
        return;
      }
      if (add && !intendedAdd) {
        _tell('已从清单移除');
        return;
      }
      if (youtube || user == null) {
        await _vault.toggleGuest(p, later, add);
      } else if (later) {
        await _api.later(user, p, add);
      } else {
        await _api.save(user, p, add);
      }
      if (!valid()) return;
      if (youtube || user == null) {
        _local(list, later ? _vault.later : _vault.saved);
      } else {
        list.items = [if (add) p, ...list.items.where((e) => e.key != p.key)];
        list.index = list.index.clamp(0, list.items.isEmpty ? 0 : list.items.length - 1);
      }
      _tell(add ? (later ? '已加入稍后看' : '已收藏') : (later ? '已移出稍后看' : '已取消收藏'));
    } catch (e) {
      if (valid()) {
        list.loaded = false;
        _tell(VideoError.of(e).message);
      }
    } finally {
      if (identical(_writing, request)) _writing = null;
    }
  }

  Future<void> _playTube(VideoPost p, {_TubeStart? request}) async {
    final api = _api as YouTubeVideo;
    final vault = _vault;
    final owner = vault.generation;
    final g = _generation;
    bool valid() => _policy && _network && widget.active && identical(vault, _vault) && owner == vault.generation;
    bool preparing() =>
        _valid &&
        valid() &&
        g == _generation &&
        (request == null || identical(request, _tubeStart) && _post?.key == p.key);
    final feed = _queue(p);
    final through = api.queueWindow(p, feed).last;
    final queue = await api.playQueue(p, feed, vault.current);
    final video = queue.firstWhere((v) => v.id == p.id);
    if (!preparing()) return;
    final port = await api.link.port();
    if (!preparing()) return;
    final thumbs = await _queueArtwork(api, queue, video);
    if (!preparing()) return;
    final full = request?.full ?? true;
    Future<void> launch() => _launchTube(queue, video, vault, port, thumbs, valid, full, through);
    if (request == null) return launch();
    await _guard(launch, openingTube: true);
  }

  Future<void> _launchTube(
    List<VideoPost> queue,
    VideoPost video,
    VideoVault vault,
    int port,
    Map<String, Uint8List> thumbs,
    bool Function() valid,
    bool full,
    String through,
  ) async {
    final before = TrialFrames.enter(TrialScene.player);
    final span = Trial.start('video', 'embedded');
    var status = 'error';
    VideoError? failure;
    final shelf = _shelf;
    final candidates = _queue(video);
    final after = candidates.indexWhere((v) => v.id == through) + 1;
    final inFeed = after > 0 && _lane != VideoLane.history && shelf.items.any((v) => v.key == video.key);
    final canAdvance = inFeed && (after < candidates.length || shelf.cursor.isNotEmpty);
    try {
      final result = await const MethodChannel('living/youtube').invokeMapMethod<String, dynamic>('play', {
        'id': video.id,
        'start': vault.mark(video)?.resume.inSeconds ?? 0,
        'port': port,
        'full': full,
        'more': canAdvance,
        'ids': [for (final v in queue) v.id],
        if (thumbs.isNotEmpty) 'thumbs': thumbs,
        'titles': [
          for (final v in queue) String.fromCharCodes(v.title.replaceAll(RegExp(r'[\x00-\x1f]'), ' ').runes.take(80)),
        ],
        'starts': [for (final v in queue) vault.mark(v)?.resume.inSeconds ?? 0],
        'silent': const bool.fromEnvironment('YOUTUBE_SILENT'),
      });
      if (!valid()) {
        status = 'cancel';
        return;
      }
      final code = result?['code'];
      final current = result?['cursor'];
      if (current is int && current >= 0 && current < queue.length) _selected(queue[current]);
      if (result?['top'] == true) _returnToTabs();
      final marks = result?['marks'];
      final triples =
          marks is List
              ? marks
              : result?['verified'] == true
              ? [queue.indexOf(video), result?['position'], result?['duration']]
              : const [];
      final seen = <int>{};
      var ended = false;
      if (triples.length <= queue.length * 3 && triples.length % 3 == 0) {
        for (var i = 0; i < triples.length; i += 3) {
          final id = triples[i], pos = triples[i + 1], duration = triples[i + 2];
          if (id is! int ||
              id < 0 ||
              id >= queue.length ||
              pos is! int ||
              pos < 1 ||
              pos > 864000 ||
              duration is! int ||
              duration < 0 ||
              duration > 864000 ||
              duration > 0 && pos > duration + 2 ||
              !seen.add(id)) {
            continue;
          }
          if (id == current && duration > 0 && pos >= duration - 2) ended = true;
          final v = queue[id];
          await vault.record(
            VideoMark(v, 1, pos, duration > 0 ? duration : v.seconds, DateTime.now().millisecondsSinceEpoch ~/ 1000),
          );
          if (!valid()) return;
          status = 'ok';
        }
      }
      if (canAdvance &&
          code == 0 &&
          result?['advance'] == true &&
          result?['verified'] == true &&
          result?['top'] != true &&
          current == queue.length - 1 &&
          ended &&
          identical(_shelf, shelf) &&
          valid()) {
        _scheduleContinuation(shelf, candidates, after, result?['full'] == true, vault, valid);
      }
      if (status == 'ok') {
        setState(() => _local(_shelves[VideoLane.history]!, vault.history));
      } else if (code == 0) {
        status = 'cancel';
      }
      if (code != 0) {
        status = code == -3 ? 'timeout' : 'error';
        final reason = failure = VideoError.embedded(code is int ? code : -1);
        if (_background) {
          _resumeMessage = reason.message;
        } else {
          _tell(reason.message);
        }
      }
    } finally {
      span.end(status: status, metrics: failure == null ? null : {'reason': failure.logReason});
      TrialFrames.enter(before);
    }
  }

  String? _resumeMessage;

  // At an actual page boundary the isolated player returns only a verified
  // end event. Resume after the Activity transition, never after Back or pause.
  void _scheduleContinuation(
    VideoShelf shelf,
    List<VideoPost> feed,
    int after,
    bool full,
    VideoVault vault,
    bool Function() valid,
  ) {
    final ticket = ++_command;
    final api = _api as YouTubeVideo;
    bool current() => mounted && valid() && ticket == _command && identical(_shelf, shelf) && identical(api, _api);
    Future<void> resume() async {
      for (var i = 0; i < 24 && current() && (_background || _modal); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 75));
      }
      if (!current() || !_valid || _modal || !widget.panelFocus.hasFocus) return;
      final request = _TubeStart(_post?.key ?? '', full);
      _paintStage(() => _tubeStart = request);
      bool ready() => current() && _valid && identical(request, _tubeStart);
      try {
        var pending = feed.skip(after).toList();
        // Check at most two additional windows. Private and unavailable rows
        // are skipped without issuing separate requests for each one.
        for (var i = 0; i < 2 && ready(); i++) {
          if (pending.isEmpty && shelf.cursor.isNotEmpty) {
            final seen = feed.map((v) => v.key).toSet();
            await _load(shelf);
            if (!ready()) return;
            if (shelf.error case final failure?) throw failure;
            pending =
                shelf.items.where((p) => p.collection.isEmpty && p.service == 'youtube' && seen.add(p.key)).toList();
            feed = [...feed, ...pending];
          }
          if (pending.isEmpty) continue;
          final through = api.queueWindow(pending.first, pending).last;
          final next = await api.playQueue(pending.first, pending, vault.current, continuation: true);
          if (!ready()) return;
          if (next.isEmpty) {
            pending = pending.skip(50).toList();
            continue;
          }
          final port = await api.link.port();
          if (!ready()) return;
          final thumbs = await _queueArtwork(api, next, next.first);
          if (!ready()) return;
          _selected(next.first);
          await _guard(
            () => _launchTube(next, next.first, vault, port, thumbs, valid, request.full, through),
            openingTube: true,
          );
          return;
        }
      } catch (e) {
        if (ready()) _tell(VideoError.of(e).message);
      } finally {
        if (identical(request, _tubeStart)) _cancelPreview();
      }
    }

    unawaited(resume());
  }

  // A metadata match is never permission to enable a new provider.
  // Opening the source chooser requires an explicit OK, never a dwell preview.
  Future<bool> _prepareShort(HongGuoVideo api, VideoPost post, bool full) async {
    final revision = _generation;
    bool active() => _valid && _network && revision == _generation && identical(api, _api);
    if (await api.canStart(post)) return active();
    if (!full || !active()) return false;
    final eligible = await api.candidates(post);
    if (!active()) return false;
    final sites =
        (await DramaLookup.options(
          widget.library,
          additional: true,
        )).where((site) => eligible.contains(site.address)).toList();
    if (!active()) return false;
    if (sites.isEmpty) {
      _tell('请在影视订阅中检查短剧片源');
      return false;
    }
    final multi = sites.length > 1;
    final choice = await _menu('为当前成员启用短剧片源', ['取消', if (multi) '启用下列全部站点', for (final site in sites) site.name]);
    if (!active() || choice == null || choice == 0) return false;
    final chosen = !multi || choice == 1 ? sites : [sites[choice - 2]];
    if (!await DramaLookup.enable(widget.library, chosen, active, additional: true) || !active()) return false;
    if (await api.canStart(post)) return active();
    if (active()) _tell('所选片源未收录这部短剧');
    return false;
  }

  Future<void> _play(VideoPost p, {int? episode, bool full = true}) async {
    if (!_active || !_network || p.service != _api.service) return;
    if (p.collection == 'channel') {
      _push(VideoShelf(VideoLane.creator, author: p.author));
      return;
    }
    if (p.collection == 'playlist') {
      _push(VideoShelf(VideoLane.related, post: p));
      return;
    }
    if (youtube) return _playTube(p);
    final token = _generation;
    if (_short &&
        widget.shortSource == null &&
        _api is HongGuoVideo &&
        !await _prepareShort(_api as HongGuoVideo, p, full)) {
      return;
    }
    if (!mounted || !_active || _generation != token || !_network) return;
    final account = _vault.generation;
    final shelf = _shelf;
    final videos = _queue(p).toList();
    final vault = _vault;
    bool ownsFeed() =>
        _policy && _network && identical(shelf, _shelf) && identical(vault, _vault) && vault.generation == account;
    final api = _api;
    final previous = TrialFrames.enter(TrialScene.player);
    final route = TvPageRoute<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      transitionsBuilder: (_, a, b, child) => child,
      pageBuilder:
          (_, a, b) => _VideoPlayer(
            post: p,
            episode: episode,
            full: full,
            onTop: _returnToTabs,
            items: videos,
            selected: _selected,
            hasMore: () => ownsFeed() && shelf.cursor.isNotEmpty,
            more: () async {
              final seen = videos.map((v) => v.key).toSet();
              for (var page = 0; page < 2 && ownsFeed() && shelf.cursor.isNotEmpty; page++) {
                await _load(shelf);
                if (!ownsFeed()) return const [];
                if (shelf.error case final failure?) throw failure;
                final added = _queue(p).where((v) => seen.add(v.key)).toList();
                if (added.isNotEmpty) return added;
              }
              return const [];
            },
            api: api,
            vault: vault,
            valid:
                () => _policy && widget.active && _network && identical(vault, _vault) && vault.generation == account,
            mark: _playerMark,
          ),
    );

    try {
      await Navigator.of(context).push(route);
      await route.completed;
    } finally {
      TrialFrames.enter(previous);
    }
    if (!_active) return;
    final history = _shelves[VideoLane.history]!;
    if (_vault.marks.isNotEmpty && token == _generation) {
      final cursor = history.cursor;
      _local(history, _vault.history);
      history.cursor = cursor;
    }
    if (_shelf == history) history.loaded = false;
    setState(() {});
  }

  void _arrangePins() {
    final shelf = _shelves[VideoLane.featured]!;
    final current = shelf.current;
    final posts = shelf.items.where((p) => p.collection.isEmpty).toList();
    if (posts.isEmpty) return;
    shelf.items = [posts.first, ..._vault.saved.where((p) => p.collection == 'channel'), ...posts.skip(1)];
    final at = shelf.items.indexWhere((item) => item.key == current?.key);
    shelf.index = at >= 0 ? at : shelf.index.clamp(0, shelf.items.length - 1);
  }

  Future<void> _info(VideoPost p) async {
    if (youtube && p.collection == 'channel') {
      final add = !_vault.saved.any((item) => item.key == p.key);
      final choice = await _menu(p.title, ['查看频道', if (add) '在精选中置顶' else '取消置顶']);
      if (choice == null || !_valid) return;
      if (choice == 0) return _play(p);
      final g = _generation;
      await _vault.toggleGuest(p, false, add);
      if (!_valid || g != _generation) return;
      setState(_arrangePins);
      _tell(add ? '已置顶频道' : '已取消置顶');
      return;
    }
    if (p.collection.isNotEmpty) return _play(p);
    final author = p.author;
    final options = [
      '播放',
      if (!_short && author.id > 0) '查看 ${author.name} 的主页',
      if (_marked(p, true)) '移出稍后看' else '加入稍后看',
      if (!youtube) _marked(p, false) ? '取消收藏' : '收藏',
      if (!youtube && !_short) '相关推荐',
      '视频简介',
    ];
    final i = await _menu(p.title, options);
    if (i == null || !_valid) return;
    final action = options[i];
    if (i == 0) {
      await _play(p);
    } else if (action.contains('主页')) {
      _push(VideoShelf(VideoLane.creator, author: author));
    } else if (action.contains('稍后看')) {
      await _mark(p, true);
    } else if (action.contains('收藏')) {
      await _mark(p, false);
    } else if (action == '相关推荐') {
      _push(VideoShelf(VideoLane.related, post: p));
    } else {
      final full = await _api.detail(p, _vault.current);
      if (!mounted || !_valid) return;
      await showDialog<void>(context: context, builder: (_) => _VideoSummary(full));
    }
  }

  Future<int?> _menu(String title, List<String> labels, {int selected = -1, Offset? anchor}) => showPlaybackMenu(
    context,
    anchor: anchor,
    title: title,
    rows: [for (final (i, s) in labels.indexed) (label: s, current: selected == i)],
    initial: selected < 0 ? 0 : selected,
  );
  Future<void> _openAccount() async {
    final before = _vault.generation;
    await _accounts();
    if (!mounted || before == _vault.generation) return;
    _invalidate();
    _writing = null;
    _message = null;
    if (widget.source == null) {
      // A previous account may still own queued HTTP requests or an open connection.
      _api.close();
      _api = _create(_vault.service);
    }
    setState(() {
      _reset();
    });
    unawaited(_load(_shelf));
    if (_vault.current != null) unawaited(_load(_shelves[VideoLane.history]!));
  }

  void _tap({bool hold = false, bool full = true}) {
    if (!_valid || _modal) return;
    if (_drama) {
      _dramaTap(hold);
      return;
    }
    if (_zone == _Zone.source) {
      unawaited(_guard(_choosePlatform));
      return;
    }
    if (_fault != null) {
      unawaited(_initialize());
      return;
    }
    if (!_vault.writable) return;
    if (_zone == _Zone.account) {
      if (_short) {
        _push(_shelves[VideoLane.saved]!);
        return;
      }
      unawaited(_guard(_openAccount));
      return;
    }
    if (_zone == _Zone.search) {
      _searchPlatform();
      return;
    }
    if (_zone == _Zone.tabs) {
      if (_shelf.error == VideoError.authorize || _shelf.error == VideoError.signedOut) {
        unawaited(_guard(_openAccount));
        return;
      }
      if (hold || _shelf.error != null || _shelf.loaded && _shelf.items.isEmpty) {
        unawaited(_load(_shelf, refresh: true));
      }
      _move(0, 1);
      return;
    }
    if (_zone == _Zone.authors) {
      if (_authors.isNotEmpty) _push(VideoShelf(VideoLane.creator, author: _authors[_author]));
      return;
    }
    if (!_network) {
      _tell('请在设置中开启联网搜索');
      return;
    }
    if (_shelf.error == VideoError.authorize ||
        _shelf.error == VideoError.signedOut ||
        _lane == VideoLane.following && _vault.current == null) {
      unawaited(_guard(_openAccount));
      return;
    }
    final p = _post;
    if (p == null) {
      unawaited(_load(_shelf, refresh: true));
      return;
    }
    if (hold) {
      unawaited(_guard(() => _info(p)));
    } else {
      _openStage(p, full: full);
    }
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (!_active) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (_modal) return KeyEventResult.handled;
    if (_cancelKeys.contains(k)) {
      if (e is KeyDownEvent) _back();
      return KeyEventResult.handled;
    }
    if (e is KeyDownEvent && _ok.contains(k)) _dwell?.cancel();
    Object selection() => (
      _shelf,
      _zone,
      _post?.key,
      _author,
      _generation,
      _drama,
      _selectedDrama,
      _chapter,
      _chapters,
    );
    final origin = selection();
    if (_hold.handle(
      e,
      target: origin,
      onTap: () => _tap(),
      onHold: () {
        if (mounted && _active && !_modal && widget.panelFocus.hasFocus && origin == selection()) _tap(hold: true);
      },
    )) {
      return KeyEventResult.handled;
    }
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    _command++;
    if (k == LogicalKeyboardKey.contextMenu || k == LogicalKeyboardKey.browserSearch) {
      if (e is KeyDownEvent) {
        if (k == LogicalKeyboardKey.browserSearch) {
          if (_drama) {
            _dramaSearch();
          } else {
            _searchPlatform();
          }
        } else {
          _tap(hold: true);
        }
      }
    } else if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) {
      final before = _shelf;
      _move(0, k == LogicalKeyboardKey.arrowUp ? -1 : 1);
      if (identical(before, _shelf)) _afterScroll();
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      _move(-1, 0);
    } else if (k == LogicalKeyboardKey.arrowRight) {
      _move(1, 0);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void command(VideoIntent intent) {
    if (!_active || _modal || !_network) return;
    _cancelPreview();
    if (const {VideoAction.drama, VideoAction.dramaPlay, VideoAction.dramaResume}.contains(intent.action)) {
      final local =
          intent.query.isNotEmpty &&
          dramaShelf(widget.library.agentWorks).any((v) => v.work != null && v.matches(intent.query));
      if (local || _drama && intent.query.isEmpty && intent.action != VideoAction.drama) {
        _dramaCommand(intent);
      } else if (!_short) {
        _switchTo('short', pending: intent);
      } else if (!_vault.writable) {
        _pending = intent;
      } else {
        unawaited(_shortCommand(intent));
      }
      return;
    }
    if (_drama && intent.action == VideoAction.choose) {
      final index = intent.index - 1;
      if (index >= 0 && index < _dramas.length) {
        setState(() {
          _selectedDrama = index;
          _zone = _Zone.grid;
          _chapters = false;
        });
        _dramaTap(false);
      }
      return;
    }
    if (_drama) {
      setState(() {
        _go(0);
        _zone = _Zone.tabs;
      });
    }
    final target =
        intent.batch != null ||
                _short &&
                    const {VideoAction.accounts, VideoAction.following}.contains(intent.action) &&
                    intent.service.isEmpty
            ? 'bili'
            : intent.service;
    if (target.isNotEmpty && target != _vault.service) {
      _switchTo(target, pending: intent);
      return;
    }
    if (!_vault.writable) {
      _pending = intent;
      return;
    }
    final p = _post;
    if (!_shelves[VideoLane.featured]!.loaded && _shelf.lane == VideoLane.featured && !_shelf.busy) {
      unawaited(_load(_shelf));
    }
    switch (intent.action) {
      case VideoAction.drama:
      case VideoAction.dramaPlay:
      case VideoAction.dramaResume:
        return;
      case VideoAction.accounts:
        unawaited(_guard(_openAccount));
      case VideoAction.open:
      case VideoAction.popular:
      case VideoAction.following:
      case VideoAction.queue:
        setState(() {
          _go(switch (intent.action) {
            VideoAction.popular => 1,
            VideoAction.following => 2,
            VideoAction.queue => _tabs.indexOf(VideoLane.later),
            _ => 0,
          });
          _zone = _Zone.grid;
        });
      case VideoAction.find:
        final section = VideoShelf(VideoLane.search, query: intent.query);
        if (intent.batch case final result?) {
          _local(section, result.posts);
          section.cursor = result.next;
          section.index = (intent.index - 1).clamp(0, section.items.isEmpty ? 0 : section.items.length - 1);
        }
        _push(section);
        if (intent.index > 0 && intent.index <= section.items.length && section.current != null) {
          unawaited(_guard(() => _play(section.current!)));
        }
      case VideoAction.history:
      case VideoAction.favorites:
        _push(_shelves[intent.action == VideoAction.history ? VideoLane.history : VideoLane.saved]!);
      case VideoAction.enqueueLatest:
        if (p == null || _top || p.author.id <= 0) {
          _tell('请先选择一位创作者');
          return;
        }
        unawaited(_queueLatest(p.author, intent.index));
      case VideoAction.author:
      case VideoAction.latest:
        if (intent.query.isNotEmpty) {
          unawaited(_creator(intent));
        } else if (p != null) {
          _push(VideoShelf(VideoLane.creator, author: p.author));
        } else {
          _tell('请先选择一个视频');
        }
      case VideoAction.related:
        if (p != null) {
          _push(youtube ? VideoShelf(VideoLane.creator, author: p.author) : VideoShelf(VideoLane.related, post: p));
        }
      case VideoAction.later:
      case VideoAction.save:
        if (youtube && intent.action == VideoAction.save) {
          _tell('YouTube 为只读，可加入本机稍后看');
          return;
        }
        if (p != null && !_top) unawaited(_guard(() => _mark(p, intent.action == VideoAction.later, addOnly: true)));
      case VideoAction.choose:
        final i = intent.index - 1;
        if (i >= 0 && i < _shelf.items.length) {
          setState(() {
            _zone = _Zone.grid;
            _shelf.index = i;
          });
          _tap();
        } else {
          _tell('没有这个序号的视频');
        }
    }
  }

  Future<void> _queueLatest(VideoAuthor author, int count) async {
    if (count < 1 || count > 10) return;
    final serial = ++_command;
    final token = _generation;
    bool valid() => _valid && serial == _command && token == _generation && _network;
    _tell('正在查看最新投稿');
    try {
      final result = await _api.load(VideoLane.creator, _vault.current, author: author);
      if (!valid()) return;
      final seen = <String>{};
      final entries =
          result.posts
              .where((p) => p.author.id == author.id && p.author.channel == author.channel && seen.add(p.key))
              .take(count)
              .toList();
      if (entries.isEmpty) {
        _tell('暂时没有可确认的投稿');
        return;
      }
      await _guard(() async {
        final label = '将 ${author.name} 的 ${entries.length} 条视频加入稍后看？';
        final choice = await _menu(label, ['取消', '加入稍后看']);
        if (choice != 1 || !valid()) return;
        int confirmed = 0;
        for (final p in entries) {
          if (!valid()) return;
          await _mark(p, true, addOnly: true);
          if (!valid() || !_marked(p, true)) break;
          confirmed++;
        }
        if (valid() && confirmed > 0) {
          _tell(confirmed == entries.length ? '稍后看已包含 $confirmed 条视频' : '已确认 $confirmed 条，其余请刷新后查看');
        }
      });
    } catch (e) {
      if (valid()) _tell(VideoError.of(e).message);
    }
  }

  Future<void> _creator(VideoIntent intent) async {
    final request = ++_command;
    final token = _generation;
    _tell('正在查找创作者');
    try {
      final result = await _api.load(VideoLane.search, _vault.current, query: intent.query);
      if (!_valid || token != _generation || request != _command) return;
      String clean(String v) => v.toLowerCase().replaceAll(RegExp(r'\s+'), '');
      final candidates = {
        for (final p in result.posts)
          if (clean(p.author.name) == clean(intent.query)) p.author.id: p.author,
      };
      setState(() => _note = null);
      if (candidates.length == 1) {
        _push(VideoShelf(VideoLane.creator, author: candidates.values.single));
      } else {
        _push(
          VideoShelf(VideoLane.search, query: intent.query)
            ..loaded = true
            ..items = result.posts
            ..cursor = result.next,
        );
        _tell('未确认唯一的创作者，请选择视频');
      }
    } catch (e) {
      if (request == _command && token == _generation) _tell(VideoError.of(e).message);
    }
  }

  VoiceTarget _capture() {
    _cancelPreview();
    final g = _generation;
    final saved = (_shelf, _zone, _post?.key, _shelf.index);
    final dramaFocus = (_drama, _selectedDrama, _chapters, _chapter);
    VideoIntent? selected;
    return VoiceTarget(
      allowed: _active && !_modal && _network && _lookup == null && (_drama || _vault.writable),
      video: (text) {
        selected ??= videoIntent(text, inVideo: true, inDrama: _drama || _short);
        return selected != null;
      },
      onVoiceEnd: (restore) {
        if (!restore ||
            !_valid ||
            g != _generation ||
            saved != (_shelf, _zone, _post?.key, _shelf.index) ||
            dramaFocus != (_drama, _selectedDrama, _chapters, _chapter) ||
            selected == null) {
          return;
        }
        command(selected!);
      },
    );
  }

  @override
  Widget build(BuildContext context) =>
      !_policy
          ? const SizedBox.shrink()
          : VoiceSurface(
            capture: _capture,
            child: PopScope(
              canPop: !_active,
              onPopInvokedWithResult: (popped, _) {
                if (!popped && _active) _back();
              },
              child: Focus(
                focusNode: widget.panelFocus,
                onKeyEvent: _key,
                onFocusChange: (v) {
                  if (!v) {
                    _hold.cancel();
                    _cancelPreview();
                  }
                },
                child: _TubeScope(
                  api: _active && _network && _api is YouTubeVideo ? _api as YouTubeVideo : null,
                  child: _design(),
                ),
              ),
            ),
          );
}
