import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'album.dart';
import 'art.dart';
import 'hold.dart';
import 'initials.dart';
import 'library.dart';
import 'motion.dart' show GlassEdge, TvLift, TvMotion, TvTween;
import 'music.dart' show MusicPage;
import 'music_deck.dart';
import 'music_library.dart';
import 'music_lyrics.dart';
import 'netease_music.dart';
import 'trial.dart';
import 'tv_icons.dart';
import 'voice_surface.dart';

part 'music_room_keys.dart';
part 'music_room_view.dart';
part 'music_stage.dart';
part 'music_design.dart';
part 'music_artwork.dart';
part 'music_wash.dart';
part 'music_verse.dart';

enum _Page { browse, album, now, queue, lyrics, immersive }

enum _Sheet { none, users, qr, forget, actions, info }

enum _Band { main, timeline, top, bottom }

typedef _ShelfRow = ({String title, List<MusicShelf> cards});
const _sections = ['', '搜索', '主页', '新发现', '资料库', '播放中'];
const _local = MusicShelf('local', '本地音乐', subtitle: '这台电视');
const _manager = MusicShelf('manager', '管理本地音乐', subtitle: '添加歌曲与歌词');
const _connect = MusicShelf('connect', '连接网易云音乐', subtitle: '手机号登录');
const _likes = MusicShelf('likes', '我喜欢的音乐', subtitle: '红心歌单');
const _daily = MusicShelf('daily', '每日推荐', subtitle: '今日精选');
const _fm = MusicShelf('fm', '私人 FM', subtitle: '为你播放');
const _search = MusicShelf('search', '搜索音乐', subtitle: '歌名、歌手或首字母');
const _retry = MusicShelf('retry', '重新加载');

/// Count only real, continuous playback. A seek, a track change, or an
/// interval with no clock updates cannot dismiss an interactive surface.
class MusicIdle {
  int _at = 0, _elapsed = 0;
  void clear(Duration value) {
    _at = value.inMilliseconds;
    _elapsed = 0;
  }

  bool advance(Duration value, {required int seconds}) {
    final delta = value.inMilliseconds - _at;
    _at = value.inMilliseconds;
    if (delta < 0 || delta > 3000) {
      _elapsed = 0;
      return false;
    }
    _elapsed += delta;
    return _elapsed >= seconds * 1000;
  }
}

class MusicRoom extends StatefulWidget {
  const MusicRoom({
    super.key,
    required this.library,
    required this.panelFocus,
    required this.active,
    required this.onHeader,
    this.catalog,
  });
  final LivingLibrary library;
  final FocusNode panelFocus;
  final bool active;
  final VoidCallback onHeader;
  final NetEaseCatalog? catalog;
  @override
  MusicRoomState createState() => MusicRoomState();
}

class MusicRoomState extends State<MusicRoom> with WidgetsBindingObserver {
  late final _api = widget.catalog ?? NetEaseCatalog();
  final _accounts = MusicAccounts();
  final _hold = RemoteHold();
  final _idle = MusicIdle();
  late final _deck = MusicDeck(_api, _accounts, allowed: () => _live, removeDenied: _denied);
  bool _ready = false, _background = false, _modal = false, _listening = false;
  bool get _live => mounted && widget.active && !widget.library.kids && !_background;
  bool get _online => _accounts.current != null;
  int _session = 0, _request = 0, _login = 0, _lastRevision = 0;
  SongPhase _phase = SongPhase.stopped;
  Timer? _poll, _expiry, _messageTimer, _controls;
  int _retries = 0;
  final _staticText = ScrollController();
  void _autoHide() {
    _controls?.cancel();
    if (_band == _Band.main || _seek != null) return;
    _controls = Timer(const Duration(seconds: 5), () {
      if (_live && _sheet == _Sheet.none && _deck.playing && _page == _Page.now && _seek == null) {
        _band = _Band.main;
        _update();
      }
    });
  }

  String? _message;
  _Page _page = _Page.browse, _origin = _Page.browse;
  _Sheet _sheet = _Sheet.none;
  _Band _band = _Band.main;
  int _section = 2,
      _nav = 2,
      _row = 0,
      _col = 0,
      _line = -1,
      _button = 0,
      _user = 0,
      _option = 0,
      _cursor = 0,
      _item = 0;
  bool _rail = true,
      _switching = false,
      _scanned = false,
      _loading = false,
      _loadingDirectory = false,
      _changingLike = false;
  bool _committing = false, _pressed = false;
  LogicalKeyboardKey? _wakeButton;
  void _press(bool value) {
    if (_pressed == value) return;
    _pressed = value;
    _update();
  }

  int? _lyric;
  Duration? _seek;
  MusicPair? _pair;
  MusicAccount? _target;
  MusicFault? _authError, _directoryError, _error;
  MusicDirectory _dir = const MusicDirectory();
  List<MusicSong> _locals = [], _songs = [], _recent = [];
  final _known = <int, MusicSong>{};
  final _hearts = <int>{}, _rejected = <int>{};
  MusicShelf? _album;
  MusicPages? _pages;
  List<MusicShelf> _albums = [], _lists = [], _artists = [];
  String _query = '';
  bool _searchPartial = false;
  MusicSong? _actionSong;
  MusicShelf? _actionList;
  MusicPages? get _tail => _deck.remaining;
  set _tail(MusicPages? pages) => _deck.remaining = pages;
  bool _extending = false;
  int _queueGeneration = 0;
  bool _radio = false;
  bool get _motion => widget.library.motion && !MediaQuery.disableAnimationsOf(context);
  Duration _ease(int ms) => _motion ? Duration(milliseconds: ms) : Duration.zero;
  void _update() {
    if (mounted) setState(() {});
  }

  void _toast(String message) {
    _messageTimer?.cancel();
    _message = message;
    _update();
    _messageTimer = Timer(const Duration(seconds: 3), () {
      _message = null;
      _update();
    });
  }

  (Work, bool)? _pendingLocal;
  void playLocal(Work work, {required bool restart}) {
    if (!_live) return;
    if (!_ready) {
      _pendingLocal = (work, restart);
      return;
    }
    final index = _locals.indexWhere((song) => song.local?.work?.id == work.id);
    if (index < 0) return;
    _localList(List.of(_locals), index, MusicMode.ordered, restart ? Duration.zero : widget.library.position(work));
  }

  void _localList(List<MusicSong> list, int index, MusicMode mode, Duration start) {
    _request++;
    _pages = null;
    _error = null;
    _rail = false;
    _nav = _section = 4;
    _row = _col = 0;
    _album = _local;
    _opening = null;
    _page = _Page.album;
    _songs = list;
    _line = index;
    _button = 0;
    _play(index, resume: start);
    if (mode == MusicMode.shuffled) _deck.shuffle();
    if (mode == MusicMode.loop || mode == MusicMode.repeat) _deck.cycle();
    if (mode == MusicMode.repeat) _deck.cycle();
  }

  String? _waiting;
  void command(String intent) {
    if (!_live || _modal || _sheet != _Sheet.none) return;
    if (!_ready || intent == 'likes' && _loadingDirectory) {
      _waiting = intent;
      return;
    }
    _resetIdle();
    switch (intent) {
      case 'home':
        if (_deck.current != null) _now();
      case 'users':
        _users();
      case 'pause':
        _deck.pause();
      case 'resume':
        if (!_deck.wants) _deck.toggle();
      case 'next':
        _deck.skip(1);
      case 'previous':
        _deck.skip(-1);
      case 'lyrics':
        _openLyrics();
      case 'queue':
        _openQueue();
      case 'shuffle':
        if (!_deck.shuffled) _deck.shuffle();
      case 'like':
        if (_deck.current case final song?) {
          if (!_hearts.contains(song.id)) unawaited(_like(song));
        }
      default:
        final query = intent.startsWith('play:') || intent.startsWith('find:');
        if (!query && !_online) {
          _users();
          return;
        }
        _rail = false;
        _anchor = null;
        _nav = _section = query ? 1 : 2;
        _row = _col = 0;
        _band = _Band.main;
        if (query) _query = intent.substring(5);
        final item = switch (intent) {
          'daily' => _daily,
          'fm' => _fm,
          'likes' => _likes,
          _ => MusicShelf('query', _query),
        };
        unawaited(_open(item, play: !intent.startsWith('find:')));
    }
  }

  void _drain() {
    final intent = _waiting;
    _waiting = null;
    if (intent != null && _live) command(intent);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _deck.addListener(_changed);
    _deck.position.addListener(_advance);
    if (!widget.library.kids) unawaited(_init());
  }

  @override
  void didUpdateWidget(MusicRoom oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_sheet == _Sheet.qr && !widget.library.networkSearch) {
      _cancelLogin();
      _sheet = _Sheet.none;
    }
    if (oldWidget.active && !_live) {
      _stop();
      return;
    }
    if (!oldWidget.active && _live) {
      if (_ready) {
        unawaited(_refresh());
      } else if (oldWidget.library.kids) {
        unawaited(_init());
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The secure, interactive Android dialog temporarily owns window focus.
    // A real onPause closes it natively, and hidden/paused still cancel below.
    if (state == AppLifecycleState.inactive && _sheet == _Sheet.qr && (_pair?.phone ?? false)) return;
    if (state == AppLifecycleState.resumed) {
      if (_background) {
        _background = false;
        if (_live && _ready) unawaited(_refresh());
        _update();
      }
    } else if (!_background) {
      _background = true;
      _stop();
      _update();
    }
  }

  void _stop() {
    _loginRequested = null;
    _controls?.cancel();
    _session++;
    _request++;
    _queueGeneration++;
    _cancelLogin();
    _hold.cancel();
    _sheet = _Sheet.none;
    _page = _Page.browse;
    _rail = true;
    _band = _Band.main;
    _listening = false;
    _loading = false;
    _loadingDirectory = false;
    _changingLike = false;
    _pressed = false;
    _wakeButton = null;
    _pendingLocal = null;
    _waiting = null;
    _deck.detach(clear: true);
    _clearCatalog();
    _nav = _section = 2;
    _row = _col = 0;
    _api.close();
  }

  void _clearCatalog() {
    _anchor = null;
    _opening = null;
    _extra.clear();
    _failed.clear();
    _fetching.clear();
    _preview?.cancel();
    _dir = const MusicDirectory();
    _hearts.clear();
    _known.clear();
    _rejected.clear();
    _query = '';
    _album = null;
    _songs = [];
    _pages = null;
    _recent = [];
    _lists = [];
    _artists = [];
    _albums = [];
    _tail = null;
    _radio = false;
    _directoryError = _error = null;
    _message = null;
    _extending = false;
    _lyric = null;
    _seek = null;
    _actionSong = null;
    _actionList = null;
    _target = null;
  }

  @override
  void dispose() {
    _hold.cancel();
    _preview?.cancel();
    _cancelLogin();
    _messageTimer?.cancel();
    _controls?.cancel();
    _staticText.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _deck.removeListener(_changed);
    _deck.position.removeListener(_advance);
    _deck.dispose();
    _api.close();
    super.dispose();
  }

  bool? _loginRequested;
  bool _phone = true;
  bool _touchpad = false;
  String? _accountHint;

  Future<void> _openOfficialMusic() async {
    if (!_live || _sheet != _Sheet.users || _modal || _committing || _switching) return;
    if (!widget.library.networkSearch) {
      _accountHint = '请先允许联网';
      _update();
      return;
    }
    final token = _login;
    _modal = true;
    _accountHint = '正在打开网易云音乐 TV 版…';
    _update();
    var opened = false;
    try {
      // Dedicated app launch only. No access to either app's account or session.
      opened =
          await const MethodChannel(
            'living/launch',
          ).invokeMethod<bool>('open', 'com.netease.cloudmusic.tv').timeout(const Duration(seconds: 4)) ??
          false;
    } on Object {
      opened = false;
    } finally {
      _modal = false;
    }
    Trial.event('music', 'auth', status: opened ? 'ok' : 'warn', metrics: const {'scene': 28});
    if (!_live || _sheet != _Sheet.users || _login != token) return;
    _accountHint = opened ? null : '请在电视应用商店安装或启用网易云音乐 TV 版';
    _update();
  }

  void requestLogin({bool phone = true}) {
    if (!_live || _modal || _sheet != _Sheet.none || _switching || _committing) return;
    if (!_ready) {
      _loginRequested = phone;
    } else if (_accounts.writable) {
      unawaited(_scan(phone: phone));
    }
  }

  Future<void> _init() async {
    try {
      await _accounts.restore();
    } on Object {
      _directoryError = MusicFault.storage;
    }
    if (!mounted) return;
    await _readLocal();
    if (!mounted) return;
    _ready = true;
    _update();
    if (_loginRequested case final phone?) {
      _loginRequested = null;
      requestLogin(phone: phone);
    }
    if (_pendingLocal case final request?) {
      _pendingLocal = null;
      playLocal(request.$1, restart: request.$2);
    }
    if (_live) {
      await _refresh();
      _drain();
    }
  }

  Future<void> _readLocal() async {
    final works = widget.library.music;
    try {
      _locals = (await readSongs(works)).map(MusicSong.local).toList();
    } on Object {
      _locals = [for (final w in works) MusicSong.local(MusicTrack.bundled(w, ''))];
    }
  }

  bool _same(int generation) => _live && generation == _session;
  void _changed() {
    if (!_live) return;
    if (_lastRevision != _deck.revision || _phase != _deck.phase) {
      if (_lastRevision != _deck.revision) {
        _lyric = null;
        _seek = null;
        _savedSecond = -1;
      }
      _phase = _deck.phase;
      _lastRevision = _deck.revision;
      _resetIdle();
      if (_deck.error != null || _phase == SongPhase.paused || _phase == SongPhase.stopped) {
        if (_page == _Page.immersive) _page = _Page.now;
      }
      if (_phase == SongPhase.playing && _deck.index + 3 >= _deck.songs.length) unawaited(_extendQueue());
      if (_page == _Page.queue) _cursor = _cursor.clamp(0, math.max(0, _deck.songs.length - 1));
      if (_deck.current == null && _player) {
        _page = _origin;
        if (_deck.error != null) _toast('暂时没有可播放的歌曲');
      }
    }
    _update();
  }

  bool get _player => _page != _Page.album && _page != _Page.browse;
  void _resetIdle() => _idle.clear(_deck.position.value);
  int _savedSecond = -1;
  void _advance() {
    final local = _deck.current?.local?.work;
    final second = _deck.position.value.inSeconds;
    if (_live && _deck.playing && local != null && second > 0 && second % 10 == 0 && second != _savedSecond) {
      _savedSecond = second;
      unawaited(widget.library.record(local, _deck.position.value, _deck.duration).catchError((Object _) {}));
    }
    if (!_live ||
        !_deck.playing ||
        _modal ||
        _listening ||
        _sheet != _Sheet.none ||
        _page == _Page.immersive ||
        _seek != null ||
        _lyric != null ||
        _page == _Page.queue ||
        _loading ||
        _band != _Band.main) {
      _resetIdle();
      return;
    }
    if (!_idle.advance(_deck.position.value, seconds: _player ? 12 : 30)) return;
    if (!_player) _origin = _page;
    _page = _Page.immersive;
    Trial.event('music', 'immersive');
    _update();
  }

  List<MusicSong> _remember(List<MusicSong> songs) {
    final result = [
      for (final s in songs)
        if (!s.online || !_rejected.contains(s.id)) s,
    ];
    for (final s in result.where((s) => s.online)) {
      _known[s.id] = s;
    }
    while (_known.length > 1200) {
      _known.remove(_known.keys.first);
    }
    return result;
  }

  void _denied(int id) {
    _known.remove(id);
    _rejected.add(id);
    _hearts.remove(id);
    _recent.removeWhere((s) => s.id == id);
    _songs.removeWhere((s) => s.id == id);
    _line = math.min(_line, _songs.length - 1);
    if (_actionSong?.id == id) {
      _sheet = _Sheet.none;
      _actionSong = null;
    }
  }

  Future<void> _refresh() async {
    if (!_live || !_ready || _loadingDirectory) return;
    if (!_accounts.writable) {
      _directoryError = MusicFault.storage;
      _update();
      return;
    }
    final a = _accounts.current;
    if (a == null) return;
    final token = ++_session;
    _fetching.clear();
    _changingLike = false;
    _loadingDirectory = true;
    _directoryError = null;
    _update();
    try {
      await _api.verify(a);
      if (!_same(token)) return;
      unawaited(
        _deck.restore().catchError((Object _) {
          if (_same(token)) _toast('队列暂时无法恢复');
        }),
      );
      final directory = await _api.directory(a);
      if (!_same(token)) return;
      _dir = directory;
      _hearts
        ..clear()
        ..addAll(_dir.likes);
      _rejected.clear();
      _loadingDirectory = false;
      _update();
      _drain();
      _browseLater();
      if (directory.recent.isNotEmpty) {
        try {
          final recent = await _api.details(a, directory.recent.take(30));
          if (_same(token)) _recent = _remember(recent);
        } on Object {
          if (_same(token)) _directoryError = MusicFault.offline;
        }
      }
    } on Object catch (e) {
      if (_same(token)) _directoryError = MusicFault.of(e);
    } finally {
      if (_same(token)) {
        _loadingDirectory = false;
        _update();
        _drain();
      }
    }
  }

  void _discardPair() {
    _poll?.cancel();
    _expiry?.cancel();
    _pair?.cancel();
    _pair = null;
    _retries = 0;
  }

  void _cancelLogin() {
    _login++;
    _discardPair();
    _switching = false;
    _scanned = false;
    _authError = null;
  }

  void _users() {
    if (!_ready || _committing) return;
    if (!_accounts.writable) {
      _ready = false;
      unawaited(_init());
      return;
    }
    final fromAdd = _sheet == _Sheet.qr && _target == null;
    _cancelLogin();
    _target = null;
    _sheet = _Sheet.users;
    _accountHint = null;
    _user =
        fromAdd
            ? _accounts.accounts.length + (_touchpad ? 1 : 0)
            : math.max(0, _accounts.accounts.indexWhere((a) => a == _accounts.current));
    _update();
  }

  bool _validLogin(int token) => _live && token == _login && (_sheet == _Sheet.users || _sheet == _Sheet.qr);
  Future<void> _scan({MusicAccount? renew, bool phone = true, bool touchpad = false}) async {
    if (!widget.library.networkSearch) {
      if (_sheet != _Sheet.users) _users();
      _accountHint = '请先允许联网';
      _update();
      return;
    }
    _cancelLogin();
    _phone = phone;
    _touchpad = touchpad && phone;
    _target = renew;
    _sheet = _Sheet.qr;
    _update();
    final token = _login;
    try {
      final pair = await _api.begin(phone: phone, onStarting: (p) => _pair = p);
      if (!_validLogin(token)) {
        pair.cancel();
        return;
      }
      _pair = pair;
      if (_touchpad && widget.library.networkSearch) pair.enableTouchpad();
      _expirePair(pair);
      _update();
      if (pair.qrUrl != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_validLogin(token) && identical(pair, _pair) && pair.qrUrl != null && !_scanned) {
            Trial.event('music', 'auth', metrics: const {'scene': 7});
          }
        });
      }
      _checkLater(pair, token);
    } on Object catch (e) {
      if (_validLogin(token)) {
        _discardPair();
        _authError = MusicFault.auth(e);
        _update();
      }
    }
  }

  void _expirePair(MusicPair pair) {
    _expiry?.cancel();
    _expiry = Timer(pair.until.difference(DateTime.now()), () {
      if (!identical(_pair, pair) || _committing || !_live || _sheet != _Sheet.qr) return;
      _cancelLogin();
      _authError = MusicFault.expired;
      _update();
    });
  }

  bool get _authStopped =>
      _authError == MusicFault.challenge ||
      _authError == MusicFault.refused ||
      _authError == MusicFault.restricted ||
      _authError == MusicFault.busy;

  void _resumeScan() {
    if (_authError == null || _sheet != _Sheet.qr || _switching || _committing) return;
    if (_authStopped) {
      _users();
      return;
    }
    final pair = _pair;
    if (pair == null || !DateTime.now().isBefore(pair.until)) {
      unawaited(_scan(renew: _target, phone: _phone, touchpad: _touchpad));
      return;
    }
    _authError = null;
    _retries = 0;
    _update();
    _checkLater(pair, _login, delay: Duration.zero);
  }

  void _checkLater(MusicPair pair, int token, {Duration delay = const Duration(seconds: 2)}) {
    _poll?.cancel();
    bool active() => _validLogin(token) && identical(_pair, pair);
    _poll = Timer(delay, () async {
      if (!active()) return;
      try {
        final wasReady = pair.formReady;
        final previousEnd = pair.until;
        final result = await _api.check(
          pair,
          onConfirmed: () {
            if (active()) {
              _expirePair(pair);
              _scanned = true;
              _update();
            }
          },
        );
        if (!active()) return;
        if (pair.until != previousEnd) _expirePair(pair);
        if (result.account case final a?) {
          if (_target != null && a.id != _target!.id) throw MusicFault.different;
          await _select(a, fresh: true);
          return;
        }
        final refresh = _retries > 0 || result.scanned && !_scanned || pair.formReady != wasReady;
        _scanned = _scanned || result.scanned;
        _retries = 0;
        if (refresh) _update();
        _checkLater(pair, token);
      } on Object catch (e) {
        if (!active()) return;
        final fault = MusicFault.auth(e);
        if (fault == MusicFault.cancelled) {
          _users();
          return;
        }
        if (fault == MusicFault.pending) _scanned = true;
        if (fault.resumable && fault != MusicFault.busy && _retries < 3) {
          final seconds = const [2, 4, 8][_retries++];
          _update();
          _checkLater(pair, token, delay: Duration(seconds: seconds));
          return;
        }
        if (!fault.resumable || fault == MusicFault.busy) _discardPair();
        _authError = fault;
        _update();
      }
    });
  }

  Future<void> _select(MusicAccount a, {bool fresh = false}) async {
    if (_switching || _committing) return;
    if (!fresh &&
        a.id == _accounts.current?.id &&
        _directoryError != MusicFault.expired &&
        _deck.error != MusicFault.expired) {
      _close();
      return;
    }
    final token = ++_login;
    _authError = null;
    _switching = true;
    _update();
    try {
      final verified = fresh ? a : await _api.verify(a);
      if (!_validLogin(token)) return;
      _deck.checkpoint();
      _committing = true;
      final commit = Trial.start('music', 'auth');
      try {
        await _accounts.select(verified, () => _validLogin(token));
        commit.end(status: _validLogin(token) ? 'ok' : 'cancel', metrics: {'scene': 4});
      } on Object catch (e) {
        commit.end(status: Trial.failure(e), metrics: {'scene': 4, 'reason': 10});
        rethrow;
      }
      if (!mounted) return;
      _switched();
    } on Object catch (e) {
      if (!_validLogin(token)) return;
      final problem = MusicFault.auth(e);
      if (problem == MusicFault.expired && !fresh) {
        unawaited(_scan(renew: a));
        return;
      }
      _authError = problem;
      if (problem != MusicFault.storage || _pair == null || !DateTime.now().isBefore(_pair!.until)) _discardPair();
    } finally {
      _committing = false;
      if (_validLogin(token)) {
        _switching = false;
        _update();
      }
    }
  }

  void _switched() {
    _cancelLogin();
    _session++;
    _request++;
    _queueGeneration++;
    _changingLike = _loading = _loadingDirectory = false;
    _page = _origin = _Page.browse;
    _section = _nav = 2;
    _row = _col = 0;
    _rail = true;
    _sheet = _Sheet.none;
    _band = _Band.main;
    _clearCatalog();
    _deck.detach(clear: true, save: false);
    _update();
    Trial.event('music', 'account');
    if (_live) unawaited(_refresh());
  }

  Future<void> _remove() async {
    final a = _target;
    if (a == null || _committing) return;
    final active = _accounts.current == a;
    _committing = true;
    try {
      await _accounts.remove(a);
      if (!mounted) return;
      if (active) {
        _switched();
      } else if (_live) {
        _close();
      }
    } on Object {
      if (_live) _toast(MusicFault.storage.message);
    } finally {
      _committing = false;
    }
  }

  static const _discover = ['排行榜', '新专辑', '华语', '轻音乐', '旅行', '夜晚'];
  static const _library = ['收藏的专辑', '收藏的歌手'];
  final _extra = <String, List<MusicShelf>>{};
  final _fetching = <String>{}, _failed = <String>{};
  Timer? _preview;
  List<String> get _categories => switch (_section) {
    3 => _discover,
    4 => _library,
    _ => const [],
  };
  void _browseLater() {
    _preview?.cancel();
    if (!_online || _categories.isEmpty || !_live || _loadingDirectory || _directoryError == MusicFault.expired) return;
    final token = _session;
    _preview = Timer(const Duration(milliseconds: 250), () async {
      final a = _accounts.current;
      if (!_same(token) || a == null) return;
      final section = _section;
      final wanted = _categories.where((key) => !_extra.containsKey(key) && !_fetching.contains(key)).toList();
      for (int i = 0; i < wanted.length; i += 2) {
        if (!_same(token) || _section != section) return;
        await Future.wait(
          wanted.skip(i).take(2).map((key) async {
            _fetching.add(key);
            try {
              final result = await _api.browse(a, key);
              if (!_same(token)) return;
              _extra[key] = result;
              _failed.remove(key);
            } on Object {
              if (_same(token)) _failed.add(key);
            } finally {
              if (_same(token)) {
                _fetching.remove(key);
                _update();
              }
            }
          }),
        );
      }
    });
  }

  void _sectionRows(void Function(String, List<MusicShelf>) add) {
    for (final name in _categories) {
      add(name, _extra[name] ?? []);
    }
  }

  List<_ShelfRow> get _rows {
    final rows = <_ShelfRow>[];
    void add(String title, List<MusicShelf> cards) {
      if (cards.isNotEmpty) rows.add((title: title, cards: cards));
    }

    final hidden = _directoryError == MusicFault.expired;
    final local = [_local, _manager];
    final saved = _dir.saved.where((p) => !p.title.endsWith('喜欢的音乐')).toList();
    final retry = (_directoryError != null || _dir.partial || _categories.any(_failed.contains)) && !_loadingDirectory;
    switch (_section) {
      case 1:
        add('查找', [
          _search,
          if (_query.isNotEmpty) MusicShelf('query', _query, subtitle: '歌曲'),
          if (!_online) _connect,
        ]);
        add('专辑', _albums);
        add('歌单', _lists);
        add('歌手', _artists);
      case 3:
        final featured = _dir.featured;
        if (featured.isNotEmpty) {
          add('热门歌单', featured);
        } else {
          add('发现音乐', [if (!_online) _connect, if (_online && !hidden) _daily, if (_online && !hidden) _fm, ...local]);
        }
        _sectionRows(add);
      case 4:
        add('置顶', _accounts.pins);
        add('资料库', [if (_online && !hidden) _likes, if (!_online) _connect, ...local]);
        add('我的歌单', saved);
        _sectionRows(add);
      default:
        add(_online ? '为你推荐' : '开始收听', [
          if (_online && !hidden) ...[_likes, _daily, _fm, ...saved.take(2)] else if (!_online) _connect,
          if (hidden) const MusicShelf('renew', '重新登录'),
          if (!_online || saved.isEmpty || hidden) ...local,
        ]);
        add('最近播放', [for (final s in _recent) MusicShelf('t${s.id}', s.title, cover: s.cover, subtitle: s.artist)]);
        add('我的歌单', saved);
        if (_online && saved.isNotEmpty && !hidden) add('本地音乐', local);
    }
    if (retry && (!hidden || _section != 2)) add('网络与账号', [if (hidden) const MusicShelf('renew', '重新登录') else _retry]);
    return rows;
  }

  // Async category replies may insert rows above the current focus.
  (int, String, String)? _anchor;
  void _rememberCard(List<_ShelfRow> rows) {
    _clamp(rows);
    _anchor = (_section, rows[_row].title, rows[_row].cards[_col].id);
  }

  void _restoreBrowseFocus(List<_ShelfRow> rows) {
    final old = _anchor;
    if (old != null && old.$1 == _section) {
      final r = rows.indexWhere((e) => e.title == old.$2);
      if (r >= 0) {
        final c = rows[r].cards.indexWhere((e) => e.id == old.$3);
        if (c >= 0) {
          _row = r;
          _col = c;
        }
      }
    }
    _rememberCard(rows);
  }

  void _clamp(List<_ShelfRow> rows) {
    _row = _row.clamp(0, rows.length - 1);
    _col = _col.clamp(0, rows[_row].cards.length - 1);
  }

  Future<void> _manage() async {
    _modal = true;
    _deck.pause();
    (List<MusicTrack>, int, MusicMode)? selected;
    final route = MaterialPageRoute<void>(
      builder:
          (_) => MusicPage(
            library: widget.library,
            onSelect: (list, index, mode) {
              selected = (list, index, mode);
            },
          ),
    );
    await Navigator.of(context).push<void>(route);
    await route.completed;
    if (!mounted) return;
    _modal = false;
    await _readLocal();
    if (_live) {
      widget.panelFocus.requestFocus();
      if (selected case final pick?) _localList(pick.$1.map(MusicSong.local).toList(), pick.$2, pick.$3, Duration.zero);
      _update();
    }
  }

  Future<void> _find() async {
    if (_modal) return;
    _modal = true;
    final v = await showDialog<String>(context: context, builder: (ctx) => _MusicQuery(initial: _query));
    if (!mounted) return;
    _modal = false;
    if (!_live) return;
    widget.panelFocus.requestFocus();
    if (v != null && v.trim().isNotEmpty) {
      _query = v.trim();
      await _open(MusicShelf('query', _query));
    }
  }

  Future<void> _groups(String query, MusicAccount a, int session) async {
    Future<List<MusicShelf>> load(int type) async {
      try {
        return await _api.related(a, query, type);
      } on Object {
        if (_same(session) && _query == query) _searchPartial = true;
        return [];
      }
    }

    final groups = await Future.wait([load(10), load(1000), load(100)]);
    if (!_same(session) || _query != query) return;
    _albums = groups[0];
    _lists = groups[1];
    _artists = groups[2];
    _update();
  }

  Rect? _opening;
  Future<void> _open(MusicShelf shelf, {bool play = false}) async {
    final key = shelf.id;
    switch (key) {
      case 'manager':
        return _manage();
      case 'connect':
        _users();
        return;
      case 'renew':
        return _scan(renew: _accounts.current);
      case 'retry':
        if (!_accounts.writable) {
          _ready = false;
          return _init();
        }
        return _refresh();
      case 'search':
        return _find();
      case 'current':
        _now();
        return;
    }
    final token = ++_request;
    bool valid() => _live && _request == token;
    _opening =
        _page == _Page.browse && !_rail && _anchor?.$3 == shelf.id
            ? Rect.fromLTWH(40 + 180.0 * math.min(_col, 4), 128, 160, 160)
            : null;
    _album = shelf;
    _page = _Page.album;
    _pages = null;
    _error = null;
    _button = 0;
    _line = -1;
    _songs = [];
    _loading = true;
    _update();
    try {
      final a = _accounts.current;
      List<int> ids = [];
      if (key == 'local') {
        _songs = List.of(_locals);
      } else if (key == 'query') {
        final q = _query.toLowerCase();
        bool match(String title) => title.toLowerCase().contains(q) || matchesInitials(title, q);
        _songs = [
          for (final s in [..._locals, ..._known.values])
            if (match(s.title) || match(s.artist) || match(s.album)) s,
        ];
        _albums = [];
        _artists = [];
        _lists = [
          for (final p in _dir.saved)
            if (match(p.title)) p,
        ];
        _searchPartial = false;
        if (a != null) {
          unawaited(_groups(_query, a, _session));
          ids = await _api.search(a, _query);
        }
      } else if (a == null) {
        throw MusicFault.expired;
      } else if (key.startsWith('t')) {
        final i = _recent.indexWhere((s) => 't${s.id}' == key);
        if (i >= 0) {
          _songs = List.of(_recent);
          _play(i);
          return;
        }
      } else if (key == 'likes') {
        ids = _hearts.toList();
        if (ids.isEmpty && _dir.saved.isNotEmpty && _dir.saved.first.title.endsWith('喜欢的音乐')) {
          ids = await _api.ids(a, _dir.saved.first.id);
          if (valid()) _hearts.addAll(ids);
        } else if (ids.isEmpty && (_loadingDirectory || _directoryError != null || _dir.partial)) {
          throw _directoryError ?? MusicFault.offline;
        }
      } else {
        ids = await _api.ids(a, key);
      }
      if (!valid()) return;
      if (ids.isNotEmpty && a != null) {
        final existing = _songs.map((e) => e.id).toSet();
        final pages = _pages = MusicPages(ids.where((i) => i > 0 && !existing.contains(i)).toSet().toList());
        final first = await pages.next(_api, a);
        if (!valid()) return;
        _songs.addAll(_remember(first));
      }
      if ((play || key == 'fm') && _songs.isNotEmpty && _sheet == _Sheet.none && !_listening) _play(0);
    } on Object catch (e) {
      if (valid()) _error = MusicFault.of(e);
    } finally {
      if (valid()) {
        _loading = false;
        _update();
      }
    }
  }

  Future<void> _more() async {
    final pages = _pages, a = _accounts.current;
    if (pages == null || !pages.more || a == null || _loading) return;
    final token = _request;
    _loading = true;
    _error = null;
    _update();
    try {
      final next = await pages.next(_api, a);
      if (_live && token == _request) {
        _songs.addAll(_remember(next));
        if (!pages.more && _line >= _songs.length) _line = _songs.length - 1;
      }
    } on Object catch (e) {
      if (_live && token == _request) _error = MusicFault.of(e);
    } finally {
      if (_live && token == _request) {
        _loading = false;
        _update();
      }
    }
  }

  void _play(int index, {bool shuffle = false, Duration resume = Duration.zero}) {
    if (!_live || index < 0 || index >= _songs.length) return;
    _queueGeneration++;
    _extending = false;
    _radio = _album?.id == 'fm';
    _tail = _pages == null ? null : (MusicPages(_pages!.ids)..offset = _pages!.offset);
    _deck.load(_songs, index, shuffle: shuffle, resume: resume);
    _now();
  }

  Future<void> _extendQueue() async {
    final a = _accounts.current;
    if (a == null || _extending || !_radio && _tail?.more != true) return;
    final gen = _queueGeneration;
    _extending = true;
    try {
      var pages = _tail;
      if (_radio && pages?.more != true) {
        final ids = await _api.ids(a, 'fm');
        if (!_live || gen != _queueGeneration) return;
        pages = _tail = MusicPages(ids.where((i) => i != _deck.current?.id).toList());
      }
      if (pages == null) return;
      final songs = await pages.next(_api, a);
      if (!_live || gen != _queueGeneration) return;
      final ready = _remember(songs);
      if (_deck.shuffled) ready.shuffle();
      _deck.insert(ready, next: false);
    } on Object {
      if (_live && gen == _queueGeneration) _toast('后续歌曲暂时无法加载');
    } finally {
      if (gen == _queueGeneration) _extending = false;
    }
  }

  void _now() {
    if (_deck.current == null) return;
    if (!_player) _origin = _page;
    _page = _Page.now;
    _band = _Band.main;
    _seek = null;
    _lyric = null;
    _resetIdle();
    _update();
  }

  Future<void> _like(MusicSong s) async {
    final a = _accounts.current;
    if (_changingLike || a == null || !s.online) return;
    final session = _session;
    final value = !_hearts.contains(s.id);
    _changingLike = true;
    try {
      await _api.like(a, s.id, value);
      if (!_same(session)) return;
      if (value) {
        _hearts.add(s.id);
      } else {
        _hearts.remove(s.id);
        if (_album?.id == 'likes') {
          _songs.removeWhere((i) => i.id == s.id);
          _line = math.min(_line, _songs.length - 1);
        }
      }
      _toast(value ? '已加入我喜欢的音乐' : '已取消喜欢');
    } on Object catch (e) {
      if (_same(session)) _toast(MusicFault.of(e).message);
    } finally {
      if (_same(session)) _changingLike = false;
    }
  }

  Future<void> _pin(MusicShelf p) async {
    final pins = _accounts.pins;
    final remove = pins.any((s) => s.id == p.id);
    if (!remove && pins.length >= 6) {
      _toast('最多置顶 6 项');
      return;
    }
    if (remove) {
      pins.removeWhere((s) => s.id == p.id);
    } else {
      pins.insert(0, p);
    }
    try {
      await _accounts.settings(pinned: pins);
      if (_live) _toast(remove ? '已取消置顶' : '已置顶到资料库');
    } on Object {
      if (_live) _toast(MusicFault.storage.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.library.kids) return const SizedBox.shrink();
    final rows = !widget.active || _page == _Page.browse ? _rows : null;
    if (rows != null) _restoreBrowseFocus(rows);
    return VoiceSurface(
      capture: _capture,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && _live && !_modal) _back();
        },
        child: Focus(
          focusNode: widget.panelFocus,
          onKeyEvent: _key,
          onFocusChange: (has) {
            if (!has) {
              _hold.cancel();
              _press(false);
              _wakeButton = null;
            }
          },
          child: Material(
            color: const Color(0xff111116),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (_live && _deck.source != null) MusicOutput(_deck, _deck.revision, key: ValueKey(_deck.revision)),
                _wash(rows),
                if (rows != null)
                  _browser(rows)
                else if (_page == _Page.album)
                  _details()
                else if (_deck.current != null)
                  _stage(_deck.current!),
                if (widget.active && _page != _Page.browse && (_page == _Page.album || _deck.current != null))
                  _sharedCover(),
                if (_sheet != _Sheet.none) _overlay(),
                if (_message != null)
                  Align(
                    alignment: const Alignment(0, .84),
                    child: _pill(_message!, false, background: const Color(0xf22c2830)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
